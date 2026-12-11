package com.limelight.binding.input.virtual_controller;

import org.json.JSONException;
import org.json.JSONObject;

/**
 * Normalized layout parameters for a single virtual gamepad control within a safe-area profile.
 */
public final class VirtualGamepadElementLayout {
    public static final float MIN_COORD = 0.0f;
    public static final float MAX_COORD = 1.0f;
    public static final float MIN_SCALE = 0.6f;
    public static final float MAX_SCALE = 1.8f;
    public static final float MIN_OPACITY = 0.15f;
    public static final float MAX_OPACITY = 1.0f;

    public float cx;
    public float cy;
    public float scale;
    /** Nullable per-element opacity override in [0.15, 1.0]. Null inherits globalOpacity. */
    public Float opacity;
    public boolean visible;

    public VirtualGamepadElementLayout(float cx, float cy, float scale, Float opacity, boolean visible) {
        this.cx = clampCoord(cx);
        this.cy = clampCoord(cy);
        this.scale = clampScale(scale);
        this.opacity = opacity == null ? null : clampOpacity(opacity);
        this.visible = visible;
    }

    public VirtualGamepadElementLayout copy() {
        return new VirtualGamepadElementLayout(cx, cy, scale, opacity, visible);
    }

    public float effectiveOpacity(float globalOpacity) {
        return opacity != null ? clampOpacity(opacity) : clampOpacity(globalOpacity);
    }

    public JSONObject toJson() throws JSONException {
        JSONObject obj = new JSONObject();
        obj.put("cx", round4(clampCoord(cx)));
        obj.put("cy", round4(clampCoord(cy)));
        obj.put("scale", round4(clampScale(scale)));
        if (opacity == null) {
            obj.put("opacity", JSONObject.NULL);
        } else {
            obj.put("opacity", round4(clampOpacity(opacity)));
        }
        obj.put("visible", visible);
        return obj;
    }

    public static VirtualGamepadElementLayout fromJson(JSONObject obj, VirtualGamepadElementLayout fallback) {
        if (obj == null) {
            return fallback != null ? fallback.copy() : new VirtualGamepadElementLayout(0.5f, 0.5f, 1.0f, null, true);
        }
        float defaultCx = fallback != null ? fallback.cx : 0.5f;
        float defaultCy = fallback != null ? fallback.cy : 0.5f;
        float defaultScale = fallback != null ? fallback.scale : 1.0f;
        Float defaultOpacity = fallback != null ? fallback.opacity : null;
        boolean defaultVisible = fallback == null || fallback.visible;

        float cx = readFiniteFloat(obj, "cx", defaultCx);
        float cy = readFiniteFloat(obj, "cy", defaultCy);
        float scale = readFiniteFloat(obj, "scale", defaultScale);

        Float opacity;
        if (!obj.has("opacity") || obj.isNull("opacity")) {
            opacity = null;
        } else {
            double rawOpacity = obj.optDouble("opacity", Double.NaN);
            if (Double.isNaN(rawOpacity) || Double.isInfinite(rawOpacity)) {
                opacity = defaultOpacity;
            } else {
                opacity = clampOpacity((float) rawOpacity);
            }
        }

        boolean visible = obj.has("visible") ? obj.optBoolean("visible", defaultVisible) : defaultVisible;
        return new VirtualGamepadElementLayout(cx, cy, scale, opacity, visible);
    }

    public static float clampCoord(float value) {
        if (Float.isNaN(value) || Float.isInfinite(value)) {
            return 0.5f;
        }
        return Math.max(MIN_COORD, Math.min(MAX_COORD, value));
    }

    public static float clampScale(float value) {
        if (Float.isNaN(value) || Float.isInfinite(value)) {
            return 1.0f;
        }
        return Math.max(MIN_SCALE, Math.min(MAX_SCALE, value));
    }

    public static float clampOpacity(float value) {
        if (Float.isNaN(value) || Float.isInfinite(value)) {
            return 0.9f;
        }
        return Math.max(MIN_OPACITY, Math.min(MAX_OPACITY, value));
    }

    private static float readFiniteFloat(JSONObject obj, String key, float fallback) {
        if (!obj.has(key) || obj.isNull(key)) {
            return fallback;
        }
        double val = obj.optDouble(key, Double.NaN);
        if (Double.isNaN(val) || Double.isInfinite(val)) {
            return fallback;
        }
        return (float) val;
    }

    private static double round4(float value) {
        return Math.round(value * 10000.0d) / 10000.0d;
    }
}
