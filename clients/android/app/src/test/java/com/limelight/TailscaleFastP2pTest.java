package com.limelight;

import com.limelight.nvstream.ManualVideoController;
import com.limelight.nvstream.http.ManualVideoSettings;
import com.limelight.tailscale.TailscaleFastP2pHelper;
import com.limelight.tailscale.TailscaleFastP2pHelper.CardBadgeKind;
import com.limelight.tailscale.TailscaleFastP2pHelper.DirectObservationAction;
import com.limelight.tailscale.TailscaleFastP2pHelper.PreLaunchResult;
import com.limelight.tailscale.TailscaleFastP2pHelper.RelayBitrateSession;
import com.limelight.tailscale.TailscaleState;

import org.junit.Test;

import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class TailscaleFastP2pTest {

    @Test
    public void formatsWarmupIpsCsvTrimmedAndDeduplicated() {
        assertEquals("", TailscaleFastP2pHelper.formatWarmupIpsCsv(null));
        assertEquals("", TailscaleFastP2pHelper.formatWarmupIpsCsv(Collections.emptyList()));
        assertEquals("", TailscaleFastP2pHelper.formatWarmupIpsCsv(Arrays.asList(null, "", "   ")));
        assertEquals("100.64.0.2,100.64.0.3",
                TailscaleFastP2pHelper.formatWarmupIpsCsv(Arrays.asList(
                        " 100.64.0.2 ", "", null, "100.64.0.3", "100.64.0.2")));
    }

    @Test
    public void clampsWaitForDirectTimeoutToContractBounds() {
        assertEquals(0, TailscaleFastP2pHelper.clampWaitDirectTimeoutMs(-500));
        assertEquals(0, TailscaleFastP2pHelper.clampWaitDirectTimeoutMs(0));
        assertEquals(1500, TailscaleFastP2pHelper.clampWaitDirectTimeoutMs(1500));
        assertEquals(3000, TailscaleFastP2pHelper.clampWaitDirectTimeoutMs(3000));
        assertEquals(3000, TailscaleFastP2pHelper.clampWaitDirectTimeoutMs(9999));
    }

    @Test
    public void resolvesPeerConnectionModeFromPeersAndTargetFallback() {
        TailscaleState.Peer directPeer = new TailscaleState.Peer(
                "n1", "pc1", "pc1.ts.net", "100.64.0.2", "windows", true, true,
                TailscaleState.MODE_DIRECT, "");
        TailscaleState.Peer relayPeer = new TailscaleState.Peer(
                "n2", "pc2", "pc2.ts.net", "100.64.0.3", "windows", true, true,
                TailscaleState.MODE_RELAY, "hkg");
        TailscaleState.Peer idlePeerWithTargetRelay = new TailscaleState.Peer(
                "n3", "pc3", "pc3.ts.net", "100.64.0.4", "macos", true, true,
                TailscaleState.MODE_IDLE, "");
        TailscaleState.Peer idlePeerWithRelayRegion = new TailscaleState.Peer(
                "n4", "pc4", "pc4.ts.net", "100.64.0.5", "linux", true, true,
                TailscaleState.MODE_IDLE, "sin");

        TailscaleState state = new TailscaleState(
                TailscaleState.PHASE_RUNNING,
                "100.64.0.10", "", "pixel-sl-android", "",
                "100.64.0.4", 47989,
                TailscaleState.MODE_RELAY, "hkg", "",
                Arrays.asList(directPeer, relayPeer, idlePeerWithTargetRelay, idlePeerWithRelayRegion));

        assertEquals(TailscaleState.MODE_DIRECT,
                TailscaleFastP2pHelper.resolvePeerConnectionMode(state, "100.64.0.2"));
        assertEquals(TailscaleState.MODE_RELAY,
                TailscaleFastP2pHelper.resolvePeerConnectionMode(state, "100.64.0.3"));
        assertEquals(TailscaleState.MODE_RELAY,
                TailscaleFastP2pHelper.resolvePeerConnectionMode(state, "100.64.0.4"));
        assertEquals(TailscaleState.MODE_RELAY,
                TailscaleFastP2pHelper.resolvePeerConnectionMode(state, "100.64.0.5"));
        assertEquals(TailscaleState.MODE_IDLE,
                TailscaleFastP2pHelper.resolvePeerConnectionMode(state, "100.64.0.99"));
        assertEquals(TailscaleState.MODE_IDLE,
                TailscaleFastP2pHelper.resolvePeerConnectionMode(null, "100.64.0.2"));
        assertEquals(TailscaleState.MODE_IDLE,
                TailscaleFastP2pHelper.resolvePeerConnectionMode(state, ""));
    }

    @Test
    public void twoSecondGraceWindowTransitionsRelayToOptimizingThenLimited() {
        long t0 = 10_000L;
        long deadline = TailscaleFastP2pHelper.computeGraceDeadlineMs(0L, t0);
        assertEquals(12_000L, deadline);

        // Extending from an earlier timestamp never moves an existing later deadline backward
        assertEquals(12_000L, TailscaleFastP2pHelper.computeGraceDeadlineMs(deadline, t0 - 500L));
        assertEquals(12_500L, TailscaleFastP2pHelper.computeGraceDeadlineMs(deadline, t0 + 500L));

        assertTrue(TailscaleFastP2pHelper.isInDirectOptimizationGrace(deadline, 10_000L));
        assertTrue(TailscaleFastP2pHelper.isInDirectOptimizationGrace(deadline, 11_999L));
        assertEquals(1L, TailscaleFastP2pHelper.remainingGraceMs(deadline, 11_999L));

        assertFalse(TailscaleFastP2pHelper.isInDirectOptimizationGrace(deadline, 12_000L));
        assertEquals(0L, TailscaleFastP2pHelper.remainingGraceMs(deadline, 12_000L));
        assertFalse(TailscaleFastP2pHelper.isInDirectOptimizationGrace(0L, 10_000L));

        // Online relay within 2s grace -> calm "Optimizing direct link..."
        assertEquals(CardBadgeKind.OPTIMIZING_DIRECT, TailscaleFastP2pHelper.resolveCardBadge(
                true, false, false, TailscaleState.HostRoute.TAILSCALE_RELAY, true));

        // Online relay after 2s grace expires -> plain "Online · Relay (Limited)"
        assertEquals(CardBadgeKind.ONLINE_RELAY_LIMITED, TailscaleFastP2pHelper.resolveCardBadge(
                true, false, false, TailscaleState.HostRoute.TAILSCALE_RELAY, false));

        // Direct P2P shows "Online · Direct" immediately even while inside the 2s grace window
        assertEquals(CardBadgeKind.ONLINE_DIRECT, TailscaleFastP2pHelper.resolveCardBadge(
                true, false, false, TailscaleState.HostRoute.TAILSCALE_DIRECT, true));
        assertEquals(CardBadgeKind.ONLINE_LAN, TailscaleFastP2pHelper.resolveCardBadge(
                true, false, false, TailscaleState.HostRoute.LAN, true));
        assertEquals(CardBadgeKind.ONLINE_WAN, TailscaleFastP2pHelper.resolveCardBadge(
                true, false, false, TailscaleState.HostRoute.WAN, false));
        assertEquals(CardBadgeKind.ONLINE_GENERIC, TailscaleFastP2pHelper.resolveCardBadge(
                true, false, false, TailscaleState.HostRoute.NONE, false));
        assertEquals(CardBadgeKind.OFFLINE, TailscaleFastP2pHelper.resolveCardBadge(
                false, true, false, TailscaleState.HostRoute.NONE, false));
        assertEquals(CardBadgeKind.RECONNECTING, TailscaleFastP2pHelper.resolveCardBadge(
                false, false, true, TailscaleState.HostRoute.NONE, false));
        assertEquals(CardBadgeKind.CONNECTING, TailscaleFastP2pHelper.resolveCardBadge(
                false, false, false, TailscaleState.HostRoute.NONE, false));
    }

    @Test
    public void preLaunchRelayCapReducesSessionBitrateWithoutExceedingUserPreference() {
        assertEquals(6000, TailscaleFastP2pHelper.computeRelayCappedBitrateKbps(15000));
        assertEquals(6000, TailscaleFastP2pHelper.computeRelayCappedBitrateKbps(6000));
        assertEquals(4000, TailscaleFastP2pHelper.computeRelayCappedBitrateKbps(4000));
        assertEquals(6000, TailscaleFastP2pHelper.computeRelayCappedBitrateKbps(0));

        RelayBitrateSession session = new RelayBitrateSession();

        // Tailscale relay with 15 Mbps configured -> session capped to 6 Mbps, target saved
        PreLaunchResult capped = session.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);
        assertTrue(capped.capped);
        assertEquals(6000, capped.launchBitrateKbps);
        assertEquals(15000, capped.savedTargetRemoteBitrateKbps);
        assertTrue(session.isRelayBitrateCapped());
        assertEquals(6000, session.getActiveSessionBitrateKbps());
        assertEquals(15000, session.getSavedTargetRemoteBitrateKbps());
        assertFalse(session.isUserManuallyAdjustedBitrate());

        // Tailscale relay with 4 Mbps already <= 6 Mbps -> not reduced, no restore needed
        PreLaunchResult alreadyLow = session.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 4000);
        assertFalse(alreadyLow.capped);
        assertEquals(4000, alreadyLow.launchBitrateKbps);
        assertFalse(session.isRelayBitrateCapped());

        // Tailscale direct -> full user remote bitrate
        PreLaunchResult direct = session.evaluatePreLaunch(true, TailscaleState.MODE_DIRECT, 20000);
        assertFalse(direct.capped);
        assertEquals(20000, direct.launchBitrateKbps);
        assertFalse(session.isRelayBitrateCapped());

        // Non-Tailscale (LAN) route -> never capped even if mode string says relay
        PreLaunchResult lan = session.evaluatePreLaunch(false, TailscaleState.MODE_RELAY, 50000);
        assertFalse(lan.capped);
        assertEquals(50000, lan.launchBitrateKbps);
        assertFalse(session.isRelayBitrateCapped());
    }

    @Test
    public void midStreamRelayToDirectUpgradeDebouncesAndRestoresOnConfirmedSuccess() {
        RelayBitrateSession session = new RelayBitrateSession();
        session.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 18000);
        assertTrue(session.shouldObserveDirectUpgrade());

        // Staying on relay -> no action
        assertEquals(DirectObservationAction.NONE,
                session.onPeerConnectionModeObserved(TailscaleState.MODE_RELAY));

        // Peer transitions relay -> direct -> schedule 1s debounce
        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                session.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));
        assertTrue(session.isDirectUpgradePendingDebounce());

        // Repeated direct state notifications during debounce do not reschedule
        assertEquals(DirectObservationAction.NONE,
                session.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));

        // Brief flap back to relay cancels debounce
        assertEquals(DirectObservationAction.CANCEL_DEBOUNCE,
                session.onPeerConnectionModeObserved(TailscaleState.MODE_RELAY));
        assertFalse(session.isDirectUpgradePendingDebounce());
        assertEquals(0, session.onDirectDebounceElapsed(TailscaleState.MODE_RELAY, true));

        // Stabilizes on direct -> debounce completes -> returns saved 18000 kbps
        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                session.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));
        assertEquals(18000, session.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, true));
        assertTrue(session.isRestoreInFlight());
        assertFalse(session.shouldObserveDirectUpgrade());

        // Host confirms manual-video apply -> clears cap, updates session bitrate, returns true for Toast
        assertTrue(session.onManualVideoBitrateApplied());
        assertFalse(session.isRelayBitrateCapped());
        assertFalse(session.isRestoreInFlight());
        assertEquals(18000, session.getActiveSessionBitrateKbps());
        assertFalse(session.shouldObserveDirectUpgrade());
    }

    @Test
    public void defersRestoreUntilManualVideoBecomesAvailableAndHandlesFailure() {
        RelayBitrateSession session = new RelayBitrateSession();
        session.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);

        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                session.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));
        // Debounce fires while ManualVideoController is still LOADING
        assertEquals(0, session.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, false));
        assertTrue(session.isRestoreWaitingForManualVideo());

        // ManualVideo becomes READY while still direct -> dispatches restore
        assertEquals(15000, session.onManualVideoBecameAvailable(TailscaleState.MODE_DIRECT));
        assertFalse(session.isRestoreWaitingForManualVideo());
        assertTrue(session.isRestoreInFlight());

        // Transient failure clears in-flight without marking restored
        session.onManualVideoRestoreFailed(false);
        assertFalse(session.isRestoreInFlight());
        assertTrue(session.isRelayBitrateCapped());
        assertEquals(6000, session.getActiveSessionBitrateKbps());

        // Permanent unavailable stops further observation
        session.onManualVideoRestoreFailed(true);
        assertFalse(session.isRelayBitrateCapped());
        assertFalse(session.shouldObserveDirectUpgrade());
    }

    @Test
    public void manualBitrateSeekBarTouchOrCommitSuppressesAutoRestoreImmediately() {
        // Case 1: User touches SeekBar while direct debounce is pending
        RelayBitrateSession session1 = new RelayBitrateSession();
        session1.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);
        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                session1.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));

        assertTrue(session1.onUserManualBitrateInteraction(0));
        assertTrue(session1.isUserManuallyAdjustedBitrate());
        assertFalse(session1.isRelayBitrateCapped());
        assertFalse(session1.isDirectUpgradePendingDebounce());
        assertEquals(0, session1.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, true));
        assertEquals(DirectObservationAction.NONE,
                session1.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));

        // Case 2: User commits manual bitrate while auto-restore is already in-flight
        RelayBitrateSession session2 = new RelayBitrateSession();
        session2.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);
        session2.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT);
        assertEquals(15000, session2.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, true));
        assertTrue(session2.isRestoreInFlight());

        session2.onUserManualBitrateInteraction(9000);
        assertEquals(9000, session2.getActiveSessionBitrateKbps());
        // Earlier in-flight host confirmation must NOT overwrite user's 9000 kbps or trigger auto-restore toast
        assertFalse(session2.onManualVideoBitrateApplied());
        assertEquals(9000, session2.getActiveSessionBitrateKbps());
    }

    @Test
    public void activityPauseCancelsPendingDebounceAndResetClearsAllSessionState() {
        RelayBitrateSession session = new RelayBitrateSession();
        session.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);
        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                session.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));

        session.onActivityPaused();
        assertFalse(session.isDirectUpgradePendingDebounce());
        // Still remembers session was capped so if activity resumes it can observe again
        assertTrue(session.isRelayBitrateCapped());
        assertTrue(session.shouldObserveDirectUpgrade());

        session.reset();
        assertFalse(session.isRelayBitrateCapped());
        assertFalse(session.isUserManuallyAdjustedBitrate());
        assertEquals(0, session.getActiveSessionBitrateKbps());
        assertEquals(0, session.getSavedTargetRemoteBitrateKbps());
        assertEquals(0, session.getRestoreAttempts());
    }

    @Test
    public void staleHostRoutesNeverMisclassifyLanOrDirectWanStreamsAsTailscale() {
        // Direct LAN IPs and local hostnames MUST return "" even when stale hostRouteIsTailscale is true
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "192.168.1.50", true, false, "100.64.0.5", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "10.0.0.12", true, false, "100.64.0.5", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "172.16.0.5", true, false, "100.64.0.5", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "MacBook.local", true, false, "100.64.0.5", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "desktop", true, false, "100.64.0.5", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "fe80::1", true, false, "100.64.0.5", "100.64.0.5"));

        // Direct numeric WAN IPs MUST also return "" instead of falling back to stale Tailscale routes
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "203.0.113.5", true, false, "100.64.0.5", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "2001:db8::1", true, false, "100.64.0.5", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "[2001:db8::1]", true, false, "100.64.0.5", "100.64.0.5"));

        // True Tailscale routes resolve properly
        assertEquals("100.64.0.5", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "100.64.0.5", false, false, "", ""));
        assertEquals("fd7a:115c:a1e0::1", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "fd7a:115c:a1e0::1", false, false, "", ""));
        assertEquals("100.64.0.5", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "127.0.0.1", true, true, "100.64.0.5", "100.64.0.9"));
        assertEquals("100.64.0.9", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "127.0.0.1", true, false, "100.64.0.5", "100.64.0.9"));
        assertEquals("100.64.0.5", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "my-pc.tail123.ts.net", true, false, "", "100.64.0.5"));
        assertEquals("", TailscaleFastP2pHelper.resolveTailscaleTargetIp(
                "my-pc.example.com", false, false, "", "100.64.0.5"));
    }

    @Test
    public void autoRestoreCapsTransientRetriesAndStopsImmediatelyOnNonRetryableErrors() {
        // Non-retryable error (encoder_rejected) terminates retries after 1 attempt
        RelayBitrateSession rejectedSession = new RelayBitrateSession();
        rejectedSession.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);
        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                rejectedSession.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));
        assertEquals(15000, rejectedSession.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, true));
        assertEquals(1, rejectedSession.getRestoreAttempts());

        rejectedSession.onManualVideoRestoreFailed(false, "encoder_rejected");
        assertFalse(rejectedSession.isRestoreInFlight());
        assertFalse(rejectedSession.isRelayBitrateCapped());
        assertFalse(rejectedSession.shouldObserveDirectUpgrade());
        assertEquals(DirectObservationAction.NONE,
                rejectedSession.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));

        assertTrue(TailscaleFastP2pHelper.isNonRetryableManualVideoFailure("invalid_video_settings", false));
        assertTrue(TailscaleFastP2pHelper.isNonRetryableManualVideoFailure("host_video_limit", false));
        assertTrue(TailscaleFastP2pHelper.isNonRetryableManualVideoFailure("stale_session", false));
        assertFalse(TailscaleFastP2pHelper.isNonRetryableManualVideoFailure(null, false));

        // Transient error (null reason) retries up to MAX_AUTO_RESTORE_ATTEMPTS (2) then stops
        RelayBitrateSession transientSession = new RelayBitrateSession();
        transientSession.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);

        // Attempt 1
        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                transientSession.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));
        assertEquals(15000, transientSession.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, true));
        transientSession.onManualVideoRestoreFailed(false, null);
        assertTrue(transientSession.shouldObserveDirectUpgrade());
        assertEquals(1, transientSession.getRestoreAttempts());

        // Attempt 2
        assertEquals(DirectObservationAction.SCHEDULE_DEBOUNCE,
                transientSession.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));
        assertEquals(15000, transientSession.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, true));
        transientSession.onManualVideoRestoreFailed(false, null);
        assertEquals(TailscaleFastP2pHelper.MAX_AUTO_RESTORE_ATTEMPTS, transientSession.getRestoreAttempts());
        assertFalse(transientSession.isRelayBitrateCapped());
        assertFalse(transientSession.shouldObserveDirectUpgrade());
        assertEquals(DirectObservationAction.NONE,
                transientSession.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT));
    }

    @Test
    public void noOpManualVideoRequestDoesNotLeaveRestoreInFlightStuck() {
        RelayBitrateSession session = new RelayBitrateSession();
        session.evaluatePreLaunch(true, TailscaleState.MODE_RELAY, 15000);
        session.onPeerConnectionModeObserved(TailscaleState.MODE_DIRECT);
        assertEquals(15000, session.onDirectDebounceElapsed(TailscaleState.MODE_DIRECT, true));
        assertTrue(session.isRestoreInFlight());

        // Simulate ManualVideoController.requestSettings returning false because desired == base (READY)
        session.onManualVideoRestoreNotScheduled(true);
        assertFalse(session.isRestoreInFlight());
        assertFalse(session.isRelayBitrateCapped());
        assertEquals(15000, session.getActiveSessionBitrateKbps());

        // Verify ManualVideoController.requestSettings returns false on no-op and true on real change
        ManualVideoSettings current = new ManualVideoSettings(1920, 1080, 60, 4500);
        String readyXml = "<root version=\"1\" status_code=\"200\">"
                + "<session_id>7</session_id>"
                + "<width>1920</width><height>1080</height><fps>60</fps>"
                + "<bitrate_kbps>4500</bitrate_kbps><status>applied</status></root>";
        String pendingXml = "<root version=\"1\" status_code=\"202\">"
                + "<session_id>7</session_id>"
                + "<width>1920</width><height>1080</height><fps>60</fps>"
                + "<bitrate_kbps>12000</bitrate_kbps><status>pending</status></root>";
        ManualVideoSettings.Response readyResp = new ManualVideoSettings.Response(200, readyXml);
        ManualVideoSettings.Response pendingResp = new ManualVideoSettings.Response(202, pendingXml);
        ManualVideoController ctrl = new ManualVideoController(
                (sessionId, settings, cb) -> cb.onResponse(settings == null ? readyResp : pendingResp),
                (delayMs, op) -> {},
                () -> 1000L);
        ctrl.refresh();
        assertTrue(ctrl.isAvailable());
        assertFalse(ctrl.requestSettings(current, ManualVideoSettings.FIELD_BITRATE));
        assertTrue(ctrl.requestSettings(new ManualVideoSettings(1920, 1080, 60, 12000),
                ManualVideoSettings.FIELD_BITRATE));
    }

    @Test
    public void perPeerGraceDeadlinesRemainIsolatedAcrossPeers() {
        long expiredGlobalGrace = 8_000L;
        Map<String, Long> perPeer = new HashMap<>();

        // Warm only Peer A at t = 10_000 -> Peer A grace until 12_000; global stays 8_000
        TailscaleFastP2pHelper.recordPeerGraceDeadlines(
                perPeer, Collections.singletonList(" 100.64.0.2 "), 10_000L);

        long now = 11_000L;
        long peerADeadline = TailscaleFastP2pHelper.resolveEffectiveGraceDeadlineMs(
                expiredGlobalGrace, perPeer.get("100.64.0.2"));
        long peerBDeadline = TailscaleFastP2pHelper.resolveEffectiveGraceDeadlineMs(
                expiredGlobalGrace, perPeer.get("100.64.0.3"));

        assertTrue(TailscaleFastP2pHelper.isInDirectOptimizationGrace(peerADeadline, now));
        assertEquals(1_000L, TailscaleFastP2pHelper.remainingGraceMs(peerADeadline, now));

        // Unrelated Peer B must NOT be pushed back into "Optimizing direct link..."
        assertFalse(TailscaleFastP2pHelper.isInDirectOptimizationGrace(peerBDeadline, now));
        assertEquals(0L, TailscaleFastP2pHelper.remainingGraceMs(peerBDeadline, now));
    }
}
