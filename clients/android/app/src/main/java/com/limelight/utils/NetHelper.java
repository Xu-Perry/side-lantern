package com.limelight.utils;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkInfo;
import android.os.Build;

import com.limelight.tailscale.TailscaleState;

public class NetHelper {
    public static boolean isActiveNetworkVpn(Context context) {
        if (context == null) {
            return false;
        }
        ConnectivityManager connMgr = (ConnectivityManager) context.getSystemService(Context.CONNECTIVITY_SERVICE);
        if (connMgr == null) {
            return false;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Network activeNetwork = connMgr.getActiveNetwork();
            if (activeNetwork != null) {
                NetworkCapabilities netCaps = connMgr.getNetworkCapabilities(activeNetwork);
                if (netCaps != null) {
                    return netCaps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
                            !netCaps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN);
                }
            }
        }
        else {
            NetworkInfo activeNetworkInfo = connMgr.getActiveNetworkInfo();
            if (activeNetworkInfo != null) {
                return activeNetworkInfo.getType() == ConnectivityManager.TYPE_VPN;
            }
        }

        return false;
    }

    /**
     * Classifies whether a stream target uses a remote (Tailscale / VPN / WAN) route
     * rather than a direct LAN route. Pure Java for JVM unit testing.
     */
    public static boolean isRemoteRoute(String hostAddress,
                                        boolean explicitRemoteFlag,
                                        boolean activeLoopbackTarget,
                                        boolean loopbackTargetForUuid,
                                        boolean activeVpn) {
        if (explicitRemoteFlag || activeLoopbackTarget || activeVpn) {
            return true;
        }
        if (hostAddress == null || hostAddress.trim().isEmpty()) {
            return loopbackTargetForUuid;
        }
        if (loopbackTargetForUuid && TailscaleState.isLoopbackAddress(hostAddress)) {
            return true;
        }
        if (TailscaleState.isTailscaleIp(hostAddress)) {
            return true;
        }
        return !TailscaleState.isLanAddress(hostAddress) && !TailscaleState.isLoopbackAddress(hostAddress);
    }
}
