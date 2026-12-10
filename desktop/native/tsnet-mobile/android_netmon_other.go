//go:build !android

package tsnetmobile

func updateAndroidDefaultRoute(ifName string, gateway string) {
	_, _ = ifName, gateway
}
