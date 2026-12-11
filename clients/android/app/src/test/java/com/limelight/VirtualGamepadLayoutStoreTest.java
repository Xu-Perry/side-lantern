package com.limelight;

import com.limelight.binding.input.virtual_controller.VirtualControllerElement;
import com.limelight.binding.input.virtual_controller.VirtualControllerZoneHelper;
import com.limelight.binding.input.virtual_controller.VirtualGamepadElementLayout;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutDocument;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutProfile;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutStore;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutStore.ElementSpec;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutStore.PixelRect;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutStore.SafeArea;

import org.json.JSONObject;
import org.junit.Test;

import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

public class VirtualGamepadLayoutStoreTest {

    // ---- v1 JSON serialization & deserialization ----

    @Test
    public void v1JsonRoundTripPreservesGlobalOpacityProfilesAndOverrides() throws Exception {
        VirtualGamepadLayoutDocument original = VirtualGamepadLayoutStore.createDefaultDocument(0.75f, false, true);
        original.landscape.presetId = VirtualGamepadLayoutStore.PRESET_CUSTOM;
        VirtualGamepadElementLayout dpad = original.landscape.get(VirtualGamepadLayoutStore.KEY_DPAD);
        dpad.cx = 0.22f;
        dpad.cy = 0.68f;
        dpad.scale = 1.35f;
        dpad.opacity = 0.45f;
        dpad.visible = true;

        VirtualGamepadElementLayout l1 = original.landscape.get(VirtualGamepadLayoutStore.KEY_L1);
        l1.visible = false;
        l1.opacity = null;

        original.portrait.presetId = VirtualGamepadLayoutStore.PRESET_FPS;
        VirtualGamepadElementLayout portraitA = original.portrait.get(VirtualGamepadLayoutStore.KEY_A);
        portraitA.cx = 0.81f;
        portraitA.cy = 0.72f;
        portraitA.scale = 0.75f;
        portraitA.opacity = 0.95f;

        String json = original.toJsonString();
        JSONObject raw = new JSONObject(json);
        assertEquals(VirtualGamepadLayoutDocument.SCHEMA_VERSION, raw.getInt("version"));
        assertTrue(raw.has("profiles"));
        assertTrue(raw.getJSONObject("profiles").has("landscape"));
        assertTrue(raw.getJSONObject("profiles").has("portrait"));

        VirtualGamepadLayoutDocument restored = VirtualGamepadLayoutDocument.fromJsonString(json, 0.90f, false);
        assertEquals(0.75f, restored.globalOpacity, 0.001f);
        assertEquals(VirtualGamepadLayoutStore.PRESET_CUSTOM, restored.landscape.presetId);
        assertEquals(VirtualGamepadLayoutStore.PRESET_FPS, restored.portrait.presetId);

        VirtualGamepadElementLayout restoredDpad = restored.landscape.get(VirtualGamepadLayoutStore.KEY_DPAD);
        assertEquals(0.22f, restoredDpad.cx, 0.001f);
        assertEquals(0.68f, restoredDpad.cy, 0.001f);
        assertEquals(1.35f, restoredDpad.scale, 0.001f);
        assertNotNull(restoredDpad.opacity);
        assertEquals(0.45f, restoredDpad.opacity, 0.001f);
        assertEquals(0.45f, restoredDpad.effectiveOpacity(restored.globalOpacity), 0.001f);
        assertTrue(restoredDpad.visible);

        VirtualGamepadElementLayout restoredL1 = restored.landscape.get(VirtualGamepadLayoutStore.KEY_L1);
        assertFalse(restoredL1.visible);
        assertNull(restoredL1.opacity);
        assertEquals(0.75f, restoredL1.effectiveOpacity(restored.globalOpacity), 0.001f);

        VirtualGamepadElementLayout restoredPortraitA = restored.portrait.get(VirtualGamepadLayoutStore.KEY_A);
        assertEquals(0.81f, restoredPortraitA.cx, 0.001f);
        assertEquals(0.72f, restoredPortraitA.cy, 0.001f);
        assertEquals(0.75f, restoredPortraitA.scale, 0.001f);
        assertNotNull(restoredPortraitA.opacity);
        assertEquals(0.95f, restoredPortraitA.opacity, 0.001f);
    }

    @Test
    public void corruptOrUnsupportedJsonFallsBackCleanlyToDefaults() {
        String[] invalidPayloads = new String[]{
                null,
                "",
                "   ",
                "{not valid json",
                "[]",
                "{\"version\": 99, \"globalOpacity\": 0.5}",
                "{\"globalOpacity\": 0.5}"
        };

        for (String payload : invalidPayloads) {
            VirtualGamepadLayoutDocument doc = VirtualGamepadLayoutDocument.fromJsonString(payload, 0.85f, false);
            assertNotNull(doc);
            assertEquals(0.85f, doc.globalOpacity, 0.001f);
            assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.landscape.presetId);
            assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.portrait.presetId);
            for (String key : VirtualGamepadLayoutStore.CANONICAL_KEYS) {
                assertNotNull("Missing landscape key " + key, doc.landscape.get(key));
                assertNotNull("Missing portrait key " + key, doc.portrait.get(key));
            }
        }

        // Valid v1 envelope with malformed element values should clamp/fallback individual fields
        String partiallyCorrupt = "{"
                + "\"version\":1,"
                + "\"globalOpacity\":\"bad\","
                + "\"profiles\":{"
                + "  \"landscape\":{"
                + "    \"preset\":\"custom\","
                + "    \"elements\":{"
                + "      \"a\":{\"cx\":-3.0,\"cy\":5.0,\"scale\":9.9,\"opacity\":0.01,\"visible\":true},"
                + "      \"b\":{\"cx\":\"nan\",\"cy\":null,\"scale\":\"bad\",\"opacity\":\"bad\"}"
                + "    }"
                + "  }"
                + "}}";
        VirtualGamepadLayoutDocument partial = VirtualGamepadLayoutDocument.fromJsonString(partiallyCorrupt, 0.80f, false);
        assertEquals(0.80f, partial.globalOpacity, 0.001f);
        VirtualGamepadElementLayout elemA = partial.landscape.get(VirtualGamepadLayoutStore.KEY_A);
        assertEquals(0.0f, elemA.cx, 0.0001f);
        assertEquals(1.0f, elemA.cy, 0.0001f);
        assertEquals(VirtualGamepadElementLayout.MAX_SCALE, elemA.scale, 0.0001f);
        assertNotNull(elemA.opacity);
        assertEquals(VirtualGamepadElementLayout.MIN_OPACITY, elemA.opacity, 0.0001f);

        VirtualGamepadElementLayout elemB = partial.landscape.get(VirtualGamepadLayoutStore.KEY_B);
        assertNotNull(elemB);
        assertTrue(elemB.cx >= 0f && elemB.cx <= 1f);
        assertTrue(elemB.cy >= 0f && elemB.cy <= 1f);
        assertTrue(elemB.scale >= VirtualGamepadElementLayout.MIN_SCALE && elemB.scale <= VirtualGamepadElementLayout.MAX_SCALE);
        assertNull(elemB.opacity);
    }

    // ---- Portrait vs Landscape defaults & ZERO off-screen/negative coords in Portrait ----

    @Test
    public void portraitAndLandscapeDefaultsStayStrictlyWithinSafeAreaAcrossAllPresetsAndAspectRatios() {
        String[] presets = new String[]{
                VirtualGamepadLayoutStore.PRESET_DEFAULT,
                VirtualGamepadLayoutStore.PRESET_COMPACT,
                VirtualGamepadLayoutStore.PRESET_FPS,
                VirtualGamepadLayoutStore.PRESET_MINIMAL
        };

        SafeArea[] portraitSafeAreas = new SafeArea[]{
                new SafeArea(16, 96, 1064, 2340),   // 20:9 phone with status/notch cutout
                new SafeArea(12, 12, 1068, 1908),   // 16:9 phone
                new SafeArea(12, 60, 708, 1560),    // compact 720p portrait phone
                new SafeArea(16, 48, 1520, 2000),   // 3:4 portrait tablet
                new SafeArea(16, 48, 1752, 2160)    // 4:5 foldable inner portrait screen
        };

        SafeArea[] landscapeSafeAreas = new SafeArea[]{
                new SafeArea(120, 16, 2280, 1064),  // 20:9 phone with camera cutout
                new SafeArea(12, 12, 1908, 1068),   // 16:9 standard landscape
                new SafeArea(12, 12, 1268, 788),    // 16:10 compact landscape
                new SafeArea(16, 16, 2544, 1584),   // 16:10 tablet landscape
                new SafeArea(16, 16, 2032, 1520)    // 4:3 tablet landscape
        };

        for (String preset : presets) {
            VirtualGamepadLayoutProfile portraitProfile =
                    VirtualGamepadLayoutStore.createPresetProfile(preset, true, true);
            for (SafeArea safe : portraitSafeAreas) {
                assertTrue(safe.isPortrait());
                for (ElementSpec spec : VirtualGamepadLayoutStore.getAllSpecs()) {
                    VirtualGamepadElementLayout elem = portraitProfile.get(spec.key);
                    assertNotNull("Missing element " + spec.key + " in portrait " + preset, elem);
                    PixelRect rect = VirtualGamepadLayoutStore.resolveElementBounds(safe, spec, elem);

                    assertTrue("Portrait negative/off-left X for " + spec.key + " (" + preset + "): " + rect.left,
                            rect.left >= (int) Math.ceil(safe.left) && rect.left >= 0);
                    assertTrue("Portrait negative/off-top Y for " + spec.key + " (" + preset + "): " + rect.top,
                            rect.top >= (int) Math.ceil(safe.top) && rect.top >= 0);
                    assertTrue("Portrait off-right for " + spec.key + " (" + preset + "): " + rect.right(),
                            rect.right() <= (int) Math.floor(safe.right));
                    assertTrue("Portrait off-bottom for " + spec.key + " (" + preset + "): " + rect.bottom(),
                            rect.bottom() <= (int) Math.floor(safe.bottom));
                    assertTrue("Portrait width must be positive for " + spec.key, rect.width > 0);
                    assertTrue("Portrait height must be positive for " + spec.key, rect.height > 0);

                    if (VirtualGamepadLayoutStore.PRESET_DEFAULT.equals(preset) && elem.visible) {
                        // Portrait default controls sit cleanly below the top video viewport
                        assertTrue("Portrait default " + spec.key + " should stay below top video area",
                                rect.top >= safe.top + safe.height() * 0.42f);
                    }
                }
            }

            VirtualGamepadLayoutProfile landscapeProfile =
                    VirtualGamepadLayoutStore.createPresetProfile(preset, false, true);
            for (SafeArea safe : landscapeSafeAreas) {
                assertFalse(safe.isPortrait());
                for (ElementSpec spec : VirtualGamepadLayoutStore.getAllSpecs()) {
                    VirtualGamepadElementLayout elem = landscapeProfile.get(spec.key);
                    assertNotNull("Missing element " + spec.key + " in landscape " + preset, elem);
                    PixelRect rect = VirtualGamepadLayoutStore.resolveElementBounds(safe, spec, elem);

                    assertTrue("Landscape off-left for " + spec.key + " (" + preset + ")",
                            rect.left >= (int) Math.ceil(safe.left) && rect.left >= 0);
                    assertTrue("Landscape off-top for " + spec.key + " (" + preset + ")",
                            rect.top >= (int) Math.ceil(safe.top) && rect.top >= 0);
                    assertTrue("Landscape off-right for " + spec.key + " (" + preset + ")",
                            rect.right() <= (int) Math.floor(safe.right));
                    assertTrue("Landscape off-bottom for " + spec.key + " (" + preset + ")",
                            rect.bottom() <= (int) Math.floor(safe.bottom));
                    assertTrue(rect.width > 0 && rect.height > 0);
                }
            }
        }
    }

    // ---- Bounds clamping & drag normalization ----

    @Test
    public void boundsClampingKeepsMaxScaleCornerElementsInsideSafeArea() {
        SafeArea safe = new SafeArea(80, 40, 1000, 1900);
        ElementSpec dpadSpec = VirtualGamepadLayoutStore.getSpec(VirtualGamepadLayoutStore.KEY_DPAD);
        assertNotNull(dpadSpec);

        VirtualGamepadElementLayout topLeftOversized =
                new VirtualGamepadElementLayout(-5.0f, -5.0f, 3.0f, 0.0f, true);
        assertEquals(0.0f, topLeftOversized.cx, 0.0001f);
        assertEquals(0.0f, topLeftOversized.cy, 0.0001f);
        assertEquals(VirtualGamepadElementLayout.MAX_SCALE, topLeftOversized.scale, 0.0001f);
        assertEquals(VirtualGamepadElementLayout.MIN_OPACITY, topLeftOversized.opacity, 0.0001f);

        PixelRect tlRect = VirtualGamepadLayoutStore.resolveElementBounds(safe, dpadSpec, topLeftOversized);
        assertEquals(80, tlRect.left);
        assertEquals(40, tlRect.top);
        assertTrue(tlRect.right() <= 1000);
        assertTrue(tlRect.bottom() <= 1900);

        VirtualGamepadElementLayout bottomRightOversized =
                new VirtualGamepadElementLayout(5.0f, 5.0f, 1.8f, 2.0f, true);
        assertEquals(1.0f, bottomRightOversized.cx, 0.0001f);
        assertEquals(1.0f, bottomRightOversized.cy, 0.0001f);
        assertEquals(VirtualGamepadElementLayout.MAX_OPACITY, bottomRightOversized.opacity, 0.0001f);

        PixelRect brRect = VirtualGamepadLayoutStore.resolveElementBounds(safe, dpadSpec, bottomRightOversized);
        assertTrue(brRect.left >= 80);
        assertTrue(brRect.top >= 40);
        assertEquals(1000, brRect.right());
        assertEquals(1900, brRect.bottom());

        // Dragging pixel center far outside safe area clamps cleanly back to safe bounds
        float[] clampedNorm = VirtualGamepadLayoutStore.pixelCenterToNormalized(
                safe, dpadSpec, 1.2f, -500f, 9999f);
        VirtualGamepadElementLayout dragged = new VirtualGamepadElementLayout(
                clampedNorm[0], clampedNorm[1], 1.2f, null, true);
        PixelRect draggedRect = VirtualGamepadLayoutStore.resolveElementBounds(safe, dpadSpec, dragged);
        assertEquals(80, draggedRect.left);
        assertEquals(1900, draggedRect.bottom());
    }

    // ---- Legacy "OSC" migration ----

    @Test
    public void legacyOscMigrationConvertsValidPixelsToLandscapeAndClampsOutOfBounds() {
        VirtualGamepadLayoutDocument doc = VirtualGamepadLayoutStore.createDefaultDocument(0.90f, false, false);
        VirtualGamepadElementLayout originalPortraitA = doc.portrait.get(VirtualGamepadLayoutStore.KEY_A).copy();

        Map<String, Object> legacy = new HashMap<>();
        // Button A (EID_A = 6) placed at (1500, 400) size 160x160 on 1920x1080 landscape
        legacy.put(String.valueOf(VirtualControllerElement.EID_A),
                "{\"LEFT\":1500,\"TOP\":400,\"WIDTH\":160,\"HEIGHT\":160}");
        // Broken off-screen negative button B (EID_B = 7) from upstream Portrait bug
        legacy.put(String.valueOf(VirtualControllerElement.EID_B),
                "{\"LEFT\":-2800,\"TOP\":1600,\"WIDTH\":2000,\"HEIGHT\":2000}");
        // L3 button (EID_LSB = 14) should be migrated and marked visible
        legacy.put(String.valueOf(VirtualControllerElement.EID_LSB),
                "{\"LEFT\":100,\"TOP\":800,\"WIDTH\":180,\"HEIGHT\":120}");
        // Corrupt & unknown entries must be skipped safely
        legacy.put("not_a_number", "{\"LEFT\":10,\"TOP\":10,\"WIDTH\":50,\"HEIGHT\":50}");
        legacy.put("999", "{\"LEFT\":10,\"TOP\":10,\"WIDTH\":50,\"HEIGHT\":50}");
        legacy.put(String.valueOf(VirtualControllerElement.EID_X), "{broken json");
        legacy.put(String.valueOf(VirtualControllerElement.EID_Y),
                "{\"LEFT\":10,\"TOP\":10,\"WIDTH\":0,\"HEIGHT\":-5}");

        boolean migrated = VirtualGamepadLayoutStore.migrateLegacyOscEntries(legacy, 1080f, 1920f, doc);
        assertTrue(migrated);
        assertEquals(VirtualGamepadLayoutStore.PRESET_CUSTOM, doc.landscape.presetId);

        // Verify button A migrated accurately into landscape (center = 1580, 480 on 1920x1080)
        VirtualGamepadElementLayout migratedA = doc.landscape.get(VirtualGamepadLayoutStore.KEY_A);
        assertEquals(1580f / 1920f, migratedA.cx, 0.01f);
        assertEquals(480f / 1080f, migratedA.cy, 0.01f);
        assertTrue(migratedA.scale >= VirtualGamepadElementLayout.MIN_SCALE
                && migratedA.scale <= VirtualGamepadElementLayout.MAX_SCALE);

        // Verify broken off-screen button B was safely clamped inside [0, 1] and valid scale
        VirtualGamepadElementLayout migratedB = doc.landscape.get(VirtualGamepadLayoutStore.KEY_B);
        assertTrue(migratedB.cx >= 0f && migratedB.cx <= 1f);
        assertTrue(migratedB.cy >= 0f && migratedB.cy <= 1f);
        assertEquals(VirtualGamepadElementLayout.MAX_SCALE, migratedB.scale, 0.001f);
        SafeArea landscapeSafe = new SafeArea(0, 0, 1920, 1080);
        PixelRect bRect = VirtualGamepadLayoutStore.resolveElementBounds(
                landscapeSafe, VirtualGamepadLayoutStore.getSpec(VirtualGamepadLayoutStore.KEY_B), migratedB);
        assertTrue(bRect.left >= 0 && bRect.top >= 0 && bRect.right() <= 1920 && bRect.bottom() <= 1080);

        // Verify L3 became visible
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_L3).visible);

        // Verify portrait profile was NOT polluted by legacy landscape pixel entries
        assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.portrait.presetId);
        VirtualGamepadElementLayout portraitA = doc.portrait.get(VirtualGamepadLayoutStore.KEY_A);
        assertEquals(originalPortraitA.cx, portraitA.cx, 0.0001f);
        assertEquals(originalPortraitA.cy, portraitA.cy, 0.0001f);
    }

    @Test
    public void emptyLegacyMapDoesNotModifyTargetDocument() {
        VirtualGamepadLayoutDocument doc = VirtualGamepadLayoutStore.createDefaultDocument(0.90f, false, false);
        assertFalse(VirtualGamepadLayoutStore.migrateLegacyOscEntries(Collections.emptyMap(), 1920f, 1080f, doc));
        assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.landscape.presetId);
    }

    // ---- Preset switching & Reset ----

    @Test
    public void presetSwitchingAndResetUpdateOnlyTargetOrientation() {
        VirtualGamepadLayoutDocument doc = VirtualGamepadLayoutStore.createDefaultDocument(0.90f, false, false);

        // Switch portrait to Minimal (L3/R3)
        doc.setProfile(true, VirtualGamepadLayoutStore.createPresetProfile(
                VirtualGamepadLayoutStore.PRESET_MINIMAL, true, false));
        assertEquals(VirtualGamepadLayoutStore.PRESET_MINIMAL, doc.portrait.presetId);
        assertTrue(doc.portrait.get(VirtualGamepadLayoutStore.KEY_L3).visible);
        assertTrue(doc.portrait.get(VirtualGamepadLayoutStore.KEY_R3).visible);
        assertFalse(doc.portrait.get(VirtualGamepadLayoutStore.KEY_DPAD).visible);
        assertFalse(doc.portrait.get(VirtualGamepadLayoutStore.KEY_A).visible);
        assertFalse(doc.portrait.get(VirtualGamepadLayoutStore.KEY_GUIDE).visible);

        // Landscape remains untouched in Default preset
        assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.landscape.presetId);
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_DPAD).visible);
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_A).visible);
        assertFalse(doc.landscape.get(VirtualGamepadLayoutStore.KEY_L3).visible);

        // Switch landscape to Compact, then FPS
        doc.setProfile(false, VirtualGamepadLayoutStore.createPresetProfile(
                VirtualGamepadLayoutStore.PRESET_COMPACT, false, false));
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_DPAD).scale <= 0.85f);

        doc.setProfile(false, VirtualGamepadLayoutStore.createPresetProfile(
                VirtualGamepadLayoutStore.PRESET_FPS, false, true));
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_LS).scale >= 1.10f);
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_L3).visible);
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_R3).visible);
        assertTrue(doc.landscape.get(VirtualGamepadLayoutStore.KEY_GUIDE).visible);

        // Reset portrait back to Default restores full visibility while keeping landscape FPS intact
        doc.setProfile(true, VirtualGamepadLayoutStore.createPresetProfile(
                VirtualGamepadLayoutStore.PRESET_DEFAULT, true, false));
        assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.portrait.presetId);
        assertTrue(doc.portrait.get(VirtualGamepadLayoutStore.KEY_DPAD).visible);
        assertTrue(doc.portrait.get(VirtualGamepadLayoutStore.KEY_A).visible);
        assertFalse(doc.portrait.get(VirtualGamepadLayoutStore.KEY_L3).visible);
        assertEquals(VirtualGamepadLayoutStore.PRESET_FPS, doc.landscape.presetId);
    }

    // ---- Hidden element deadzone exclusion ----

    @Test
    public void hiddenElementsAreExcludedFromDeadzoneBoundsAndClusterHulls() {
        SafeArea safe = new SafeArea(0, 0, 1920, 1080);
        VirtualGamepadLayoutProfile profile = VirtualGamepadLayoutStore.createPresetProfile(
                VirtualGamepadLayoutStore.PRESET_DEFAULT, false, false);

        ElementSpec aSpec = VirtualGamepadLayoutStore.getSpec(VirtualGamepadLayoutStore.KEY_A);
        ElementSpec dpadSpec = VirtualGamepadLayoutStore.getSpec(VirtualGamepadLayoutStore.KEY_DPAD);
        PixelRect aRect = VirtualGamepadLayoutStore.resolveElementBounds(
                safe, aSpec, profile.get(VirtualGamepadLayoutStore.KEY_A));
        PixelRect dpadRect = VirtualGamepadLayoutStore.resolveElementBounds(
                safe, dpadSpec, profile.get(VirtualGamepadLayoutStore.KEY_DPAD));

        // When visible, both D-Pad and button A register in deadzones
        List<VirtualControllerZoneHelper.ElementBounds> visibleBounds =
                VirtualGamepadLayoutStore.buildVisibleElementBounds(profile, safe);
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(
                dpadRect.centerX(), dpadRect.centerY(), 24f, visibleBounds));
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(
                aRect.centerX(), aRect.centerY(), 24f, visibleBounds));

        // Hide D-Pad and all ABXY face buttons
        profile.get(VirtualGamepadLayoutStore.KEY_DPAD).visible = false;
        profile.get(VirtualGamepadLayoutStore.KEY_A).visible = false;
        profile.get(VirtualGamepadLayoutStore.KEY_B).visible = false;
        profile.get(VirtualGamepadLayoutStore.KEY_X).visible = false;
        profile.get(VirtualGamepadLayoutStore.KEY_Y).visible = false;

        List<VirtualControllerZoneHelper.ElementBounds> updatedBounds =
                VirtualGamepadLayoutStore.buildVisibleElementBounds(profile, safe);
        assertEquals(visibleBounds.size() - 5, updatedBounds.size());

        // Hidden D-Pad and ABXY locations must NOT block touches or trigger cluster hulls
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(
                dpadRect.centerX(), dpadRect.centerY(), 24f, updatedBounds));
        assertFalse(VirtualControllerZoneHelper.isPointInControlOrDeadzone(
                aRect.centerX(), aRect.centerY(), 24f, updatedBounds));

        // Restoring D-Pad re-includes it immediately
        profile.get(VirtualGamepadLayoutStore.KEY_DPAD).visible = true;
        List<VirtualControllerZoneHelper.ElementBounds> restoredBounds =
                VirtualGamepadLayoutStore.buildVisibleElementBounds(profile, safe);
        assertTrue(VirtualControllerZoneHelper.isPointInControlOrDeadzone(
                dpadRect.centerX(), dpadRect.centerY(), 24f, restoredBounds));
    }

    @Test
    public void opacityPercentConversionClampsToValidRange() {
        assertEquals(15, VirtualGamepadLayoutStore.opacityToPercent(0.0f));
        assertEquals(15, VirtualGamepadLayoutStore.opacityToPercent(0.15f));
        assertEquals(50, VirtualGamepadLayoutStore.opacityToPercent(0.50f));
        assertEquals(90, VirtualGamepadLayoutStore.opacityToPercent(0.90f));
        assertEquals(100, VirtualGamepadLayoutStore.opacityToPercent(1.5f));
    }

    @Test
    public void builtInPresetsHaveZeroPairwiseVisibleControlOverlapsAcrossPhoneTabletAndFoldableScreens() {
        String[] presets = new String[]{
                VirtualGamepadLayoutStore.PRESET_DEFAULT,
                VirtualGamepadLayoutStore.PRESET_COMPACT,
                VirtualGamepadLayoutStore.PRESET_FPS,
                VirtualGamepadLayoutStore.PRESET_MINIMAL
        };
        SafeArea[] safeAreas = new SafeArea[]{
                // Landscape phones & tablets
                new SafeArea(120, 16, 2280, 1064),  // 20:9 phone with cutout
                new SafeArea(12, 12, 1908, 1068),   // 16:9 phone
                new SafeArea(16, 16, 2544, 1584),   // 16:10 tablet
                new SafeArea(16, 16, 2032, 1520),   // 4:3 tablet
                // Portrait phones, tablets & foldables
                new SafeArea(16, 96, 1064, 2340),   // 20:9 phone
                new SafeArea(12, 12, 1068, 1908),   // 16:9 phone
                new SafeArea(16, 48, 1520, 2000),   // 3:4 portrait tablet
                new SafeArea(16, 48, 1752, 2160)    // 4:5 foldable inner portrait screen
        };

        List<ElementSpec> specs = VirtualGamepadLayoutStore.getAllSpecs();
        for (String preset : presets) {
            for (SafeArea safe : safeAreas) {
                VirtualGamepadLayoutProfile profile =
                        VirtualGamepadLayoutStore.createPresetProfile(preset, safe.isPortrait(), true);
                for (int i = 0; i < specs.size(); i++) {
                    ElementSpec specA = specs.get(i);
                    VirtualGamepadElementLayout elemA = profile.get(specA.key);
                    if (elemA == null || !elemA.visible) {
                        continue;
                    }
                    PixelRect rectA = VirtualGamepadLayoutStore.resolveElementBounds(safe, specA, elemA);
                    for (int j = i + 1; j < specs.size(); j++) {
                        ElementSpec specB = specs.get(j);
                        VirtualGamepadElementLayout elemB = profile.get(specB.key);
                        if (elemB == null || !elemB.visible) {
                            continue;
                        }
                        PixelRect rectB = VirtualGamepadLayoutStore.resolveElementBounds(safe, specB, elemB);
                        int overlapW = Math.min(rectA.right(), rectB.right()) - Math.max(rectA.left, rectB.left);
                        int overlapH = Math.min(rectA.bottom(), rectB.bottom()) - Math.max(rectA.top, rectB.top);
                        boolean overlaps = overlapW > 0 && overlapH > 0;
                        assertFalse(
                                String.format(
                                        "Overlap detected in preset=%s portrait=%s safe=%.0fx%.0f between %s [%d,%d,%d,%d] and %s [%d,%d,%d,%d] (%dx%d)",
                                        preset, safe.isPortrait(), safe.width(), safe.height(),
                                        specA.key, rectA.left, rectA.top, rectA.right(), rectA.bottom(),
                                        specB.key, rectB.left, rectB.top, rectB.right(), rectB.bottom(),
                                        overlapW, overlapH),
                                overlaps);
                    }
                }
            }
        }
    }

    @Test
    public void nanAndInfinityInputsClampSafelyAndNullPresetFallsBackCleanly() {
        VirtualGamepadElementLayout nanElem = new VirtualGamepadElementLayout(
                Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY, Float.NaN, true);
        assertEquals(0.5f, nanElem.cx, 0.0001f);
        assertEquals(0.5f, nanElem.cy, 0.0001f);
        assertEquals(1.0f, nanElem.scale, 0.0001f);
        assertNotNull(nanElem.opacity);
        assertEquals(0.9f, nanElem.opacity, 0.0001f);

        SafeArea safe = new SafeArea(20, 40, 1020, 1940);
        ElementSpec aSpec = VirtualGamepadLayoutStore.getSpec(VirtualGamepadLayoutStore.KEY_A);
        float[] normNan = VirtualGamepadLayoutStore.pixelCenterToNormalized(
                safe, aSpec, Float.NaN, Float.NaN, Float.POSITIVE_INFINITY);
        assertEquals(0.5f, normNan[0], 0.001f);
        assertEquals(0.5f, normNan[1], 0.001f);

        String nullPresetJson = "{"
                + "\"version\":1,"
                + "\"globalOpacity\":0.85,"
                + "\"profiles\":{\"landscape\":{\"preset\":null,\"elements\":{}},\"portrait\":{\"preset\":null,\"elements\":{}}}"
                + "}";
        VirtualGamepadLayoutDocument doc = VirtualGamepadLayoutDocument.fromJsonString(nullPresetJson, 0.90f, false);
        assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.landscape.presetId);
        assertEquals(VirtualGamepadLayoutStore.PRESET_DEFAULT, doc.portrait.presetId);
    }
}
