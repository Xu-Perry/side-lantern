package tsnetmobile

import (
	"encoding/json"
	"net"
	"net/netip"
	"strings"
	"sync"

	"tailscale.com/net/netmon"
)

type androidInterfaceSnapshot struct {
	Name      string   `json:"name"`
	Index     int      `json:"index"`
	MTU       int      `json:"mtu"`
	Up        bool     `json:"up"`
	Loopback  bool     `json:"loopback"`
	Multicast bool     `json:"multicast"`
	Addrs     []string `json:"addrs"`
}

var (
	androidIfMu      sync.RWMutex
	androidIfCached  []netmon.Interface
	androidIfDefault string
)

// SetAndroidInterfaces updates the cached Android network interface list and default route
// details supplied from Android ConnectivityManager/LinkProperties, avoiding SELinux-blocked
// netlinkrib calls on Android 11+ (API 30+).
func SetAndroidInterfaces(interfacesJSON string, defaultIfName string, defaultGateway string) error {
	ifaces, err := parseAndroidInterfacesJSON(interfacesJSON)
	if err != nil {
		return err
	}

	cleanIfName := strings.TrimSpace(defaultIfName)
	cleanGateway := strings.TrimSpace(defaultGateway)

	androidIfMu.Lock()
	androidIfCached = ifaces
	androidIfDefault = cleanIfName
	androidIfMu.Unlock()

	updateAndroidDefaultRoute(cleanIfName, cleanGateway)
	return nil
}

func parseAndroidInterfacesJSON(raw string) ([]netmon.Interface, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, nil
	}
	var snaps []androidInterfaceSnapshot
	if err := json.Unmarshal([]byte(trimmed), &snaps); err != nil {
		return nil, err
	}

	out := make([]netmon.Interface, 0, len(snaps))
	for i, s := range snaps {
		name := strings.TrimSpace(s.Name)
		if name == "" {
			continue
		}
		idx := s.Index
		if idx <= 0 {
			idx = i + 1
		}
		mtu := s.MTU
		if mtu <= 0 {
			mtu = 1500
		}
		var flags net.Flags
		if s.Up {
			flags |= net.FlagUp | net.FlagRunning
		}
		if s.Loopback {
			flags |= net.FlagLoopback
		}
		if s.Multicast {
			flags |= net.FlagMulticast
		}

		altAddrs := make([]net.Addr, 0, len(s.Addrs))
		for _, rawAddr := range s.Addrs {
			addr := strings.TrimSpace(rawAddr)
			if addr == "" {
				continue
			}
			if pfx, err := netip.ParsePrefix(addr); err == nil {
				bits := 32
				if pfx.Addr().Is6() {
					bits = 128
				}
				altAddrs = append(altAddrs, &net.IPNet{
					IP:   pfx.Addr().AsSlice(),
					Mask: net.CIDRMask(pfx.Bits(), bits),
				})
				continue
			}
			if ip, err := netip.ParseAddr(addr); err == nil {
				bits := 32
				if ip.Is6() {
					bits = 128
				}
				altAddrs = append(altAddrs, &net.IPNet{
					IP:   ip.AsSlice(),
					Mask: net.CIDRMask(bits, bits),
				})
			}
		}

		out = append(out, netmon.Interface{
			Interface: &net.Interface{
				Index: idx,
				MTU:   mtu,
				Name:  name,
				Flags: flags,
			},
			AltAddrs: altAddrs,
		})
	}
	return out, nil
}

func androidFallbackInterfaces() []netmon.Interface {
	return []netmon.Interface{
		{
			Interface: &net.Interface{
				Index: 1,
				MTU:   65536,
				Name:  "lo",
				Flags: net.FlagUp | net.FlagLoopback | net.FlagRunning,
			},
			AltAddrs: []net.Addr{
				&net.IPNet{IP: net.IPv4(127, 0, 0, 1), Mask: net.CIDRMask(8, 32)},
			},
		},
		{
			Interface: &net.Interface{
				Index: 2,
				MTU:   1500,
				Name:  "wlan0",
				Flags: net.FlagUp | net.FlagBroadcast | net.FlagMulticast | net.FlagRunning,
			},
			AltAddrs: []net.Addr{
				&net.IPNet{IP: net.IPv4(192, 0, 2, 1), Mask: net.CIDRMask(24, 32)},
			},
		},
	}
}

func getAndroidInterfaces() ([]netmon.Interface, error) {
	androidIfMu.RLock()
	cached := androidIfCached
	androidIfMu.RUnlock()
	if len(cached) > 0 {
		out := make([]netmon.Interface, len(cached))
		copy(out, cached)
		return out, nil
	}
	return androidFallbackInterfaces(), nil
}
