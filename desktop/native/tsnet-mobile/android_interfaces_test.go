package tsnetmobile

import (
	"net/netip"
	"testing"

	"tailscale.com/ipn/ipnstate"
	"tailscale.com/types/key"
)

func TestSetAndroidInterfacesAndFallback(t *testing.T) {
	if err := SetAndroidInterfaces("", "", ""); err != nil {
		t.Fatalf("reset android interfaces: %v", err)
	}
	fallback, err := getAndroidInterfaces()
	if err != nil || len(fallback) == 0 {
		t.Fatalf("expected non-empty fallback interfaces, got len=%d err=%v", len(fallback), err)
	}

	payload := `[{"name":"wlan0","index":7,"mtu":1500,"up":true,"loopback":false,"multicast":true,"addrs":["10.0.2.15/24","fe80::1/64"]}]`
	if err := SetAndroidInterfaces(payload, "wlan0", "10.0.2.2"); err != nil {
		t.Fatalf("SetAndroidInterfaces failed: %v", err)
	}
	got, err := getAndroidInterfaces()
	if err != nil {
		t.Fatalf("getAndroidInterfaces failed: %v", err)
	}
	if len(got) != 1 || got[0].Name != "wlan0" || got[0].Index != 7 {
		t.Fatalf("unexpected parsed interfaces: %+v", got)
	}
	addrs, err := got[0].Addrs()
	if err != nil || len(addrs) != 2 {
		t.Fatalf("expected 2 addresses on wlan0, got len=%d err=%v", len(addrs), err)
	}
	_ = SetAndroidInterfaces("", "", "")
}

func TestIsPeerExplicitlyOffline(t *testing.T) {
	ipOffline := netip.MustParseAddr("100.64.0.10")
	ipOnline := netip.MustParseAddr("100.64.0.11")
	st := &ipnstate.Status{
		Peer: map[key.NodePublic]*ipnstate.PeerStatus{
			key.NewNode().Public(): {TailscaleIPs: []netip.Addr{ipOffline}, Online: false},
			key.NewNode().Public(): {TailscaleIPs: []netip.Addr{ipOnline}, Online: true},
		},
	}
	if !isPeerExplicitlyOffline(st, "100.64.0.10") {
		t.Fatal("expected offline peer to be detected as explicitly offline")
	}
	if isPeerExplicitlyOffline(st, "100.64.0.11") {
		t.Fatal("expected online peer not to be marked offline")
	}
	if isPeerExplicitlyOffline(st, "100.64.0.99") {
		t.Fatal("expected unknown peer IP not to be marked explicitly offline")
	}
}
