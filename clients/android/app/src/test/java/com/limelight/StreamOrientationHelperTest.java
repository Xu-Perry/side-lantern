package com.limelight;

import android.content.pm.ActivityInfo;
import android.content.res.Configuration;

import com.limelight.utils.StreamOrientationHelper;

import org.junit.Test;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class StreamOrientationHelperTest {

    @Test
    public void defaultAndExitOrientationsRespectUserSettings() {
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_FULL_USER,
                StreamOrientationHelper.defaultStreamOrientation());
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_USER,
                StreamOrientationHelper.exitRestoreOrientation());
    }

    @Test
    public void manualRotationTogglesBetweenUserLandscapeAndUserPortrait() {
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE,
                StreamOrientationHelper.nextManualOrientation(Configuration.ORIENTATION_PORTRAIT));
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE,
                StreamOrientationHelper.nextManualOrientation(Configuration.ORIENTATION_UNDEFINED));
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT,
                StreamOrientationHelper.nextManualOrientation(Configuration.ORIENTATION_LANDSCAPE));
    }

    @Test
    public void defaultOrientationSkippedDuringManualOverrideOrExit() {
        // Normal startup / rotation without manual override
        assertTrue(StreamOrientationHelper.shouldApplyDefaultOrientation(
                ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED, false));

        // Manual landscape or portrait override must NOT be overwritten by onConfigurationChanged
        assertFalse(StreamOrientationHelper.shouldApplyDefaultOrientation(
                ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE, false));
        assertFalse(StreamOrientationHelper.shouldApplyDefaultOrientation(
                ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT, false));

        // Exiting stream must NOT re-apply FULL_USER even after manual override is cleared
        assertFalse(StreamOrientationHelper.shouldApplyDefaultOrientation(
                ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED, true));
    }

    @Test
    public void detectsWhenResumedActivityNeedsOrientationReconcile() {
        assertTrue(StreamOrientationHelper.needsOrientationReconcile(
                Configuration.ORIENTATION_PORTRAIT, Configuration.ORIENTATION_LANDSCAPE));
        assertTrue(StreamOrientationHelper.needsOrientationReconcile(
                Configuration.ORIENTATION_PORTRAIT, Configuration.ORIENTATION_UNDEFINED));
        assertFalse(StreamOrientationHelper.needsOrientationReconcile(
                Configuration.ORIENTATION_PORTRAIT, Configuration.ORIENTATION_PORTRAIT));
        assertFalse(StreamOrientationHelper.needsOrientationReconcile(
                Configuration.ORIENTATION_UNDEFINED, Configuration.ORIENTATION_LANDSCAPE));
    }
}
