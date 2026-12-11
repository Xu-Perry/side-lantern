package com.limelight.binding.input;

/**
 * Pure-Java gesture suppression and threshold rules protecting streaming multi-touch gestures
 * (pinch-zoom, 2-finger pan, 3-finger keyboard trigger) from virtual controller conflicts and
 * accidental micro-tremors.
 */
public final class StreamGestureGuard {
    public static final float MIN_PINCH_SCALE_DELTA = 0.03f;
    public static final float MIN_PINCH_TREMOR_PX = 4.0f;

    private StreamGestureGuard() {}

    /**
     * Suppresses 2-finger pinch-zoom/pan whenever the virtual controller owns an active touch
     * or any pointer in the current gesture started inside an OSC control/deadzone.
     */
    public static boolean shouldSuppressMultiTouchGestures(
            boolean oscHasActiveTouches,
            boolean hasSwallowedOscPointer) {
        return oscHasActiveTouches || hasSwallowedOscPointer;
    }

    /**
     * Protects the 3-finger keyboard trigger from firing while the virtual controller is active.
     */
    public static boolean shouldAllowThreeFingerKeyboardTrigger(
            boolean oscHasActiveTouches,
            boolean hasSwallowedOscPointer) {
        return !oscHasActiveTouches && !hasSwallowedOscPointer;
    }

    /**
     * Determines whether a pinch gesture has crossed a sensible minimum scale/span threshold
     * before committing zoom changes.
     *
     * Uses a light anti-tremor span floor so close-finger micro-jitter does not trigger false
     * zoom without double-stacking a second full touch slop on top of ScaleGestureDetector, and
     * commits once either |scaleFactor - 1f| >= 0.03f or spanDeltaPx >= touchSlopPx.
     */
    public static boolean shouldCommitPinch(float scaleFactor, float spanDeltaPx, float touchSlopPx) {
        if (Float.isNaN(scaleFactor) || Float.isInfinite(scaleFactor) || scaleFactor <= 0f) {
            return false;
        }
        if (Float.isNaN(spanDeltaPx) || Float.isInfinite(spanDeltaPx) || spanDeltaPx < 0f) {
            return false;
        }
        float effectiveSlop = touchSlopPx > 0f ? touchSlopPx : 16f;
        if (spanDeltaPx >= effectiveSlop) {
            return true;
        }
        float tremorFloor = Math.max(MIN_PINCH_TREMOR_PX, effectiveSlop * 0.25f);
        return spanDeltaPx >= tremorFloor
                && Math.abs(scaleFactor - 1.0f) >= MIN_PINCH_SCALE_DELTA;
    }

    /**
     * Determines whether a 2-finger pan while zoomed in should begin applying translation deltas.
     */
    public static boolean shouldCommitTwoFingerPan(
            boolean pinchCommitted,
            float focusDistancePx,
            float touchSlopPx) {
        if (pinchCommitted) {
            return true;
        }
        if (Float.isNaN(focusDistancePx) || Float.isInfinite(focusDistancePx) || focusDistancePx < 0f) {
            return false;
        }
        float effectiveSlop = touchSlopPx > 0f ? touchSlopPx : 16f;
        return focusDistancePx >= effectiveSlop;
    }
}
