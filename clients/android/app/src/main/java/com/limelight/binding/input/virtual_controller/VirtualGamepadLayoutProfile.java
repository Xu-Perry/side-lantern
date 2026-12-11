package com.limelight.binding.input.virtual_controller;

import org.json.JSONException;
import org.json.JSONObject;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Orientation-specific virtual gamepad layout profile holding normalized coordinates,
 * scale, opacity override, and visibility for every canonical control element.
 */
public final class VirtualGamepadLayoutProfile {
    public String presetId;
    private final LinkedHashMap<String, VirtualGamepadElementLayout> elements = new LinkedHashMap<>();

    public VirtualGamepadLayoutProfile(String presetId) {
        this.presetId = presetId != null ? presetId : VirtualGamepadLayoutStore.PRESET_DEFAULT;
    }

    public VirtualGamepadElementLayout get(String key) {
        return elements.get(key);
    }

    public void put(String key, VirtualGamepadElementLayout layout) {
        if (key != null && layout != null) {
            elements.put(key, layout);
        }
    }

    public Map<String, VirtualGamepadElementLayout> getElements() {
        return Collections.unmodifiableMap(elements);
    }

    public VirtualGamepadLayoutProfile copy() {
        VirtualGamepadLayoutProfile clone = new VirtualGamepadLayoutProfile(presetId);
        for (Map.Entry<String, VirtualGamepadElementLayout> entry : elements.entrySet()) {
            clone.put(entry.getKey(), entry.getValue().copy());
        }
        return clone;
    }

    public JSONObject toJson() throws JSONException {
        JSONObject root = new JSONObject();
        root.put("preset", presetId != null ? presetId : VirtualGamepadLayoutStore.PRESET_CUSTOM);
        JSONObject elemsObj = new JSONObject();
        for (Map.Entry<String, VirtualGamepadElementLayout> entry : elements.entrySet()) {
            elemsObj.put(entry.getKey(), entry.getValue().toJson());
        }
        root.put("elements", elemsObj);
        return root;
    }

    public static VirtualGamepadLayoutProfile fromJson(
            JSONObject obj,
            VirtualGamepadLayoutProfile fallbackProfile) {
        VirtualGamepadLayoutProfile base = fallbackProfile != null
                ? fallbackProfile.copy()
                : new VirtualGamepadLayoutProfile(VirtualGamepadLayoutStore.PRESET_DEFAULT);
        if (obj == null) {
            return base;
        }
        if (!obj.isNull("preset")) {
            String parsedPreset = obj.optString("preset", base.presetId);
            if (parsedPreset != null && !parsedPreset.isEmpty()) {
                base.presetId = parsedPreset;
            }
        }
        JSONObject elemsObj = obj.optJSONObject("elements");
        if (elemsObj == null) {
            return base;
        }
        for (String key : VirtualGamepadLayoutStore.CANONICAL_KEYS) {
            VirtualGamepadElementLayout fallbackElem = base.get(key);
            JSONObject elemJson = elemsObj.optJSONObject(key);
            if (elemJson != null) {
                base.put(key, VirtualGamepadElementLayout.fromJson(elemJson, fallbackElem));
            }
        }
        return base;
    }
}
