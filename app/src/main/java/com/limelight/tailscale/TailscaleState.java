package com.limelight.tailscale;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.net.URI;
import java.net.URISyntaxException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;

/**
 * Immutable state model, JSON parser, auth URL validator, and hostname formatter
 * for embedded Tailscale (tsnet-mobile). Pure Java for JVM unit testing.
 */
public final class TailscaleState {
    public static final String PHASE_STOPPED = "stopped";
    public static final String PHASE_STARTING = "starting";
    public static final String PHASE_NEEDS_LOGIN = "needs_login";
    public static final String PHASE_NEEDS_MACHINE_AUTH = "needs_machine_auth";
    public static final String PHASE_RUNNING = "running";
    public static final String PHASE_ERROR = "error";

    public static final String MODE_DIRECT = "direct";
    public static final String MODE_RELAY = "relay";
    public static final String MODE_IDLE = "idle";

    public static final String LOOPBACK_HOST = "127.0.0.1";
    public static final int DEFAULT_BASE_PORT = 47989;

    private static final String ANDROID_HOSTNAME_SUFFIX = "-sl-android";
    private static final String DEFAULT_HOSTNAME_BASE = "sidelantern";
    private static final int MAX_DNS_LABEL_LEN = 63;

    public static final class Peer {
        public final String id;
        public final String hostname;
        public final String dnsName;
        public final String ip;
        public final String os;
        public final boolean online;
        public final boolean isSideLantern;
        public final String connectionMode;
        public final String relay;

        public Peer(String id,
                    String hostname,
                    String dnsName,
                    String ip,
                    String os,
                    boolean online,
                    boolean isSideLantern) {
            this(id, hostname, dnsName, ip, os, online, isSideLantern, MODE_IDLE, "");
        }

        public Peer(String id,
                    String hostname,
                    String dnsName,
                    String ip,
                    String os,
                    boolean online,
                    boolean isSideLantern,
                    String connectionMode,
                    String relay) {
            this.id = id != null ? id : "";
            this.hostname = hostname != null ? hostname : "";
            this.dnsName = dnsName != null ? dnsName : "";
            this.ip = ip != null ? ip : "";
            this.os = os != null ? os : "";
            this.online = online;
            this.isSideLantern = isSideLantern;
            this.connectionMode = (connectionMode != null && !connectionMode.isEmpty())
                    ? connectionMode : MODE_IDLE;
            this.relay = relay != null ? relay : "";
        }

        public boolean isDirect() {
            return MODE_DIRECT.equals(connectionMode);
        }

        public boolean isRelay() {
            return MODE_RELAY.equals(connectionMode);
        }

        public String displayName() {
            if (!hostname.isEmpty()) {
                return hostname;
            }
            if (!dnsName.isEmpty()) {
                return dnsName;
            }
            return ip;
        }
    }

    public final String phase;
    public final String ip;
    public final String dnsName;
    public final String hostname;
    public final String authUrl;
    public final String targetIp;
    public final int targetBasePort;
    public final String connectionMode;
    public final String relay;
    public final String error;
    public final List<Peer> peers;

    public TailscaleState(String phase,
                          String ip,
                          String dnsName,
                          String hostname,
                          String authUrl,
                          String targetIp,
                          int targetBasePort,
                          String error,
                          List<Peer> peers) {
        this(phase, ip, dnsName, hostname, authUrl, targetIp, targetBasePort, "", "", error, peers);
    }

    public TailscaleState(String phase,
                          String ip,
                          String dnsName,
                          String hostname,
                          String authUrl,
                          String targetIp,
                          int targetBasePort,
                          String connectionMode,
                          String relay,
                          String error,
                          List<Peer> peers) {
        this.phase = phase != null && !phase.isEmpty() ? phase : PHASE_STOPPED;
        this.ip = ip != null ? ip : "";
        this.dnsName = dnsName != null ? dnsName : "";
        this.hostname = hostname != null ? hostname : "";
        this.authUrl = isValidAuthUrl(authUrl) ? authUrl : "";
        this.targetIp = targetIp != null ? targetIp : "";
        this.targetBasePort = targetBasePort > 0 ? targetBasePort : DEFAULT_BASE_PORT;
        this.connectionMode = connectionMode != null ? connectionMode : "";
        this.relay = relay != null ? relay : "";
        this.error = error != null ? error : "";
        this.peers = peers != null
                ? Collections.unmodifiableList(new ArrayList<>(peers))
                : Collections.emptyList();
    }

    public static TailscaleState stopped() {
        return new TailscaleState(
                PHASE_STOPPED, "", "", "", "", "", DEFAULT_BASE_PORT, "", Collections.emptyList());
    }

    public static TailscaleState errorState(String errorMessage) {
        return new TailscaleState(
                PHASE_ERROR, "", "", "", "", "", DEFAULT_BASE_PORT, errorMessage, Collections.emptyList());
    }

    public boolean isRunning() {
        return PHASE_RUNNING.equals(phase);
    }

    public boolean needsLogin() {
        return PHASE_NEEDS_LOGIN.equals(phase);
    }

    public static TailscaleState parse(String stateJson) {
        if (stateJson == null || stateJson.trim().isEmpty()) {
            return stopped();
        }
        try {
            JSONObject obj = new JSONObject(stateJson);
            String phase = obj.optString("phase", PHASE_STOPPED);
            String ip = obj.optString("ip", "");
            String dnsName = obj.optString("dnsName", "");
            String hostname = obj.optString("hostname", "");
            String authUrl = obj.optString("authUrl", "");
            String targetIp = obj.optString("targetIp", "");
            int targetBasePort = obj.optInt("targetBasePort", DEFAULT_BASE_PORT);
            String connectionMode = obj.optString("connectionMode", "");
            String relay = obj.optString("relay", "");
            String error = obj.optString("error", "");

            List<Peer> parsedPeers = new ArrayList<>();
            JSONArray peersArr = obj.optJSONArray("peers");
            if (peersArr != null) {
                for (int i = 0; i < peersArr.length(); i++) {
                    JSONObject p = peersArr.optJSONObject(i);
                    if (p == null) {
                        continue;
                    }
                    String pHostname = p.optString("hostname", "");
                    boolean isSl = p.has("isSideLantern")
                            ? p.optBoolean("isSideLantern", false)
                            : pHostname.toLowerCase(Locale.ROOT).endsWith("-sl-server");
                    parsedPeers.add(new Peer(
                            p.optString("id", ""),
                            pHostname,
                            p.optString("dnsName", ""),
                            p.optString("ip", ""),
                            p.optString("os", ""),
                            p.optBoolean("online", false),
                            isSl,
                            p.optString("connectionMode", MODE_IDLE),
                            p.optString("relay", "")
                    ));
                }
            }

            return new TailscaleState(
                    phase, ip, dnsName, hostname, authUrl, targetIp, targetBasePort,
                    connectionMode, relay, error, parsedPeers);
        } catch (JSONException e) {
            return stopped();
        }
    }

    /**
     * Validates that an auth URL is strictly HTTPS on tailscale.com or *.tailscale.com.
     */
    public static boolean isValidAuthUrl(String url) {
        if (url == null || url.isEmpty()) {
            return false;
        }
        for (int i = 0; i < url.length(); i++) {
            if (Character.isWhitespace(url.charAt(i))) {
                return false;
            }
        }
        try {
            URI uri = new URI(url);
            if (!"https".equalsIgnoreCase(uri.getScheme())) {
                return false;
            }
            if (uri.getUserInfo() != null) {
                return false;
            }
            String host = uri.getHost();
            if (host == null || host.isEmpty()) {
                return false;
            }
            String lower = host.toLowerCase(Locale.ROOT);
            return "tailscale.com".equals(lower) || lower.endsWith(".tailscale.com");
        } catch (URISyntaxException e) {
            return false;
        }
    }

    /**
     * Formats an Android device name into a DNS-safe Tailscale hostname ending in
     * {@code -sl-android} (max 63 chars, lowercase ASCII alphanumeric + hyphen).
     */
    public static String formatClientHostname(String rawDeviceName) {
        String base = rawDeviceName != null ? rawDeviceName.trim() : "";
        if (base.toLowerCase(Locale.ROOT).endsWith(".local")) {
            base = base.substring(0, base.length() - ".local".length());
        }

        StringBuilder sanitized = new StringBuilder();
        boolean lastWasHyphen = false;
        for (int i = 0; i < base.length(); i++) {
            char c = Character.toLowerCase(base.charAt(i));
            if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
                sanitized.append(c);
                lastWasHyphen = false;
            } else if (!lastWasHyphen && sanitized.length() > 0) {
                sanitized.append('-');
                lastWasHyphen = true;
            }
        }

        String cleaned = trimTrailingHyphens(sanitized.toString());
        if (cleaned.isEmpty()) {
            cleaned = DEFAULT_HOSTNAME_BASE;
        }

        int maxBaseLen = MAX_DNS_LABEL_LEN - ANDROID_HOSTNAME_SUFFIX.length();
        if (cleaned.length() > maxBaseLen) {
            cleaned = trimTrailingHyphens(cleaned.substring(0, maxBaseLen));
            if (cleaned.isEmpty()) {
                cleaned = DEFAULT_HOSTNAME_BASE;
            }
        }

        return cleaned + ANDROID_HOSTNAME_SUFFIX;
    }

    /**
     * Returns true when {@code hostAddress} points to the local loopback proxy
     * while an embedded Tailscale target is active.
     */
    public static boolean isLoopbackProxyActive(String hostAddress, String activeTargetIp) {
        if (hostAddress == null || activeTargetIp == null || activeTargetIp.isEmpty()) {
            return false;
        }
        return LOOPBACK_HOST.equals(hostAddress) || "localhost".equalsIgnoreCase(hostAddress);
    }

    /**
     * Returns true when background host polling should preserve the 127.0.0.1 loopback
     * route and ONLINE state for {@code hostUuid} instead of overwriting it with LAN/WAN
     * addresses or flipping it OFFLINE during transient DERP relay latency.
     */
    public static boolean shouldPreserveLoopbackTarget(String hostUuid,
                                                       String activeTargetUuid,
                                                       String activeTargetIp,
                                                       String phase) {
        return PHASE_RUNNING.equals(phase)
                && hostUuid != null && !hostUuid.isEmpty()
                && hostUuid.equals(activeTargetUuid)
                && activeTargetIp != null && !activeTargetIp.isEmpty();
    }

    /**
     * Finds an online Tailnet peer matching the given local host name (comparing
     * normalized hostnames with any {@code -sl-server} or {@code .local} suffix stripped).
     */
    public static Peer findMatchingOnlinePeer(String hostName, List<Peer> peers) {
        if (hostName == null || hostName.trim().isEmpty() || peers == null || peers.isEmpty()) {
            return null;
        }
        String normalizedHost = normalizeHostKey(hostName);
        if (normalizedHost.isEmpty()) {
            return null;
        }
        for (Peer peer : peers) {
            if (peer == null || !peer.online || peer.ip.isEmpty()) {
                continue;
            }
            if (normalizedHost.equals(normalizeHostKey(peer.hostname))) {
                return peer;
            }
        }
        return null;
    }

    private static String normalizeHostKey(String name) {
        if (name == null) {
            return "";
        }
        String lower = name.trim().toLowerCase(Locale.ROOT);
        if (lower.endsWith(".local")) {
            lower = lower.substring(0, lower.length() - ".local".length());
        }
        if (lower.endsWith("-sl-server")) {
            lower = lower.substring(0, lower.length() - "-sl-server".length());
        }
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < lower.length(); i++) {
            char c = lower.charAt(i);
            if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
                sb.append(c);
            }
        }
        return sb.toString();
    }

    private static String trimTrailingHyphens(String s) {
        int end = s.length();
        while (end > 0 && s.charAt(end - 1) == '-') {
            end--;
        }
        return s.substring(0, end);
    }
}
