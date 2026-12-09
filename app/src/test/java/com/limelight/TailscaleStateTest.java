package com.limelight;

import com.limelight.tailscale.TailscaleState;

import org.junit.Test;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class TailscaleStateTest {

    @Test
    public void parsesRunningStateWithPeersAndTarget() {
        String json = "{"
                + "\"phase\":\"running\","
                + "\"ip\":\"100.64.0.10\","
                + "\"dnsName\":\"pixel-8-sl-android.tail123.ts.net.\","
                + "\"hostname\":\"pixel-8-sl-android\","
                + "\"authUrl\":\"\","
                + "\"targetIp\":\"100.64.0.2\","
                + "\"targetBasePort\":47989,"
                + "\"error\":\"\","
                + "\"peers\":["
                + "{\"id\":\"n1\",\"hostname\":\"macbook-sl-server\",\"dnsName\":\"macbook-sl-server.tail123.ts.net.\",\"ip\":\"100.64.0.2\",\"os\":\"macOS\",\"online\":true,\"isSideLantern\":true},"
                + "{\"id\":\"n2\",\"hostname\":\"office-pc\",\"dnsName\":\"office-pc.tail123.ts.net.\",\"ip\":\"100.64.0.3\",\"os\":\"windows\",\"online\":false,\"isSideLantern\":false}"
                + "]"
                + "}";

        TailscaleState state = TailscaleState.parse(json);
        assertEquals(TailscaleState.PHASE_RUNNING, state.phase);
        assertTrue(state.isRunning());
        assertFalse(state.needsLogin());
        assertEquals("100.64.0.10", state.ip);
        assertEquals("pixel-8-sl-android", state.hostname);
        assertEquals("100.64.0.2", state.targetIp);
        assertEquals(47989, state.targetBasePort);
        assertEquals(2, state.peers.size());

        TailscaleState.Peer first = state.peers.get(0);
        assertEquals("macbook-sl-server", first.hostname);
        assertEquals("100.64.0.2", first.ip);
        assertTrue(first.online);
        assertTrue(first.isSideLantern);

        TailscaleState.Peer second = state.peers.get(1);
        assertEquals("office-pc", second.hostname);
        assertFalse(second.online);
        assertFalse(second.isSideLantern);
    }

    @Test
    public void validatesAuthUrlStrictly() {
        assertTrue(TailscaleState.isValidAuthUrl("https://login.tailscale.com/a/1234567890"));
        assertTrue(TailscaleState.isValidAuthUrl("https://tailscale.com/login"));
        assertTrue(TailscaleState.isValidAuthUrl("https://sub.login.tailscale.com/path?x=1"));

        assertFalse(TailscaleState.isValidAuthUrl("http://login.tailscale.com/a/123"));
        assertFalse(TailscaleState.isValidAuthUrl("https://evil-tailscale.com/a/123"));
        assertFalse(TailscaleState.isValidAuthUrl("https://tailscale.com.evil.com/a/123"));
        assertFalse(TailscaleState.isValidAuthUrl("https://user@login.tailscale.com/a/123"));
        assertFalse(TailscaleState.isValidAuthUrl("javascript:alert(1)"));
        assertFalse(TailscaleState.isValidAuthUrl(""));
        assertFalse(TailscaleState.isValidAuthUrl(null));

        TailscaleState withBadAuth = TailscaleState.parse(
                "{\"phase\":\"needs_login\",\"authUrl\":\"https://evil.example.com/phish\"}");
        assertTrue(withBadAuth.needsLogin());
        assertEquals("", withBadAuth.authUrl);

        TailscaleState withGoodAuth = TailscaleState.parse(
                "{\"phase\":\"needs_login\",\"authUrl\":\"https://login.tailscale.com/a/abc\"}");
        assertTrue(withGoodAuth.needsLogin());
        assertEquals("https://login.tailscale.com/a/abc", withGoodAuth.authUrl);
    }

    @Test
    public void handlesEmptyAndMalformedJsonGracefully() {
        TailscaleState empty = TailscaleState.parse("");
        assertEquals(TailscaleState.PHASE_STOPPED, empty.phase);
        assertTrue(empty.peers.isEmpty());

        TailscaleState malformed = TailscaleState.parse("{bad json");
        assertEquals(TailscaleState.PHASE_STOPPED, malformed.phase);

        TailscaleState nullJson = TailscaleState.parse(null);
        assertEquals(TailscaleState.PHASE_STOPPED, nullJson.phase);
    }

    @Test
    public void formatsClientHostnameToDnsSafeSlAndroidSuffix() {
        assertEquals("pixel-8-pro-sl-android",
                TailscaleState.formatClientHostname("Pixel 8 Pro"));
        assertEquals("my-phone-sl-android",
                TailscaleState.formatClientHostname("My_Phone.local"));
        assertEquals("galaxy-s24-sl-android",
                TailscaleState.formatClientHostname("  Galaxy---S24!!  "));
        assertEquals("sidelantern-sl-android",
                TailscaleState.formatClientHostname("中文设备"));
        assertEquals("sidelantern-sl-android",
                TailscaleState.formatClientHostname(""));
        assertEquals("sidelantern-sl-android",
                TailscaleState.formatClientHostname(null));

        String longName = "a".repeat(80);
        String formatted = TailscaleState.formatClientHostname(longName);
        assertEquals(63, formatted.length());
        assertTrue(formatted.endsWith("-sl-android"));

        // Truncation landing on a hyphen must not produce "--sl-android"
        String boundaryHyphen = "a".repeat(51) + " bbbbb";
        String formattedBoundary = TailscaleState.formatClientHostname(boundaryHyphen);
        assertTrue(formattedBoundary.length() <= 63);
        assertFalse(formattedBoundary.contains("--"));
        assertTrue(formattedBoundary.endsWith("-sl-android"));
    }

    @Test
    public void detectsLoopbackProxyActiveForMtuSafety() {
        assertTrue(TailscaleState.isLoopbackProxyActive("127.0.0.1", "100.64.0.2"));
        assertTrue(TailscaleState.isLoopbackProxyActive("localhost", "100.64.0.2"));
        assertFalse(TailscaleState.isLoopbackProxyActive("192.168.1.20", "100.64.0.2"));
        assertFalse(TailscaleState.isLoopbackProxyActive("127.0.0.1", ""));
        assertFalse(TailscaleState.isLoopbackProxyActive("127.0.0.1", null));
        assertFalse(TailscaleState.isLoopbackProxyActive(null, "100.64.0.2"));
    }

    @Test
    public void parsesConnectionModeAndRelayOnStateAndPeers() {
        String json = "{"
                + "\"phase\":\"running\","
                + "\"ip\":\"100.64.0.10\","
                + "\"targetIp\":\"100.64.0.3\","
                + "\"targetBasePort\":47989,"
                + "\"connectionMode\":\"relay\","
                + "\"relay\":\"hkg\","
                + "\"peers\":["
                + "{\"id\":\"p1\",\"hostname\":\"mac-sl-server\",\"ip\":\"100.64.0.2\",\"online\":true,\"isSideLantern\":true,\"connectionMode\":\"direct\",\"relay\":\"\"},"
                + "{\"id\":\"p2\",\"hostname\":\"win-sl-server\",\"ip\":\"100.64.0.3\",\"online\":true,\"isSideLantern\":true,\"connectionMode\":\"relay\",\"relay\":\"hkg\"},"
                + "{\"id\":\"p3\",\"hostname\":\"idle-box\",\"ip\":\"100.64.0.4\",\"online\":true,\"isSideLantern\":false}"
                + "]"
                + "}";

        TailscaleState state = TailscaleState.parse(json);
        assertEquals(TailscaleState.MODE_RELAY, state.connectionMode);
        assertEquals("hkg", state.relay);
        assertEquals(3, state.peers.size());

        TailscaleState.Peer directPeer = state.peers.get(0);
        assertEquals(TailscaleState.MODE_DIRECT, directPeer.connectionMode);
        assertTrue(directPeer.isDirect());
        assertFalse(directPeer.isRelay());
        assertEquals("", directPeer.relay);

        TailscaleState.Peer relayPeer = state.peers.get(1);
        assertEquals(TailscaleState.MODE_RELAY, relayPeer.connectionMode);
        assertTrue(relayPeer.isRelay());
        assertFalse(relayPeer.isDirect());
        assertEquals("hkg", relayPeer.relay);

        // Omitted connectionMode / relay default safely to idle / ""
        TailscaleState.Peer omittedPeer = state.peers.get(2);
        assertEquals(TailscaleState.MODE_IDLE, omittedPeer.connectionMode);
        assertFalse(omittedPeer.isDirect());
        assertFalse(omittedPeer.isRelay());
        assertEquals("", omittedPeer.relay);

        // Omitted top-level connectionMode / relay default to ""
        TailscaleState noMode = TailscaleState.parse("{\"phase\":\"running\"}");
        assertEquals("", noMode.connectionMode);
        assertEquals("", noMode.relay);
    }

    @Test
    public void preservesLoopbackTargetOnlyWhenRunningAndMatchingUuid() {
        assertTrue(TailscaleState.shouldPreserveLoopbackTarget(
                "uuid-1", "uuid-1", "100.64.0.2", TailscaleState.PHASE_RUNNING));
        assertFalse(TailscaleState.shouldPreserveLoopbackTarget(
                "uuid-2", "uuid-1", "100.64.0.2", TailscaleState.PHASE_RUNNING));
        assertFalse(TailscaleState.shouldPreserveLoopbackTarget(
                "uuid-1", "uuid-1", "", TailscaleState.PHASE_RUNNING));
        assertFalse(TailscaleState.shouldPreserveLoopbackTarget(
                "uuid-1", "uuid-1", "100.64.0.2", TailscaleState.PHASE_STOPPED));
        assertFalse(TailscaleState.shouldPreserveLoopbackTarget(
                null, "uuid-1", "100.64.0.2", TailscaleState.PHASE_RUNNING));
    }

    @Test
    public void matchesOnlineTailnetPeerForOfflineHost() {
        TailscaleState state = TailscaleState.parse("{"
                + "\"phase\":\"running\","
                + "\"peers\":["
                + "{\"id\":\"p1\",\"hostname\":\"macbook-pro-sl-server\",\"ip\":\"100.64.0.2\",\"online\":true,\"isSideLantern\":true},"
                + "{\"id\":\"p2\",\"hostname\":\"offline-mac-sl-server\",\"ip\":\"100.64.0.3\",\"online\":false,\"isSideLantern\":true}"
                + "]"
                + "}");

        TailscaleState.Peer match = TailscaleState.findMatchingOnlinePeer("MacBook Pro.local", state.peers);
        assertTrue(match != null);
        assertEquals("100.64.0.2", match.ip);

        // Offline peer must not match
        assertEquals(null, TailscaleState.findMatchingOnlinePeer("offline-mac", state.peers));
        // Non-existent host must not match
        assertEquals(null, TailscaleState.findMatchingOnlinePeer("unknown-pc", state.peers));
    }
}
