package com.limelight.binding.input;

import android.view.MotionEvent;

import java.util.HashSet;
import java.util.Set;

/**
 * Pure-Java state machine coordinating virtual-controller deadzone pointer swallowing,
 * stable TouchContext slot binding, 3-finger keyboard tap detection, and 2-finger
 * pinch-zoom / pan lifecycle (including clean ACTION_CANCEL and mid-gesture suppression).
 */
public final class StreamTouchGestureStateMachine {
    public static final int INVALID_POINTER_ID = -1;
    public static final int MAX_TOUCH_SLOTS = 2;

    public enum Route {
        CONSUMED,
        CANCEL_ALL,
        TRIGGER_KEYBOARD,
        TWO_FINGER_GESTURE,
        NATIVE_TOUCH,
        TOUCH_CONTEXT
    }

    public static final class StepResult {
        public Route route = Route.CONSUMED;
        public boolean shouldCancelScaleDetector = false;
        public boolean shouldCancelTouches = false;
        public boolean shouldReanchorTwoFingerFocus = false;

        void set(Route route, boolean cancelScale, boolean cancelTouches, boolean reanchorFocus) {
            this.route = route;
            this.shouldCancelScaleDetector = cancelScale;
            this.shouldCancelTouches = cancelTouches;
            this.shouldReanchorTwoFingerFocus = reanchorFocus;
        }
    }

    public static final class ScaleStepResult {
        public boolean handled = false;
        public float appliedScaleFactor = 1.0f;

        void set(boolean handled, float appliedScaleFactor) {
            this.handled = handled;
            this.appliedScaleFactor = appliedScaleFactor;
        }
    }

    private final Set<Integer> swallowedOscPointerIds = new HashSet<>();
    private final int[] slotPointerIds = new int[]{ INVALID_POINTER_ID, INVALID_POINTER_ID };
    private final StepResult reusableStepResult = new StepResult();
    private final ScaleStepResult reusableScaleResult = new ScaleStepResult();

    private boolean threeFingerGestureActive = false;
    private long threeFingerDownTime = 0L;

    private boolean twoFingerGestureActive = false;
    private boolean twoFingerHasTwoPointers = false;
    private boolean pinchGestureCommitted = false;
    private boolean twoFingerPanCommitted = false;
    private float pinchInitialSpan = 0f;
    private float twoFingerStartFocusX = 0f;
    private float twoFingerStartFocusY = 0f;
    private float lastTwoFingerFocusX = 0f;
    private float lastTwoFingerFocusY = 0f;

    /**
     * Routes a finger MotionEvent through cancel, OSC deadzone swallowing, suppression,
     * native touch, 3-finger tap, 2-finger pinch/pan, and standard TouchContext states.
     */
    public StepResult onFingerEvent(
            int actionMasked,
            int pointerCount,
            int actionPointerId,
            long eventTime,
            boolean isCanceledFlag,
            boolean isActionPointerInOscZone,
            boolean oscHasActiveTouches,
            boolean touchscreenMode,
            boolean nativeTouchMode,
            int unswallowedPointerCount,
            long threeFingerTapThresholdMs) {
        // 1. ACTION_CANCEL: reset all state, cancel ScaleGestureDetector, never re-arm 2-finger.
        if (actionMasked == MotionEvent.ACTION_CANCEL) {
            resetAll();
            reusableStepResult.set(Route.CANCEL_ALL, true, true, false);
            return reusableStepResult;
        }

        // 2. Per-pointer OSC deadzone swallowing on DOWN / POINTER_DOWN.
        if (actionMasked == MotionEvent.ACTION_DOWN || actionMasked == MotionEvent.ACTION_POINTER_DOWN) {
            if (isActionPointerInOscZone) {
                swallowedOscPointerIds.add(actionPointerId);
                boolean cancelScale = resetTwoFingerState();
                threeFingerDownTime = 0L;
                reusableStepResult.set(Route.CONSUMED, cancelScale, false, false);
                return reusableStepResult;
            }
        } else if (actionMasked == MotionEvent.ACTION_UP || actionMasked == MotionEvent.ACTION_POINTER_UP) {
            boolean wasSwallowed = swallowedOscPointerIds.remove(actionPointerId);
            if (actionMasked == MotionEvent.ACTION_UP) {
                swallowedOscPointerIds.clear();
            }
            if (wasSwallowed) {
                boolean cancelScale = false;
                if (actionMasked == MotionEvent.ACTION_UP) {
                    cancelScale = resetTwoFingerState();
                    threeFingerGestureActive = false;
                    threeFingerDownTime = 0L;
                    clearTouchSlots();
                }
                reusableStepResult.set(Route.CONSUMED, cancelScale, false, false);
                return reusableStepResult;
            }
        } else if (actionMasked == MotionEvent.ACTION_MOVE && !swallowedOscPointerIds.isEmpty()) {
            if (unswallowedPointerCount <= 0) {
                reusableStepResult.set(Route.CONSUMED, false, false, false);
                return reusableStepResult;
            }
        }

        boolean hasSwallowed = !swallowedOscPointerIds.isEmpty();
        boolean suppressMultiTouch = StreamGestureGuard.shouldSuppressMultiTouchGestures(
                oscHasActiveTouches, hasSwallowed);
        boolean cancelScale = false;
        if (suppressMultiTouch) {
            cancelScale = resetTwoFingerState();
            threeFingerDownTime = 0L;
        }

        // 3. Native Multi-Touch mode (caller may call continueAfterNativeTouchFallback if unsupported)
        if (nativeTouchMode) {
            reusableStepResult.set(Route.NATIVE_TOUCH, cancelScale, false, false);
            return reusableStepResult;
        }

        return continueAfterNativeTouchFallback(
                actionMasked,
                pointerCount,
                eventTime,
                isCanceledFlag,
                oscHasActiveTouches,
                touchscreenMode,
                unswallowedPointerCount,
                threeFingerTapThresholdMs,
                cancelScale);
    }

    /**
     * Completes routing after native multi-touch either is disabled or fell back to absolute touch.
     */
    public StepResult continueAfterNativeTouchFallback(
            int actionMasked,
            int pointerCount,
            long eventTime,
            boolean isCanceledFlag,
            boolean oscHasActiveTouches,
            boolean touchscreenMode,
            int unswallowedPointerCount,
            long threeFingerTapThresholdMs,
            boolean priorCancelScale) {
        boolean hasSwallowed = !swallowedOscPointerIds.isEmpty();
        boolean suppressMultiTouch = StreamGestureGuard.shouldSuppressMultiTouchGestures(
                oscHasActiveTouches, hasSwallowed);
        boolean cancelScale = priorCancelScale;

        // 4. Ongoing 3-finger gesture sequence: must take precedence over 2-finger pinch so
        //    lifting fingers (3 -> 2 -> 1) never re-arms twoFingerGestureActive in Touchscreen mode.
        if (threeFingerGestureActive) {
            if (actionMasked == MotionEvent.ACTION_POINTER_DOWN || suppressMultiTouch) {
                threeFingerDownTime = 0L;
            }
            if (actionMasked == MotionEvent.ACTION_UP && pointerCount == 1) {
                boolean triggerKeyboard = threeFingerDownTime > 0L
                        && !isCanceledFlag
                        && !suppressMultiTouch
                        && (eventTime - threeFingerDownTime) < threeFingerTapThresholdMs;
                threeFingerGestureActive = false;
                threeFingerDownTime = 0L;
                clearTouchSlots();
                reusableStepResult.set(
                        triggerKeyboard ? Route.TRIGGER_KEYBOARD : Route.CONSUMED,
                        cancelScale,
                        false,
                        false);
                return reusableStepResult;
            }
            reusableStepResult.set(Route.CONSUMED, cancelScale, false, false);
            return reusableStepResult;
        }

        // 5. Starting a 3-finger gesture (requires 3 non-swallowed pointers).
        if (actionMasked == MotionEvent.ACTION_POINTER_DOWN && unswallowedPointerCount == 3) {
            if (StreamGestureGuard.shouldAllowThreeFingerKeyboardTrigger(oscHasActiveTouches, hasSwallowed)) {
                threeFingerGestureActive = true;
                threeFingerDownTime = eventTime;
                cancelScale |= resetTwoFingerState();
                clearTouchSlots();
                reusableStepResult.set(Route.CONSUMED, cancelScale, true, false);
            } else {
                threeFingerDownTime = 0L;
                reusableStepResult.set(Route.CONSUMED, cancelScale, false, false);
            }
            return reusableStepResult;
        }

        // 6. Touchscreen mode: local 2-finger pinch-zoom and pan on StreamView.
        if (touchscreenMode) {
            if (pointerCount == 2 && !suppressMultiTouch
                    && (twoFingerGestureActive || actionMasked != MotionEvent.ACTION_POINTER_UP)) {
                boolean entering = !twoFingerGestureActive;
                boolean reenteringTwoPointers = !twoFingerHasTwoPointers
                        || actionMasked == MotionEvent.ACTION_POINTER_DOWN;
                if (entering) {
                    twoFingerGestureActive = true;
                    clearTouchSlots();
                }
                if (entering || reenteringTwoPointers) {
                    twoFingerHasTwoPointers = true;
                    pinchGestureCommitted = false;
                    twoFingerPanCommitted = false;
                    pinchInitialSpan = 0f;
                }
                if (actionMasked == MotionEvent.ACTION_POINTER_UP) {
                    // Dropping 2 -> 1 pointer: let ScaleGestureDetector finish onScaleEnd,
                    // and mark twoFingerHasTwoPointers false so re-placing a 2nd finger re-anchors.
                    twoFingerHasTwoPointers = false;
                    pinchGestureCommitted = false;
                    twoFingerPanCommitted = false;
                    pinchInitialSpan = 0f;
                }
                reusableStepResult.set(
                        Route.TWO_FINGER_GESTURE,
                        cancelScale,
                        entering,
                        entering || reenteringTwoPointers);
                return reusableStepResult;
            } else if (twoFingerGestureActive) {
                if (actionMasked == MotionEvent.ACTION_UP && pointerCount == 1) {
                    cancelScale |= resetTwoFingerState();
                } else {
                    twoFingerHasTwoPointers = false;
                }
                reusableStepResult.set(Route.CONSUMED, cancelScale, false, false);
                return reusableStepResult;
            }
        }

        // 7. Standard TouchContext routing with stable pointer-to-slot mapping.
        reusableStepResult.set(Route.TOUCH_CONTEXT, cancelScale, false, false);
        return reusableStepResult;
    }

    // ---- 2-finger focus anchoring, pinch threshold & pan helpers ----

    public void anchorTwoFingerFocus(float focusX, float focusY) {
        twoFingerStartFocusX = focusX;
        twoFingerStartFocusY = focusY;
        lastTwoFingerFocusX = focusX;
        lastTwoFingerFocusY = focusY;
    }

    public void onScaleBegin(float currentSpan) {
        pinchGestureCommitted = false;
        pinchInitialSpan = currentSpan;
    }

    /**
     * Evaluates a ScaleGestureDetector.onScale step.
     * On the commit frame, returns handled=true with appliedScaleFactor=1.0f so
     * ScaleGestureDetector anchors mPrevSpan at the commit point without a visible zoom jump/pop.
     */
    public ScaleStepResult onScaleStep(
            float scaleFactor,
            float currentSpan,
            float previousSpan,
            float touchSlopPx) {
        if (Float.isNaN(scaleFactor) || Float.isInfinite(scaleFactor) || scaleFactor <= 0f) {
            reusableScaleResult.set(false, 1.0f);
            return reusableScaleResult;
        }
        if (!pinchGestureCommitted) {
            float baselineSpan = pinchInitialSpan > 0f ? pinchInitialSpan : previousSpan;
            float spanDelta = Math.abs(currentSpan - baselineSpan);
            if (!StreamGestureGuard.shouldCommitPinch(scaleFactor, spanDelta, touchSlopPx)) {
                reusableScaleResult.set(false, 1.0f);
                return reusableScaleResult;
            }
            pinchGestureCommitted = true;
            // Anchor baseline at the commit frame to avoid jumping by the pre-commit delta.
            reusableScaleResult.set(true, 1.0f);
            return reusableScaleResult;
        }
        reusableScaleResult.set(true, scaleFactor);
        return reusableScaleResult;
    }

    public void onScaleEnd() {
        pinchGestureCommitted = false;
        pinchInitialSpan = 0f;
    }

    /**
     * Computes incremental 2-finger pan deltas when zoomed in, requiring touch slop or committed
     * pinch before moving and anchoring on the commit frame to prevent any jump/teleport.
     */
    public boolean computeTwoFingerPanDelta(
            float focusX,
            float focusY,
            float currentZoomScale,
            float touchSlopPx,
            float[] outDeltaXY) {
        outDeltaXY[0] = 0f;
        outDeltaXY[1] = 0f;
        if (currentZoomScale > 1.0f) {
            if (!twoFingerPanCommitted) {
                float focusDist = (float) Math.hypot(
                        focusX - twoFingerStartFocusX,
                        focusY - twoFingerStartFocusY);
                if (StreamGestureGuard.shouldCommitTwoFingerPan(
                        pinchGestureCommitted, focusDist, touchSlopPx)) {
                    twoFingerPanCommitted = true;
                    lastTwoFingerFocusX = focusX;
                    lastTwoFingerFocusY = focusY;
                }
                return false;
            }
            float dx = focusX - lastTwoFingerFocusX;
            float dy = focusY - lastTwoFingerFocusY;
            lastTwoFingerFocusX = focusX;
            lastTwoFingerFocusY = focusY;
            outDeltaXY[0] = dx;
            outDeltaXY[1] = dy;
            return dx != 0f || dy != 0f;
        }
        lastTwoFingerFocusX = focusX;
        lastTwoFingerFocusY = focusY;
        return false;
    }

    // ---- Stable pointer-ID to TouchContext slot mapping ----

    public int allocateSlotForPointer(int pointerId) {
        int existing = getSlotForPointer(pointerId);
        if (existing != -1) {
            return existing;
        }
        for (int s = 0; s < MAX_TOUCH_SLOTS; s++) {
            if (slotPointerIds[s] == INVALID_POINTER_ID) {
                slotPointerIds[s] = pointerId;
                return s;
            }
        }
        return -1;
    }

    public int getSlotForPointer(int pointerId) {
        for (int s = 0; s < MAX_TOUCH_SLOTS; s++) {
            if (slotPointerIds[s] == pointerId) {
                return s;
            }
        }
        return -1;
    }

    public int getPointerIdForSlot(int slot) {
        if (slot < 0 || slot >= MAX_TOUCH_SLOTS) {
            return INVALID_POINTER_ID;
        }
        return slotPointerIds[slot];
    }

    public int releaseSlotForPointer(int pointerId) {
        for (int s = 0; s < MAX_TOUCH_SLOTS; s++) {
            if (slotPointerIds[s] == pointerId) {
                slotPointerIds[s] = INVALID_POINTER_ID;
                return s;
            }
        }
        return -1;
    }

    /**
     * Promotes the secondary slot's pointer into the primary slot when primary lifts.
     * Returns the promoted pointer ID, or INVALID_POINTER_ID if no promotion applies.
     */
    public int promoteSecondarySlotToPrimary() {
        if (slotPointerIds[0] == INVALID_POINTER_ID && slotPointerIds[1] != INVALID_POINTER_ID) {
            int promoted = slotPointerIds[1];
            slotPointerIds[0] = promoted;
            slotPointerIds[1] = INVALID_POINTER_ID;
            return promoted;
        }
        return INVALID_POINTER_ID;
    }

    public int getActiveSlotCount() {
        int count = 0;
        for (int s = 0; s < MAX_TOUCH_SLOTS; s++) {
            if (slotPointerIds[s] != INVALID_POINTER_ID) {
                count++;
            }
        }
        return count;
    }

    public void clearTouchSlots() {
        slotPointerIds[0] = INVALID_POINTER_ID;
        slotPointerIds[1] = INVALID_POINTER_ID;
    }

    // ---- Reset & inspection helpers ----

    public boolean resetTwoFingerState() {
        boolean wasActive = twoFingerGestureActive;
        twoFingerGestureActive = false;
        twoFingerHasTwoPointers = false;
        pinchGestureCommitted = false;
        twoFingerPanCommitted = false;
        pinchInitialSpan = 0f;
        return wasActive;
    }

    public boolean resetAll() {
        boolean wasTwoFingerActive = resetTwoFingerState();
        swallowedOscPointerIds.clear();
        clearTouchSlots();
        threeFingerGestureActive = false;
        threeFingerDownTime = 0L;
        return wasTwoFingerActive;
    }

    public boolean isPointerSwallowed(int pointerId) {
        return swallowedOscPointerIds.contains(pointerId);
    }

    public boolean hasSwallowedPointers() {
        return !swallowedOscPointerIds.isEmpty();
    }

    public boolean isTwoFingerGestureActive() {
        return twoFingerGestureActive;
    }

    public boolean isThreeFingerGestureActive() {
        return threeFingerGestureActive;
    }

    public boolean isPinchGestureCommitted() {
        return pinchGestureCommitted;
    }

    public boolean isTwoFingerPanCommitted() {
        return twoFingerPanCommitted;
    }
}
