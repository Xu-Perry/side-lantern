package com.limelight;

import android.view.MotionEvent;

import com.limelight.binding.input.StreamTouchGestureStateMachine;
import com.limelight.binding.input.StreamTouchGestureStateMachine.Route;
import com.limelight.binding.input.StreamTouchGestureStateMachine.ScaleStepResult;
import com.limelight.binding.input.StreamTouchGestureStateMachine.StepResult;

import org.junit.Test;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class StreamTouchGestureStateMachineTest {
    private static final long THREE_FINGER_THRESHOLD_MS = 300L;

    @Test
    public void actionCancelWithTwoPointersDoesNotRearmTwoFingerAndCancelsScaleDetector() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();

        // Enter 2-finger pinch in Touchscreen mode
        StepResult down2 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 2, 1, 100L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TWO_FINGER_GESTURE, down2.route);
        assertTrue(sm.isTwoFingerGestureActive());

        // ACTION_CANCEL arrives while pointerCount == 2
        StepResult cancel = sm.onFingerEvent(
                MotionEvent.ACTION_CANCEL, 2, 0, 120L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CANCEL_ALL, cancel.route);
        assertTrue(cancel.shouldCancelScaleDetector);
        assertTrue(cancel.shouldCancelTouches);
        assertFalse(sm.isTwoFingerGestureActive());
        assertFalse(sm.isPinchGestureCommitted());
        assertFalse(sm.isTwoFingerPanCommitted());

        // Next fresh single-finger touch works normally
        StepResult freshDown = sm.onFingerEvent(
                MotionEvent.ACTION_DOWN, 1, 5, 200L,
                false, false, false, true, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TOUCH_CONTEXT, freshDown.route);
        assertFalse(sm.isTwoFingerGestureActive());
    }

    @Test
    public void midGestureOscSuppressionCancelsScaleDetectorAndDoesNotRearmOnPointerUp() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();

        // Start 2-finger gesture in Touchscreen mode
        StepResult down2 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 2, 1, 100L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TWO_FINGER_GESTURE, down2.route);
        assertTrue(sm.isTwoFingerGestureActive());

        // OSC receives an active touch mid-gesture -> must cancel scale detector and disarm 2-finger
        StepResult suppressedMove = sm.onFingerEvent(
                MotionEvent.ACTION_MOVE, 2, 0, 110L,
                false, false, true, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertTrue(suppressedMove.shouldCancelScaleDetector);
        assertFalse(sm.isTwoFingerGestureActive());
        assertEquals(Route.TOUCH_CONTEXT, suppressedMove.route);

        // OSC releases right before 2nd finger lifts (ACTION_POINTER_UP with pointerCount==2)
        // Must NOT re-arm twoFingerGestureActive on a pointer-up!
        StepResult up2 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_UP, 2, 1, 130L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertFalse(sm.isTwoFingerGestureActive());
        assertEquals(Route.TOUCH_CONTEXT, up2.route);
    }

    @Test
    public void threeFingerQuickTapTriggersKeyboardInTouchscreenMode() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();

        // Finger 0 down -> TouchContext
        StepResult d0 = sm.onFingerEvent(
                MotionEvent.ACTION_DOWN, 1, 0, 100L,
                false, false, false, true, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TOUCH_CONTEXT, d0.route);

        // Finger 1 down -> enters 2-finger gesture
        StepResult d1 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 2, 1, 120L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TWO_FINGER_GESTURE, d1.route);
        assertTrue(d1.shouldCancelTouches);
        assertTrue(sm.isTwoFingerGestureActive());

        // Finger 2 down -> enters 3-finger sequence, cancels 2-finger & ScaleGestureDetector
        StepResult d2 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 3, 2, 140L,
                false, false, false, true, false, 3, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, d2.route);
        assertTrue(d2.shouldCancelScaleDetector);
        assertTrue(d2.shouldCancelTouches);
        assertTrue(sm.isThreeFingerGestureActive());
        assertFalse(sm.isTwoFingerGestureActive());

        // Finger 2 up (pointerCount == 3 -> 2): stays in 3-finger sequence, does NOT arm 2-finger
        StepResult u2 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_UP, 3, 2, 180L,
                false, false, false, true, false, 3, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, u2.route);
        assertTrue(sm.isThreeFingerGestureActive());
        assertFalse(sm.isTwoFingerGestureActive());

        // Finger 1 up (pointerCount == 2 -> 1): stays in 3-finger sequence, MUST NOT re-arm 2-finger!
        StepResult u1 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_UP, 2, 1, 200L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, u1.route);
        assertTrue(sm.isThreeFingerGestureActive());
        assertFalse(sm.isTwoFingerGestureActive());

        // Finger 0 up (pointerCount == 1, 220 - 140 = 80ms < 300ms): triggers keyboard!
        StepResult u0 = sm.onFingerEvent(
                MotionEvent.ACTION_UP, 1, 0, 220L,
                false, false, false, true, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TRIGGER_KEYBOARD, u0.route);
        assertFalse(sm.isThreeFingerGestureActive());
        assertFalse(sm.isTwoFingerGestureActive());
    }

    @Test
    public void threeFingerTapBlockedWhenSlowCanceledOrOscActive() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();

        // 1. Slow hold (>= 300ms) does not fire keyboard and clears cleanly
        sm.onFingerEvent(MotionEvent.ACTION_POINTER_DOWN, 3, 2, 100L,
                false, false, false, true, false, 3, THREE_FINGER_THRESHOLD_MS);
        assertTrue(sm.isThreeFingerGestureActive());
        StepResult slowUp = sm.onFingerEvent(MotionEvent.ACTION_UP, 1, 0, 500L,
                false, false, false, true, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, slowUp.route);
        assertFalse(sm.isThreeFingerGestureActive());

        // 2. Quick tap with FLAG_CANCELED on ACTION_UP does not fire keyboard
        sm.onFingerEvent(MotionEvent.ACTION_POINTER_DOWN, 3, 2, 600L,
                false, false, false, true, false, 3, THREE_FINGER_THRESHOLD_MS);
        StepResult canceledUp = sm.onFingerEvent(MotionEvent.ACTION_UP, 1, 0, 680L,
                true, false, false, true, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, canceledUp.route);
        assertFalse(sm.isThreeFingerGestureActive());

        // 3. Quick tap invalidated if OSC becomes active mid-sequence
        sm.onFingerEvent(MotionEvent.ACTION_POINTER_DOWN, 3, 2, 800L,
                false, false, false, true, false, 3, THREE_FINGER_THRESHOLD_MS);
        sm.onFingerEvent(MotionEvent.ACTION_POINTER_UP, 3, 2, 830L,
                false, false, true, true, false, 3, THREE_FINGER_THRESHOLD_MS);
        StepResult oscInvalidatedUp = sm.onFingerEvent(MotionEvent.ACTION_UP, 1, 0, 860L,
                false, false, false, true, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, oscInvalidatedUp.route);
        assertFalse(sm.isThreeFingerGestureActive());

        // 4. Starting 3-finger while OSC already has active touches never arms 3-finger sequence
        sm.onFingerEvent(MotionEvent.ACTION_POINTER_DOWN, 3, 2, 1000L,
                false, false, true, false, false, 3, THREE_FINGER_THRESHOLD_MS);
        assertFalse(sm.isThreeFingerGestureActive());
    }

    @Test
    public void swallowedOscPrimaryPointerDoesNotPoisonOpenScreenSecondFinger() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();

        // Finger 0 lands inside OSC deadzone -> swallowed per pointer
        StepResult d0 = sm.onFingerEvent(
                MotionEvent.ACTION_DOWN, 1, 0, 100L,
                false, true, false, false, false, 0, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, d0.route);
        assertTrue(sm.isPointerSwallowed(0));
        assertEquals(0, sm.getActiveSlotCount());

        // Finger 1 lands on open screen while Finger 0 is still down -> MUST NOT be swallowed!
        StepResult d1 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 2, 1, 120L,
                false, false, false, false, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TOUCH_CONTEXT, d1.route);
        assertFalse(sm.isPointerSwallowed(1));
        assertEquals(0, sm.allocateSlotForPointer(1));
        assertEquals(1, sm.getActiveSlotCount());

        // Finger 0 (swallowed) lifts -> Finger 1 remains stably bound to slot 0
        StepResult u0 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_UP, 2, 0, 150L,
                false, false, false, false, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, u0.route);
        assertFalse(sm.isPointerSwallowed(0));
        assertFalse(sm.hasSwallowedPointers());
        assertEquals(0, sm.getSlotForPointer(1));
        assertEquals(1, sm.getPointerIdForSlot(0));

        // Finger 1 moves and lifts cleanly
        StepResult m1 = sm.onFingerEvent(
                MotionEvent.ACTION_MOVE, 1, 1, 170L,
                false, false, false, false, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TOUCH_CONTEXT, m1.route);
        assertEquals(0, sm.releaseSlotForPointer(1));
        assertEquals(0, sm.getActiveSlotCount());
    }

    @Test
    public void swallowedMiddlePointerNeverShiftsUnboundThirdFingerIntoSlotOne() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();

        // Finger 0 (pid 10) open screen -> slot 0
        StepResult d0 = sm.onFingerEvent(
                MotionEvent.ACTION_DOWN, 1, 10, 100L,
                false, false, false, false, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TOUCH_CONTEXT, d0.route);
        assertEquals(0, sm.allocateSlotForPointer(10));

        // Finger 1 (pid 11) inside OSC deadzone -> swallowed
        StepResult d1 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 2, 11, 110L,
                false, true, false, false, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, d1.route);
        assertTrue(sm.isPointerSwallowed(11));

        // Finger 2 (pid 12) open screen (pointerCount=3, unswallowed=2) -> slot 1, NOT 3-finger
        StepResult d2 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 3, 12, 120L,
                false, false, false, false, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TOUCH_CONTEXT, d2.route);
        assertFalse(sm.isThreeFingerGestureActive());
        assertEquals(1, sm.allocateSlotForPointer(12));

        // Finger 3 (pid 13) open screen while both slots are full -> unbound (-1)
        assertEquals(-1, sm.allocateSlotForPointer(13));

        // Swallowed middle pointer (pid 11) lifts -> slots 0 and 1 stay bound to pids 10 and 12
        StepResult u1 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_UP, 4, 11, 140L,
                false, false, false, false, false, 3, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, u1.route);
        assertEquals(10, sm.getPointerIdForSlot(0));
        assertEquals(12, sm.getPointerIdForSlot(1));
        assertEquals(-1, sm.getSlotForPointer(13));

        // Slot 1 pointer (pid 12) lifts -> slot 1 becomes INVALID, unbound pid 13 never leaks into it
        assertEquals(1, sm.releaseSlotForPointer(12));
        assertEquals(StreamTouchGestureStateMachine.INVALID_POINTER_ID, sm.getPointerIdForSlot(1));
        assertEquals(-1, sm.getSlotForPointer(13));
    }

    @Test
    public void primarySlotLiftPromotesSecondarySlotCleanly() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();
        assertEquals(0, sm.allocateSlotForPointer(10));
        assertEquals(1, sm.allocateSlotForPointer(20));

        assertEquals(0, sm.releaseSlotForPointer(10));
        assertEquals(20, sm.promoteSecondarySlotToPrimary());
        assertEquals(20, sm.getPointerIdForSlot(0));
        assertEquals(StreamTouchGestureStateMachine.INVALID_POINTER_ID, sm.getPointerIdForSlot(1));
        assertEquals(1, sm.getActiveSlotCount());
    }

    @Test
    public void replacingSecondFingerWhileZoomedReanchorsFocusWithZeroPanTeleport() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();
        float[] delta = new float[2];
        float slop = 24f;

        // Initial 2-finger gesture at midpoint (500, 500) while zoomed at 2.0x
        StepResult enter = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 2, 1, 100L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TWO_FINGER_GESTURE, enter.route);
        assertTrue(enter.shouldReanchorTwoFingerFocus);
        sm.anchorTwoFingerFocus(500f, 500f);

        // Move past slop -> commits pan and anchors at (530, 500) without jump
        assertFalse(sm.computeTwoFingerPanDelta(530f, 500f, 2.0f, slop, delta));
        assertTrue(sm.isTwoFingerPanCommitted());

        // Subsequent move pans smoothly by (+10, +15)
        assertTrue(sm.computeTwoFingerPanDelta(540f, 515f, 2.0f, slop, delta));
        assertEquals(10f, delta[0], 0.001f);
        assertEquals(15f, delta[1], 0.001f);

        // Lift 2nd finger (ACTION_POINTER_UP, pointerCount==2) -> clears pan/pinch commit
        StepResult lift2 = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_UP, 2, 1, 150L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TWO_FINGER_GESTURE, lift2.route);
        assertFalse(sm.isTwoFingerPanCommitted());
        assertFalse(sm.isPinchGestureCommitted());

        // Move remaining 1st finger -> consumed
        StepResult move1 = sm.onFingerEvent(
                MotionEvent.ACTION_MOVE, 1, 0, 170L,
                false, false, false, true, false, 1, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.CONSUMED, move1.route);

        // Re-place 2nd finger far away so new focus is (900, 700) -> MUST re-anchor!
        StepResult reenter = sm.onFingerEvent(
                MotionEvent.ACTION_POINTER_DOWN, 2, 2, 200L,
                false, false, false, true, false, 2, THREE_FINGER_THRESHOLD_MS);
        assertEquals(Route.TWO_FINGER_GESTURE, reenter.route);
        assertTrue(reenter.shouldReanchorTwoFingerFocus);
        sm.anchorTwoFingerFocus(900f, 700f);

        // Small move from new anchor -> ZERO pan teleport (not +360px!)
        assertFalse(sm.computeTwoFingerPanDelta(902f, 700f, 2.0f, slop, delta));
        assertEquals(0f, delta[0], 0.001f);
        assertEquals(0f, delta[1], 0.001f);

        // Move past slop from new anchor -> commits without jump, then pans incrementally
        assertFalse(sm.computeTwoFingerPanDelta(930f, 700f, 2.0f, slop, delta));
        assertTrue(sm.computeTwoFingerPanDelta(935f, 708f, 2.0f, slop, delta));
        assertEquals(5f, delta[0], 0.001f);
        assertEquals(8f, delta[1], 0.001f);
    }

    @Test
    public void pinchCommitAnchorsBaselineWithoutFirstFrameJump() {
        StreamTouchGestureStateMachine sm = new StreamTouchGestureStateMachine();
        float slop = 24f;

        sm.onScaleBegin(300f);

        // Below threshold -> rejected, ScaleGestureDetector keeps baseline
        ScaleStepResult r1 = sm.onScaleStep(1.01f, 303f, 300f, slop);
        assertFalse(r1.handled);
        assertEquals(1.0f, r1.appliedScaleFactor, 0.0001f);
        assertFalse(sm.isPinchGestureCommitted());

        // Crosses threshold (4% scale, 12px span) -> commits and anchors baseline at 1.0f (no pop!)
        ScaleStepResult r2 = sm.onScaleStep(1.04f, 312f, 300f, slop);
        assertTrue(r2.handled);
        assertEquals(1.0f, r2.appliedScaleFactor, 0.0001f);
        assertTrue(sm.isPinchGestureCommitted());

        // Subsequent frame applies smooth incremental scale factor
        ScaleStepResult r3 = sm.onScaleStep(1.015f, 316.68f, 312f, slop);
        assertTrue(r3.handled);
        assertEquals(1.015f, r3.appliedScaleFactor, 0.0001f);

        sm.onScaleEnd();
        assertFalse(sm.isPinchGestureCommitted());
    }
}
