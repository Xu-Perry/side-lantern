package com.limelight.utils;

import android.content.pm.ActivityInfo;
import android.content.res.Configuration;

/**
 * Pure orientation-policy decisions for streaming and returning to portrait-locked UI activities.
 */
public final class StreamOrientationHelper {
    private StreamOrientationHelper() {}

    /**
     * Default orientation used by the streaming activity when no manual override is active.
     */
    public static int defaultStreamOrientation() {
        return ActivityInfo.SCREEN_ORIENTATION_FULL_USER;
    }

    /**
     * Orientation applied before exiting the streaming activity so Android honors the system
     * Portrait Orientation Lock (while still allowing rotation when Auto-Rotate is enabled).
     */
    public static int exitRestoreOrientation() {
        return ActivityInfo.SCREEN_ORIENTATION_USER;
    }

    /**
     * Computes the target requested orientation when the user taps "Rotate Screen" manually.
     */
    public static int nextManualOrientation(int currentConfigOrientation) {
        return currentConfigOrientation == Configuration.ORIENTATION_LANDSCAPE
                ? ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT
                : ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE;
    }

    /**
     * Returns true only when automatic orientation setup should run (no manual override and not exiting).
     */
    public static boolean shouldApplyDefaultOrientation(int manualOrientationOverride, boolean isExiting) {
        return !isExiting && manualOrientationOverride == ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED;
    }

    /**
     * Returns true when a non-streaming activity resumed under a different orientation than it last rendered.
     */
    public static boolean needsOrientationReconcile(int currentConfigOrientation, int lastRenderedOrientation) {
        return currentConfigOrientation != Configuration.ORIENTATION_UNDEFINED
                && currentConfigOrientation != lastRenderedOrientation;
    }
}
