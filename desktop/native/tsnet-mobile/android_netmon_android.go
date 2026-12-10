//go:build android

package tsnetmobile

import "tailscale.com/net/netmon"

func init() {
	// Android 11+ (API 30+) blocks Go's net.Interfaces() via SELinux netlink_route_socket.
	// Register our Android interface getter so netmon never triggers netlinkrib.
	netmon.RegisterInterfaceGetter(getAndroidInterfaces)
	netmon.UpdateLastKnownDefaultRouteInterface("wlan0")
}

func updateAndroidDefaultRoute(ifName string, gateway string) {
	if ifName != "" {
		netmon.UpdateLastKnownDefaultRouteInterface(ifName)
	}
	if gateway != "" {
		netmon.UpdateLastKnownDefaultGateway(gateway)
	}
}
