package com.limelight;

import com.limelight.binding.input.StreamGestureGuard;
import com.limelight.binding.input.virtual_controller.VirtualControllerElement;
import com.limelight.binding.input.virtual_controller.VirtualControllerTouchTracker;
import com.limelight.binding.input.virtual_controller.VirtualControllerZoneHelper;
import com.limelight.binding.input.virtual_controller.VirtualControllerZoneHelper.ElementBounds;

import org.junit.Test;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class VirtualControllerTouchGuardTest {

    // ---- Active touch tracking ----

    @Test
    public void touchTrackerHandlesMultiElementAndMultiPointerLifecycle() {
        VirtualControllerTouchTracker tracker = new VirtualControllerTouchTracker();
        Object leftStick = new Object();
        Object buttonA = new Object();

        assertFalse(tracker.hasActiveTouches());
        assertEquals(0, tracker.getActiveTouchCount());

        // Left thumb down on analog stick
        tracker.onPointerDown(leftStick, 10);
        assertTrue(tracker.hasActiveTouches());
        assertEquals(1, tracker.getActiveTouchCount());
        assertTrue(tracker.isPointerActive(10));

        // Duplicate down for same pointer is idempotent
        tracker.onPointerDown(leftStick, 10);
        assertEquals(1, tracker.getActiveTouchCount());

        // Right thumb down on button A
        tracker.onPointerDown(buttonA, 11);
        assertEquals(2, tracker.getActiveTouchCount());

        // Secondary pointer down on button A
        tracker.onPointerDown(buttonA, 12);
        assertEquals(3, tracker.getActiveTouchCount());

        // Secondary pointer lifts (ACTION_POINTER_UP)
        tracker.onPointerUp(buttonA, 12);
        assertEquals(2, tracker.getActiveTouchCount());
        assertFalse(tracker.isPointerActive(12));

        // Button A cancelled (ACTION_CANCEL) -> only button A's remaining pointer cleared
        tracker.onOwnerTouchEnded(buttonA);
        assertEquals(1, tracker.getActiveTouchCount());
        assertTrue(tracker.isPointerActive(10));
        assertFalse(tracker.isPointerActive(11));

        // Unknown pointer up never underflows
        tracker.onPointerUp(buttonA, 999);
        assertEquals(1, tracker.getActiveTouchCount());

        // Left thumb lifts (ACTION_UP)
        tracker.onPointerUp(leftStick, 10);
        tracker.onOwnerTouchEnded(leftStick);
        assertFalse(tracker.hasActiveTouches());
        assertEquals(0, tracker.getActiveTouchCount());
    }

    @Test
    public void touchTrackerResetClearsAllTouchesOnHideOrRefresh() {
        VirtualControllerTouchTracker tracker = new VirtualControllerTouchTracker();
        Object stick = new Object();
        Object dpad = new Object();

        tracker.onPointerDown(stick, 1);
        tracker.onPointerDown(dpad, 2);
        assertEquals(2, tracker.getActiveTouchCount());

        // Simulates hide() / removeElements() / refreshLayout()
        tracker.reset();
        assertFalse(tracker.hasActiveTouches());
        assertEquals(0, tracker.getActiveTouchCount());
        assertFalse(tracker.isPointerActive(1));
        assertFalse(tracker.isPointerActive(2));
    }

    @Test
    public void touchTrackerNullOwnerFallbackStillCleansUpPointer() {
        VirtualControllerTouchTracker tracker = new VirtualControllerTouchTracker();
        Object stick = new Object();

        tracker.onPointerDown(stick, 7);
        assertEquals(1, tracker.getActiveTouchCount());

        tracker.onPointerUp(null, 7);
        assertFalse(tracker.hasActiveTouches());
        assertEquals(0, tracker.getActiveTouchCount());
    }

    // ---- Deadzone & cluster hull hit-testing ----

    private List<ElementBounds> createSampleDefaultLayout() {
        // Mirrors VirtualControllerConfigurationLoader proportions on a 1920x1080 display
        // (1 unit = 15px: 128*15 = 1920, 72*15 = 1080)
        return Arrays.asList(
                // D-Pad: x=4..34, y=41..71 -> [60, 615, 510, 1065]
                new ElementBounds(VirtualControllerElement.EID_DPAD, 60, 615, 510, 1065),
                // Left stick: x=6..32, y=4..30 -> [90, 60, 480, 450]
                new ElementBounds(VirtualControllerElement.EID_LS, 90, 60, 480, 450),
                // Right stick: x=98..124, y=42..68 -> [1470, 630, 1860, 1020]
                new ElementBounds(VirtualControllerElement.EID_RS, 1470, 630, 1860, 1020),
                // LT & LB: x=1..13 & x=24..36, y=31..40 -> [15, 465, 195, 600] & [360, 465, 540, 600]
                new ElementBounds(VirtualControllerElement.EID_LT, 15, 465, 195, 600),
                new ElementBounds(VirtualControllerElement.EID_LB, 360, 465, 540, 600),
                // RB & RT: x=92..104 & x=115..127, y=31..40 -> [1380, 465, 1560, 600] & [1725, 465, 1905, 600]
                new ElementBounds(VirtualControllerElement.EID_RB, 1380, 465, 1560, 600),
                new ElementBounds(VirtualControllerElement.EID_RT, 1725, 465, 1905, 600),
                // ABXY diamond: each 150x150
                // Y: [1590, 15, 1740, 165]
                // X: [1440, 165, 1590, 315]
                // B: [1740, 165, 1890, 315]
                // A: [1590, 315, 1740, 465]
                new ElementBounds(VirtualControllerElement.EID_Y, 1590, 15, 1740, 165),
                new ElementBounds(VirtualControllerElement.EID_X, 1440, 165, 1590, 315),
                new ElementBounds(VirtualControllerElement.EID_B, 1740, 165, 1890, 315),
                new ElementBounds(VirtualControllerElement.EID_A, 1590, 315, 1740, 465)
        );
    }

    @Test
    public void deadzoneCoversExpandedElementBoundsAndClusterHulls() {
        List<ElementBounds> layout = createSampleDefaultLayout();
        float pad = 32f;

        // Direct hit inside analog stick and its outer square corner
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(285, 255, pad, layout));
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(95, 65, pad, layout));

        // Padding margin just outside D-Pad right edge (510 + 20 = 530 <= 542)
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(530, 800, pad, layout));
        // Beyond padding margin of D-Pad (510 + 50 = 560 > 542)
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(560, 800, pad, layout));

        // ABXY diamond center hole (1665, 240) is NOT inside any individual button,
        // but MUST be covered by the ABXY cluster deadzone hull!
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(1665, 240, pad, layout));
        // Diagonal notch between X and Y (1490, 90) also covered by ABXY cluster hull
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(1490, 90, pad, layout));

        // Gap between LT and LB (x=275, y=530) covered by left trigger cluster hull
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(275, 530, pad, layout));

        // Gap between RB and RT (x=1640, y=530) covered by right trigger cluster hull
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(1640, 530, pad, layout));

        // Open center screen remains completely free for stream gestures
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(960, 540, pad, layout));
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(800, 300, pad, layout));
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(1100, 700, pad, layout));
    }

    @Test
    public void separatedCustomButtonsDoNotBlockOpenCenterScreen() {
        // User dragged button A all the way to the far-left edge while X/Y/B remain on the right
        List<ElementBounds> customLayout = Arrays.asList(
                new ElementBounds(VirtualControllerElement.EID_A, 50, 300, 150, 400),
                new ElementBounds(VirtualControllerElement.EID_Y, 1600, 50, 1700, 150),
                new ElementBounds(VirtualControllerElement.EID_X, 1500, 150, 1600, 250),
                new ElementBounds(VirtualControllerElement.EID_B, 1700, 150, 1800, 250)
        );

        // Open center between A (x=150) and X (x=1500) must NOT be swallowed
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(900, 250, 24f, customLayout));
        // Isolated A and the remaining X/Y/B cluster still protect their own zones
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(100, 350, 24f, customLayout));
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(1650, 200, 24f, customLayout));
    }

    @Test
    public void deadzoneHandlesEmptyNullAndNegativePadding() {
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(100, 100, 16f, null));
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(100, 100, 16f, Collections.emptyList()));

        List<ElementBounds> single = Collections.singletonList(
                new ElementBounds(VirtualControllerElement.EID_DPAD, 100, 100, 200, 200));
        // Negative padding clamped to 0 (inside still true, outside false)
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(150, 150, -20f, single));
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(205, 150, -20f, single));
    }

    // ---- Pinch & multi-touch gesture guards ----

    @Test
    public void multiTouchAndThreeFingerGesturesSuppressedWhenOscActiveOrSwallowed() {
        assertFalse(StreamGestureGuard.shouldSuppressMultiTouchGestures(false, false));
        assertTrue(StreamGestureGuard.shouldSuppressMultiTouchGestures(true, false));
        assertTrue(StreamGestureGuard.shouldSuppressMultiTouchGestures(false, true));
        assertTrue(StreamGestureGuard.shouldSuppressMultiTouchGestures(true, true));

        assertTrue(StreamGestureGuard.shouldAllowThreeFingerKeyboardTrigger(false, false));
        assertFalse(StreamGestureGuard.shouldAllowThreeFingerKeyboardTrigger(true, false));
        assertFalse(StreamGestureGuard.shouldAllowThreeFingerKeyboardTrigger(false, true));
        assertFalse(StreamGestureGuard.shouldAllowThreeFingerKeyboardTrigger(true, true));
    }

    @Test
    public void pinchThresholdRejectsJitterAndCommitsDeliberatePinch() {
        float slop = 24f;

        // Micro-jitter below both thresholds -> rejected
        assertFalse(StreamGestureGuard.shouldCommitPinch(1.01f, 4f, slop));
        assertFalse(StreamGestureGuard.shouldCommitPinch(0.985f, 8f, slop));

        // Close-finger tiny 2px tremor producing > 3% ratio -> still rejected
        assertFalse(StreamGestureGuard.shouldCommitPinch(1.05f, 2f, slop));

        // Deliberate >= 3% zoom-in / zoom-out with real travel (>= slop/2) -> committed
        assertTrue(StreamGestureGuard.shouldCommitPinch(1.035f, 14f, slop));
        assertTrue(StreamGestureGuard.shouldCommitPinch(0.965f, 14f, slop));

        // Wide-finger deliberate span change >= touch slop even with small ratio -> committed
        assertTrue(StreamGestureGuard.shouldCommitPinch(1.02f, 25f, slop));

        // Invalid values rejected
        assertFalse(StreamGestureGuard.shouldCommitPinch(Float.NaN, 30f, slop));
        assertFalse(StreamGestureGuard.shouldCommitPinch(Float.POSITIVE_INFINITY, 30f, slop));
        assertFalse(StreamGestureGuard.shouldCommitPinch(0f, 30f, slop));
        assertFalse(StreamGestureGuard.shouldCommitPinch(-1.1f, 30f, slop));
        assertFalse(StreamGestureGuard.shouldCommitPinch(1.1f, -5f, slop));
    }

    @Test
    public void twoFingerPanThresholdCommitsAfterSlopOrPinch() {
        float slop = 24f;

        assertFalse(StreamGestureGuard.shouldCommitTwoFingerPan(false, 10f, slop));
        assertTrue(StreamGestureGuard.shouldCommitTwoFingerPan(false, 24f, slop));
        assertTrue(StreamGestureGuard.shouldCommitTwoFingerPan(true, 0f, slop));
        assertFalse(StreamGestureGuard.shouldCommitTwoFingerPan(false, Float.NaN, slop));
        assertFalse(StreamGestureGuard.shouldCommitTwoFingerPan(false, -1f, slop));
    }
}
