package com.limelight.binding.input.virtual_controller;

import android.content.Context;
import android.content.SharedPreferences;
import android.util.DisplayMetrics;

import com.limelight.LimeLog;
import com.limelight.preferences.PreferenceConfiguration;

import org.json.JSONException;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * Unified v1 virtual gamepad layout store:
 * - Canonical element specification catalog and base size factors derived from min(safeW, safeH)
 * - Safe-area bounds resolution and center clamping (prevents off-screen controls in Portrait/Landscape)
 * - Built-in presets (Default, Compact, FPS / Action, Minimal L3/R3) for Landscape and Portrait
 * - JSON persistence in SharedPreferences("SideLantern_OSC_Layout") key "layout_v1"
 * - One-time migration from legacy SharedPreferences("OSC") raw pixel entries into profiles.landscape
 * - Bidirectional globalOpacity sync with PreferenceConfiguration.oscOpacity
 */
public final class VirtualGamepadLayoutStore {
    public static final String PREF_NAME = "SideLantern_OSC_Layout";
    public static final String KEY_LAYOUT_V1 = "layout_v1";
    public static final String KEY_SYNCED_OPACITY = "synced_osc_opacity_percent";

    public static final String PRESET_DEFAULT = "default";
    public static final String PRESET_COMPACT = "compact";
    public static final String PRESET_FPS = "fps";
    public static final String PRESET_MINIMAL = "minimal";
    public static final String PRESET_CUSTOM = "custom";

    public static final String KEY_DPAD = "dpad";
    public static final String KEY_A = "a";
    public static final String KEY_B = "b";
    public static final String KEY_X = "x";
    public static final String KEY_Y = "y";
    public static final String KEY_LS = "ls";
    public static final String KEY_RS = "rs";
    public static final String KEY_L1 = "l1";
    public static final String KEY_R1 = "r1";
    public static final String KEY_L2 = "l2";
    public static final String KEY_R2 = "r2";
    public static final String KEY_L3 = "l3";
    public static final String KEY_R3 = "r3";
    public static final String KEY_START = "start";
    public static final String KEY_SELECT = "select";
    public static final String KEY_GUIDE = "guide";

    public static final String[] CANONICAL_KEYS = new String[]{
            KEY_DPAD,
            KEY_A, KEY_B, KEY_X, KEY_Y,
            KEY_LS, KEY_RS,
            KEY_L1, KEY_R1, KEY_L2, KEY_R2,
            KEY_L3, KEY_R3,
            KEY_START, KEY_SELECT, KEY_GUIDE
    };

    private static final float MIN_ELEMENT_PX = 24f;

    public static final class ElementSpec {
        public final String key;
        public final int elementId;
        public final String displayName;
        public final float baseWidthFactor;
        public final float baseHeightFactor;

        public ElementSpec(String key, int elementId, String displayName, float baseWidthFactor, float baseHeightFactor) {
            this.key = key;
            this.elementId = elementId;
            this.displayName = displayName;
            this.baseWidthFactor = baseWidthFactor;
            this.baseHeightFactor = baseHeightFactor;
        }
    }

    public static final class SafeArea {
        public final float left;
        public final float top;
        public final float right;
        public final float bottom;

        public SafeArea(float left, float top, float right, float bottom) {
            float l = Math.max(0f, left);
            float t = Math.max(0f, top);
            float r = Math.max(l + 1f, right);
            float b = Math.max(t + 1f, bottom);
            this.left = l;
            this.top = t;
            this.right = r;
            this.bottom = b;
        }

        public float width() {
            return right - left;
        }

        public float height() {
            return bottom - top;
        }

        public float minDim() {
            return Math.min(width(), height());
        }

        public boolean isPortrait() {
            return height() > width();
        }
    }

    public static final class PixelRect {
        public final int left;
        public final int top;
        public final int width;
        public final int height;

        public PixelRect(int left, int top, int width, int height) {
            this.left = left;
            this.top = top;
            this.width = width;
            this.height = height;
        }

        public int right() {
            return left + width;
        }

        public int bottom() {
            return top + height;
        }

        public float centerX() {
            return left + width * 0.5f;
        }

        public float centerY() {
            return top + height * 0.5f;
        }
    }

    private static final List<ElementSpec> ELEMENT_SPECS;
    private static final Map<String, ElementSpec> SPEC_BY_KEY;
    private static final Map<Integer, ElementSpec> SPEC_BY_EID;

    static {
        List<ElementSpec> specs = new ArrayList<>();
        specs.add(new ElementSpec(KEY_DPAD, VirtualControllerElement.EID_DPAD, "D-Pad", 0.32f, 0.32f));
        specs.add(new ElementSpec(KEY_A, VirtualControllerElement.EID_A, "A", 0.13f, 0.13f));
        specs.add(new ElementSpec(KEY_B, VirtualControllerElement.EID_B, "B", 0.13f, 0.13f));
        specs.add(new ElementSpec(KEY_X, VirtualControllerElement.EID_X, "X", 0.13f, 0.13f));
        specs.add(new ElementSpec(KEY_Y, VirtualControllerElement.EID_Y, "Y", 0.13f, 0.13f));
        specs.add(new ElementSpec(KEY_LS, VirtualControllerElement.EID_LS, "LS", 0.30f, 0.30f));
        specs.add(new ElementSpec(KEY_RS, VirtualControllerElement.EID_RS, "RS", 0.30f, 0.30f));
        specs.add(new ElementSpec(KEY_L1, VirtualControllerElement.EID_LB, "LB", 0.16f, 0.11f));
        specs.add(new ElementSpec(KEY_R1, VirtualControllerElement.EID_RB, "RB", 0.16f, 0.11f));
        specs.add(new ElementSpec(KEY_L2, VirtualControllerElement.EID_LT, "LT", 0.16f, 0.11f));
        specs.add(new ElementSpec(KEY_R2, VirtualControllerElement.EID_RT, "RT", 0.16f, 0.11f));
        specs.add(new ElementSpec(KEY_L3, VirtualControllerElement.EID_LSB, "L3", 0.15f, 0.105f));
        specs.add(new ElementSpec(KEY_R3, VirtualControllerElement.EID_RSB, "R3", 0.15f, 0.105f));
        specs.add(new ElementSpec(KEY_START, VirtualControllerElement.EID_START, "START", 0.15f, 0.085f));
        specs.add(new ElementSpec(KEY_SELECT, VirtualControllerElement.EID_BACK, "BACK", 0.15f, 0.085f));
        specs.add(new ElementSpec(KEY_GUIDE, VirtualControllerElement.EID_GDB, "GUIDE", 0.15f, 0.085f));

        ELEMENT_SPECS = Collections.unmodifiableList(specs);
        Map<String, ElementSpec> byKey = new HashMap<>();
        Map<Integer, ElementSpec> byEid = new HashMap<>();
        for (ElementSpec spec : specs) {
            byKey.put(spec.key, spec);
            byEid.put(spec.elementId, spec);
        }
        SPEC_BY_KEY = Collections.unmodifiableMap(byKey);
        SPEC_BY_EID = Collections.unmodifiableMap(byEid);
    }

    private VirtualGamepadLayoutStore() {}

    public static List<ElementSpec> getAllSpecs() {
        return ELEMENT_SPECS;
    }

    public static ElementSpec getSpec(String key) {
        return SPEC_BY_KEY.get(key);
    }

    public static ElementSpec getSpecByElementId(int elementId) {
        return SPEC_BY_EID.get(elementId);
    }

    public static String keyForElementId(int elementId) {
        ElementSpec spec = SPEC_BY_EID.get(elementId);
        return spec != null ? spec.key : ("el_" + elementId);
    }

    public static String displayNameForKey(String key) {
        ElementSpec spec = SPEC_BY_KEY.get(key);
        return spec != null ? spec.displayName : (key != null ? key.toUpperCase() : "");
    }

    // ---- Bounds resolution & clamping ----

    /**
     * Computes the reference base unit for control sizing from safeArea.
     * In Landscape, returns min(safeW, safeH) == safeH.
     * In Portrait, caps min(safeW, safeH) at 0.52 * safeH so wide 3:4 tablets and
     * 4:5 foldables keep ergonomic phone-like proportions without vertical overlaps.
     */
    public static float computeBaseUnit(SafeArea safeArea) {
        float minDim = safeArea.minDim();
        if (safeArea.isPortrait()) {
            return Math.min(minDim, safeArea.height() * 0.52f);
        }
        return minDim;
    }

    /**
     * Resolves a normalized element layout into safe-area-clamped pixel bounds.
     * Base dimensions are derived from computeBaseUnit(safeArea) so elements never blow up
     * or shift off-screen when switching between Landscape and Portrait.
     */
    public static PixelRect resolveElementBounds(
            SafeArea safeArea,
            ElementSpec spec,
            VirtualGamepadElementLayout layout) {
        float scale = VirtualGamepadElementLayout.clampScale(layout != null ? layout.scale : 1.0f);
        float baseUnit = computeBaseUnit(safeArea);
        float rawW = baseUnit * spec.baseWidthFactor * scale;
        float rawH = baseUnit * spec.baseHeightFactor * scale;

        float width = Math.min(rawW, safeArea.width());
        float height = Math.min(rawH, safeArea.height());
        width = Math.max(Math.min(MIN_ELEMENT_PX, safeArea.width()), width);
        height = Math.max(Math.min(MIN_ELEMENT_PX, safeArea.height()), height);

        float normCx = VirtualGamepadElementLayout.clampCoord(layout != null ? layout.cx : 0.5f);
        float normCy = VirtualGamepadElementLayout.clampCoord(layout != null ? layout.cy : 0.5f);

        float centerX = safeArea.left + normCx * safeArea.width();
        float centerY = safeArea.top + normCy * safeArea.height();

        float minCenterX = safeArea.left + width * 0.5f;
        float maxCenterX = safeArea.right - width * 0.5f;
        float minCenterY = safeArea.top + height * 0.5f;
        float maxCenterY = safeArea.bottom - height * 0.5f;

        if (minCenterX <= maxCenterX) {
            centerX = Math.max(minCenterX, Math.min(maxCenterX, centerX));
        } else {
            centerX = (safeArea.left + safeArea.right) * 0.5f;
        }
        if (minCenterY <= maxCenterY) {
            centerY = Math.max(minCenterY, Math.min(maxCenterY, centerY));
        } else {
            centerY = (safeArea.top + safeArea.bottom) * 0.5f;
        }

        int w = Math.max(1, Math.round(width));
        int h = Math.max(1, Math.round(height));
        int left = Math.round(centerX - w * 0.5f);
        int top = Math.round(centerY - h * 0.5f);

        int safeLeftInt = (int) Math.ceil(safeArea.left);
        int safeTopInt = (int) Math.ceil(safeArea.top);
        int safeRightInt = (int) Math.floor(safeArea.right);
        int safeBottomInt = (int) Math.floor(safeArea.bottom);

        if (safeRightInt > safeLeftInt) {
            w = Math.min(w, safeRightInt - safeLeftInt);
            left = Math.max(safeLeftInt, Math.min(safeRightInt - w, left));
        }
        if (safeBottomInt > safeTopInt) {
            h = Math.min(h, safeBottomInt - safeTopInt);
            top = Math.max(safeTopInt, Math.min(safeBottomInt - h, top));
        }

        return new PixelRect(left, top, w, h);
    }

    /**
     * Converts a pixel center (clamped so the element stays completely inside safeArea)
     * back to normalized safe-area coordinates [cx, cy] in [0.0, 1.0].
     */
    public static float[] pixelCenterToNormalized(
            SafeArea safeArea,
            ElementSpec spec,
            float scale,
            float centerX,
            float centerY) {
        float clampedScale = VirtualGamepadElementLayout.clampScale(scale);
        float baseUnit = computeBaseUnit(safeArea);
        float width = Math.max(Math.min(MIN_ELEMENT_PX, safeArea.width()),
                Math.min(baseUnit * spec.baseWidthFactor * clampedScale, safeArea.width()));
        float height = Math.max(Math.min(MIN_ELEMENT_PX, safeArea.height()),
                Math.min(baseUnit * spec.baseHeightFactor * clampedScale, safeArea.height()));

        float safeCenterX = (Float.isNaN(centerX) || Float.isInfinite(centerX))
                ? (safeArea.left + safeArea.right) * 0.5f
                : centerX;
        float safeCenterY = (Float.isNaN(centerY) || Float.isInfinite(centerY))
                ? (safeArea.top + safeArea.bottom) * 0.5f
                : centerY;

        float minCenterX = safeArea.left + width * 0.5f;
        float maxCenterX = safeArea.right - width * 0.5f;
        float minCenterY = safeArea.top + height * 0.5f;
        float maxCenterY = safeArea.bottom - height * 0.5f;

        float clampedCx = minCenterX <= maxCenterX
                ? Math.max(minCenterX, Math.min(maxCenterX, safeCenterX))
                : (safeArea.left + safeArea.right) * 0.5f;
        float clampedCy = minCenterY <= maxCenterY
                ? Math.max(minCenterY, Math.min(maxCenterY, safeCenterY))
                : (safeArea.top + safeArea.bottom) * 0.5f;

        float normX = VirtualGamepadElementLayout.clampCoord((clampedCx - safeArea.left) / safeArea.width());
        float normY = VirtualGamepadElementLayout.clampCoord((clampedCy - safeArea.top) / safeArea.height());
        return new float[]{normX, normY};
    }

    /**
     * Builds VirtualControllerZoneHelper.ElementBounds ONLY for visible elements in a profile,
     * guaranteeing hidden elements are completely excluded from deadzones.
     */
    public static List<VirtualControllerZoneHelper.ElementBounds> buildVisibleElementBounds(
            VirtualGamepadLayoutProfile profile,
            SafeArea safeArea) {
        if (profile == null || safeArea == null) {
            return Collections.emptyList();
        }
        List<VirtualControllerZoneHelper.ElementBounds> result = new ArrayList<>();
        for (ElementSpec spec : ELEMENT_SPECS) {
            VirtualGamepadElementLayout elem = profile.get(spec.key);
            if (elem == null || !elem.visible) {
                continue;
            }
            PixelRect rect = resolveElementBounds(safeArea, spec, elem);
            result.add(new VirtualControllerZoneHelper.ElementBounds(
                    spec.elementId, rect.left, rect.top, rect.right(), rect.bottom()));
        }
        return result;
    }

    // ---- Built-in presets ----

    public static VirtualGamepadLayoutDocument createDefaultDocument(
            float globalOpacity,
            boolean onlyL3R3,
            boolean showGuideButton) {
        String initialPreset = onlyL3R3 ? PRESET_MINIMAL : PRESET_DEFAULT;
        VirtualGamepadLayoutProfile landscape = createPresetProfile(initialPreset, false, showGuideButton);
        VirtualGamepadLayoutProfile portrait = createPresetProfile(initialPreset, true, showGuideButton);
        return new VirtualGamepadLayoutDocument(globalOpacity, landscape, portrait);
    }

    public static VirtualGamepadLayoutProfile createPresetProfile(
            String presetId,
            boolean isPortrait,
            boolean showGuideButton) {
        if (PRESET_COMPACT.equals(presetId)) {
            return isPortrait ? createCompactPortrait(showGuideButton) : createCompactLandscape(showGuideButton);
        }
        if (PRESET_FPS.equals(presetId)) {
            return isPortrait ? createFpsPortrait(showGuideButton) : createFpsLandscape(showGuideButton);
        }
        if (PRESET_MINIMAL.equals(presetId)) {
            return isPortrait ? createMinimalPortrait(showGuideButton) : createMinimalLandscape(showGuideButton);
        }
        return isPortrait ? createDefaultPortrait(showGuideButton) : createDefaultLandscape(showGuideButton);
    }

    private static VirtualGamepadLayoutProfile createDefaultLandscape(boolean showGuide) {
        VirtualGamepadLayoutProfile p = new VirtualGamepadLayoutProfile(PRESET_DEFAULT);
        p.put(KEY_L2, new VirtualGamepadElementLayout(0.08f, 0.12f, 1.0f, null, true));
        p.put(KEY_L1, new VirtualGamepadElementLayout(0.22f, 0.12f, 1.0f, null, true));
        p.put(KEY_R1, new VirtualGamepadElementLayout(0.78f, 0.12f, 1.0f, null, true));
        p.put(KEY_R2, new VirtualGamepadElementLayout(0.92f, 0.12f, 1.0f, null, true));

        p.put(KEY_LS, new VirtualGamepadElementLayout(0.14f, 0.42f, 1.0f, null, true));
        p.put(KEY_DPAD, new VirtualGamepadElementLayout(0.15f, 0.78f, 1.0f, null, true));

        p.put(KEY_Y, new VirtualGamepadElementLayout(0.85f, 0.285f, 1.0f, null, true));
        p.put(KEY_X, new VirtualGamepadElementLayout(0.75f, 0.405f, 1.0f, null, true));
        p.put(KEY_B, new VirtualGamepadElementLayout(0.95f, 0.405f, 1.0f, null, true));
        p.put(KEY_A, new VirtualGamepadElementLayout(0.85f, 0.525f, 1.0f, null, true));

        p.put(KEY_RS, new VirtualGamepadElementLayout(0.83f, 0.79f, 1.0f, null, true));

        p.put(KEY_SELECT, new VirtualGamepadElementLayout(0.38f, 0.91f, 1.0f, null, true));
        p.put(KEY_GUIDE, new VirtualGamepadElementLayout(0.50f, 0.91f, 1.0f, null, showGuide));
        p.put(KEY_START, new VirtualGamepadElementLayout(0.62f, 0.91f, 1.0f, null, true));

        p.put(KEY_L3, new VirtualGamepadElementLayout(0.30f, 0.77f, 0.90f, null, false));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.70f, 0.77f, 0.90f, null, false));
        return p;
    }

    private static VirtualGamepadLayoutProfile createDefaultPortrait(boolean showGuide) {
        VirtualGamepadLayoutProfile p = new VirtualGamepadLayoutProfile(PRESET_DEFAULT);
        // Controls sit cleanly in the lower half below the portrait video area
        p.put(KEY_L2, new VirtualGamepadElementLayout(0.12f, 0.53f, 0.85f, null, true));
        p.put(KEY_L1, new VirtualGamepadElementLayout(0.30f, 0.53f, 0.85f, null, true));
        p.put(KEY_R1, new VirtualGamepadElementLayout(0.70f, 0.53f, 0.85f, null, true));
        p.put(KEY_R2, new VirtualGamepadElementLayout(0.88f, 0.53f, 0.85f, null, true));

        p.put(KEY_DPAD, new VirtualGamepadElementLayout(0.21f, 0.665f, 0.85f, null, true));

        p.put(KEY_Y, new VirtualGamepadElementLayout(0.78f, 0.605f, 0.85f, null, true));
        p.put(KEY_X, new VirtualGamepadElementLayout(0.66f, 0.665f, 0.85f, null, true));
        p.put(KEY_B, new VirtualGamepadElementLayout(0.90f, 0.665f, 0.85f, null, true));
        p.put(KEY_A, new VirtualGamepadElementLayout(0.78f, 0.725f, 0.85f, null, true));

        p.put(KEY_LS, new VirtualGamepadElementLayout(0.24f, 0.835f, 0.82f, null, true));
        p.put(KEY_RS, new VirtualGamepadElementLayout(0.76f, 0.835f, 0.82f, null, true));

        p.put(KEY_SELECT, new VirtualGamepadElementLayout(0.35f, 0.95f, 0.80f, null, true));
        p.put(KEY_GUIDE, new VirtualGamepadElementLayout(0.50f, 0.95f, 0.80f, null, showGuide));
        p.put(KEY_START, new VirtualGamepadElementLayout(0.65f, 0.95f, 0.80f, null, true));

        p.put(KEY_L3, new VirtualGamepadElementLayout(0.14f, 0.95f, 0.80f, null, false));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.86f, 0.95f, 0.80f, null, false));
        return p;
    }

    private static VirtualGamepadLayoutProfile createCompactLandscape(boolean showGuide) {
        VirtualGamepadLayoutProfile p = new VirtualGamepadLayoutProfile(PRESET_COMPACT);
        p.put(KEY_L2, new VirtualGamepadElementLayout(0.07f, 0.13f, 0.80f, null, true));
        p.put(KEY_L1, new VirtualGamepadElementLayout(0.19f, 0.13f, 0.80f, null, true));
        p.put(KEY_R1, new VirtualGamepadElementLayout(0.81f, 0.13f, 0.80f, null, true));
        p.put(KEY_R2, new VirtualGamepadElementLayout(0.93f, 0.13f, 0.80f, null, true));

        p.put(KEY_LS, new VirtualGamepadElementLayout(0.11f, 0.45f, 0.80f, null, true));
        p.put(KEY_DPAD, new VirtualGamepadElementLayout(0.12f, 0.80f, 0.80f, null, true));

        p.put(KEY_Y, new VirtualGamepadElementLayout(0.87f, 0.33f, 0.80f, null, true));
        p.put(KEY_X, new VirtualGamepadElementLayout(0.78f, 0.435f, 0.80f, null, true));
        p.put(KEY_B, new VirtualGamepadElementLayout(0.955f, 0.435f, 0.80f, null, true));
        p.put(KEY_A, new VirtualGamepadElementLayout(0.87f, 0.54f, 0.80f, null, true));

        p.put(KEY_RS, new VirtualGamepadElementLayout(0.85f, 0.80f, 0.80f, null, true));

        p.put(KEY_SELECT, new VirtualGamepadElementLayout(0.40f, 0.93f, 0.78f, null, true));
        p.put(KEY_GUIDE, new VirtualGamepadElementLayout(0.50f, 0.93f, 0.78f, null, showGuide));
        p.put(KEY_START, new VirtualGamepadElementLayout(0.60f, 0.93f, 0.78f, null, true));

        p.put(KEY_L3, new VirtualGamepadElementLayout(0.25f, 0.92f, 0.75f, null, false));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.75f, 0.92f, 0.75f, null, false));
        return p;
    }

    private static VirtualGamepadLayoutProfile createCompactPortrait(boolean showGuide) {
        VirtualGamepadLayoutProfile p = new VirtualGamepadLayoutProfile(PRESET_COMPACT);
        p.put(KEY_L2, new VirtualGamepadElementLayout(0.11f, 0.60f, 0.72f, null, true));
        p.put(KEY_L1, new VirtualGamepadElementLayout(0.27f, 0.60f, 0.72f, null, true));
        p.put(KEY_R1, new VirtualGamepadElementLayout(0.73f, 0.60f, 0.72f, null, true));
        p.put(KEY_R2, new VirtualGamepadElementLayout(0.89f, 0.60f, 0.72f, null, true));

        p.put(KEY_DPAD, new VirtualGamepadElementLayout(0.19f, 0.71f, 0.72f, null, true));

        p.put(KEY_Y, new VirtualGamepadElementLayout(0.80f, 0.66f, 0.72f, null, true));
        p.put(KEY_X, new VirtualGamepadElementLayout(0.70f, 0.71f, 0.72f, null, true));
        p.put(KEY_B, new VirtualGamepadElementLayout(0.90f, 0.71f, 0.72f, null, true));
        p.put(KEY_A, new VirtualGamepadElementLayout(0.80f, 0.76f, 0.72f, null, true));

        p.put(KEY_LS, new VirtualGamepadElementLayout(0.22f, 0.86f, 0.72f, null, true));
        p.put(KEY_RS, new VirtualGamepadElementLayout(0.78f, 0.86f, 0.72f, null, true));

        p.put(KEY_SELECT, new VirtualGamepadElementLayout(0.36f, 0.96f, 0.70f, null, true));
        p.put(KEY_GUIDE, new VirtualGamepadElementLayout(0.50f, 0.96f, 0.70f, null, showGuide));
        p.put(KEY_START, new VirtualGamepadElementLayout(0.64f, 0.96f, 0.70f, null, true));

        p.put(KEY_L3, new VirtualGamepadElementLayout(0.14f, 0.96f, 0.70f, null, false));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.86f, 0.96f, 0.70f, null, false));
        return p;
    }

    private static VirtualGamepadLayoutProfile createFpsLandscape(boolean showGuide) {
        VirtualGamepadLayoutProfile p = new VirtualGamepadLayoutProfile(PRESET_FPS);
        // Prominent triggers/bumpers and large sticks with L3/R3 accessible and zero overlaps across 4:3..21:9
        p.put(KEY_L2, new VirtualGamepadElementLayout(0.09f, 0.10f, 1.05f, null, true));
        p.put(KEY_L1, new VirtualGamepadElementLayout(0.24f, 0.10f, 1.00f, null, true));
        p.put(KEY_R1, new VirtualGamepadElementLayout(0.76f, 0.10f, 1.00f, null, true));
        p.put(KEY_R2, new VirtualGamepadElementLayout(0.91f, 0.10f, 1.05f, null, true));

        p.put(KEY_LS, new VirtualGamepadElementLayout(0.14f, 0.48f, 1.12f, null, true));
        p.put(KEY_RS, new VirtualGamepadElementLayout(0.84f, 0.73f, 1.12f, null, true));

        p.put(KEY_DPAD, new VirtualGamepadElementLayout(0.32f, 0.83f, 0.78f, null, true));

        p.put(KEY_Y, new VirtualGamepadElementLayout(0.85f, 0.24f, 0.90f, null, true));
        p.put(KEY_X, new VirtualGamepadElementLayout(0.76f, 0.35f, 0.90f, null, true));
        p.put(KEY_B, new VirtualGamepadElementLayout(0.94f, 0.35f, 0.90f, null, true));
        p.put(KEY_A, new VirtualGamepadElementLayout(0.85f, 0.46f, 0.90f, null, true));

        p.put(KEY_L3, new VirtualGamepadElementLayout(0.10f, 0.86f, 0.90f, null, true));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.63f, 0.85f, 0.90f, null, true));

        p.put(KEY_SELECT, new VirtualGamepadElementLayout(0.39f, 0.09f, 0.80f, null, true));
        p.put(KEY_GUIDE, new VirtualGamepadElementLayout(0.50f, 0.09f, 0.80f, null, showGuide));
        p.put(KEY_START, new VirtualGamepadElementLayout(0.61f, 0.09f, 0.80f, null, true));
        return p;
    }

    private static VirtualGamepadLayoutProfile createFpsPortrait(boolean showGuide) {
        VirtualGamepadLayoutProfile p = new VirtualGamepadLayoutProfile(PRESET_FPS);
        p.put(KEY_L2, new VirtualGamepadElementLayout(0.12f, 0.52f, 0.88f, null, true));
        p.put(KEY_L1, new VirtualGamepadElementLayout(0.31f, 0.52f, 0.88f, null, true));
        p.put(KEY_R1, new VirtualGamepadElementLayout(0.69f, 0.52f, 0.88f, null, true));
        p.put(KEY_R2, new VirtualGamepadElementLayout(0.88f, 0.52f, 0.88f, null, true));

        p.put(KEY_LS, new VirtualGamepadElementLayout(0.21f, 0.65f, 0.90f, null, true));
        p.put(KEY_RS, new VirtualGamepadElementLayout(0.79f, 0.65f, 0.90f, null, true));

        p.put(KEY_L3, new VirtualGamepadElementLayout(0.425f, 0.67f, 0.76f, null, true));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.575f, 0.67f, 0.76f, null, true));

        p.put(KEY_DPAD, new VirtualGamepadElementLayout(0.20f, 0.825f, 0.72f, null, true));

        p.put(KEY_Y, new VirtualGamepadElementLayout(0.79f, 0.775f, 0.74f, null, true));
        p.put(KEY_X, new VirtualGamepadElementLayout(0.685f, 0.825f, 0.74f, null, true));
        p.put(KEY_B, new VirtualGamepadElementLayout(0.895f, 0.825f, 0.74f, null, true));
        p.put(KEY_A, new VirtualGamepadElementLayout(0.79f, 0.875f, 0.74f, null, true));

        p.put(KEY_SELECT, new VirtualGamepadElementLayout(0.35f, 0.955f, 0.72f, null, true));
        p.put(KEY_GUIDE, new VirtualGamepadElementLayout(0.50f, 0.955f, 0.72f, null, showGuide));
        p.put(KEY_START, new VirtualGamepadElementLayout(0.65f, 0.955f, 0.72f, null, true));
        return p;
    }

    private static VirtualGamepadLayoutProfile createMinimalLandscape(boolean showGuide) {
        VirtualGamepadLayoutProfile p = createDefaultLandscape(showGuide);
        p.presetId = PRESET_MINIMAL;
        for (String key : CANONICAL_KEYS) {
            VirtualGamepadElementLayout elem = p.get(key);
            if (elem != null) {
                elem.visible = false;
            }
        }
        p.put(KEY_L3, new VirtualGamepadElementLayout(0.10f, 0.86f, 1.0f, null, true));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.90f, 0.86f, 1.0f, null, true));
        VirtualGamepadElementLayout guide = p.get(KEY_GUIDE);
        if (guide != null) {
            guide.visible = showGuide;
        }
        return p;
    }

    private static VirtualGamepadLayoutProfile createMinimalPortrait(boolean showGuide) {
        VirtualGamepadLayoutProfile p = createDefaultPortrait(showGuide);
        p.presetId = PRESET_MINIMAL;
        for (String key : CANONICAL_KEYS) {
            VirtualGamepadElementLayout elem = p.get(key);
            if (elem != null) {
                elem.visible = false;
            }
        }
        p.put(KEY_L3, new VirtualGamepadElementLayout(0.16f, 0.88f, 0.90f, null, true));
        p.put(KEY_R3, new VirtualGamepadElementLayout(0.84f, 0.88f, 0.90f, null, true));
        VirtualGamepadElementLayout guide = p.get(KEY_GUIDE);
        if (guide != null) {
            guide.visible = showGuide;
        }
        return p;
    }

    // ---- Legacy "OSC" migration (pure Java core + Android SharedPreferences adapter) ----

    /**
     * Migrates raw pixel entries from legacy SharedPreferences("OSC") into targetDoc.landscape,
     * clamping every migrated coordinate and scale safely within bounds.
     *
     * @return true if at least one valid legacy entry was migrated.
     */
    public static boolean migrateLegacyOscEntries(
            Map<String, ?> legacyEntries,
            float referenceLandscapeWidth,
            float referenceLandscapeHeight,
            VirtualGamepadLayoutDocument targetDoc) {
        if (legacyEntries == null || legacyEntries.isEmpty() || targetDoc == null) {
            return false;
        }
        float refW = Math.max(1f, Math.max(referenceLandscapeWidth, referenceLandscapeHeight));
        float refH = Math.max(1f, Math.min(referenceLandscapeWidth, referenceLandscapeHeight));
        SafeArea refSafe = new SafeArea(0f, 0f, refW, refH);

        boolean migratedAny = false;
        for (Map.Entry<String, ?> entry : legacyEntries.entrySet()) {
            if (entry.getKey() == null || !(entry.getValue() instanceof String)) {
                continue;
            }
            int elementId;
            try {
                elementId = Integer.parseInt(entry.getKey().trim());
            } catch (NumberFormatException e) {
                continue;
            }
            ElementSpec spec = getSpecByElementId(elementId);
            if (spec == null) {
                continue;
            }
            try {
                JSONObject json = new JSONObject((String) entry.getValue());
                if (!json.has("LEFT") || !json.has("TOP") || !json.has("WIDTH") || !json.has("HEIGHT")) {
                    continue;
                }
                int left = json.getInt("LEFT");
                int top = json.getInt("TOP");
                int width = json.getInt("WIDTH");
                int height = json.getInt("HEIGHT");
                if (width <= 0 || height <= 0) {
                    continue;
                }

                float baseW = Math.max(1f, refH * spec.baseWidthFactor);
                float baseH = Math.max(1f, refH * spec.baseHeightFactor);
                float estScale = VirtualGamepadElementLayout.clampScale(
                        0.5f * ((width / baseW) + (height / baseH)));

                float rawCenterX = left + width * 0.5f;
                float rawCenterY = top + height * 0.5f;
                float[] norm = pixelCenterToNormalized(refSafe, spec, estScale, rawCenterX, rawCenterY);

                VirtualGamepadElementLayout existing = targetDoc.landscape.get(spec.key);
                boolean visible = existing == null || existing.visible;
                if (spec.key.equals(KEY_L3) || spec.key.equals(KEY_R3) || spec.key.equals(KEY_GUIDE)) {
                    visible = true;
                }
                targetDoc.landscape.put(spec.key, new VirtualGamepadElementLayout(
                        norm[0], norm[1], estScale, null, visible));
                migratedAny = true;
            } catch (JSONException ignored) {
                // Skip corrupt legacy entry safely
            }
        }

        if (migratedAny) {
            targetDoc.landscape.presetId = PRESET_CUSTOM;
        }
        return migratedAny;
    }

    // ---- Android SharedPreferences persistence ----

    public static VirtualGamepadLayoutDocument load(Context context) {
        PreferenceConfiguration config = PreferenceConfiguration.readPreferences(context);
        float prefGlobalOpacity = VirtualGamepadElementLayout.clampOpacity(config.oscOpacity / 100.0f);
        SharedPreferences prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE);

        String savedJson = prefs.getString(KEY_LAYOUT_V1, null);
        if (savedJson != null) {
            VirtualGamepadLayoutDocument doc = VirtualGamepadLayoutDocument.fromJsonString(
                    savedJson, prefGlobalOpacity, config.showGuideButton);

            // Keep globalOpacity synced if the user adjusted seekbar_osc_opacity in Settings
            int lastSyncedPercent = prefs.getInt(KEY_SYNCED_OPACITY, -1);
            if (lastSyncedPercent != -1 && lastSyncedPercent != config.oscOpacity) {
                doc.globalOpacity = prefGlobalOpacity;
                save(context, doc);
            }
            return doc;
        }

        // First run on v1 schema: build defaults and run one-time migration from legacy "OSC"
        VirtualGamepadLayoutDocument doc = createDefaultDocument(
                prefGlobalOpacity, config.onlyL3R3, config.showGuideButton);
        SharedPreferences legacyPrefs = context.getSharedPreferences(
                VirtualControllerConfigurationLoader.OSC_PREFERENCE, Context.MODE_PRIVATE);
        Map<String, ?> legacyEntries = legacyPrefs.getAll();
        if (legacyEntries != null && !legacyEntries.isEmpty()) {
            DisplayMetrics dm = context.getResources().getDisplayMetrics();
            boolean migrated = migrateLegacyOscEntries(
                    legacyEntries, dm.widthPixels, dm.heightPixels, doc);
            if (migrated) {
                LimeLog.info("Migrated legacy OSC layout entries into SideLantern_OSC_Layout v1");
                save(context, doc);
            }
        }
        return doc;
    }

    public static void save(Context context, VirtualGamepadLayoutDocument doc) {
        if (context == null || doc == null) {
            return;
        }
        int opacityPercent = opacityToPercent(doc.globalOpacity);
        try {
            String json = doc.toJsonString();
            context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_LAYOUT_V1, json)
                    .putInt(KEY_SYNCED_OPACITY, opacityPercent)
                    .apply();
            PreferenceConfiguration.saveOscOpacity(context, opacityPercent);
        } catch (JSONException e) {
            LimeLog.warning("Failed to serialize virtual gamepad layout v1: " + e.getMessage());
        }
    }

    public static void clearAll(Context context) {
        if (context == null) {
            return;
        }
        context.getSharedPreferences(VirtualControllerConfigurationLoader.OSC_PREFERENCE, Context.MODE_PRIVATE)
                .edit()
                .clear()
                .apply();
        context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
                .edit()
                .clear()
                .apply();
    }

    public static int opacityToPercent(float opacity) {
        float clamped = VirtualGamepadElementLayout.clampOpacity(opacity);
        return Math.max(15, Math.min(100, Math.round(clamped * 100f)));
    }
}
