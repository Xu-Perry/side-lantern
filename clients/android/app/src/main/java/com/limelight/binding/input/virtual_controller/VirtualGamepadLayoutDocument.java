package com.limelight.binding.input.virtual_controller;

import org.json.JSONException;
import org.json.JSONObject;

/**
 * Cross-platform unified v1 schema document storing global opacity and separate
 * landscape and portrait virtual gamepad layout profiles.
 */
public final class VirtualGamepadLayoutDocument {
    public static final int SCHEMA_VERSION = 1;

    public int version = SCHEMA_VERSION;
    public float globalOpacity;
    public VirtualGamepadLayoutProfile landscape;
    public VirtualGamepadLayoutProfile portrait;

    public VirtualGamepadLayoutDocument(
            float globalOpacity,
            VirtualGamepadLayoutProfile landscape,
            VirtualGamepadLayoutProfile portrait) {
        this.globalOpacity = VirtualGamepadElementLayout.clampOpacity(globalOpacity);
        this.landscape = landscape != null
                ? landscape
                : VirtualGamepadLayoutStore.createPresetProfile(VirtualGamepadLayoutStore.PRESET_DEFAULT, false, false);
        this.portrait = portrait != null
                ? portrait
                : VirtualGamepadLayoutStore.createPresetProfile(VirtualGamepadLayoutStore.PRESET_DEFAULT, true, false);
    }

    public VirtualGamepadLayoutProfile getProfile(boolean isPortrait) {
        return isPortrait ? portrait : landscape;
    }

    public void setProfile(boolean isPortrait, VirtualGamepadLayoutProfile profile) {
        if (profile == null) {
            return;
        }
        if (isPortrait) {
            portrait = profile;
        } else {
            landscape = profile;
        }
    }

    public VirtualGamepadLayoutDocument copy() {
        return new VirtualGamepadLayoutDocument(
                globalOpacity,
                landscape.copy(),
                portrait.copy());
    }

    public String toJsonString() throws JSONException {
        return toJson().toString();
    }

    public JSONObject toJson() throws JSONException {
        JSONObject root = new JSONObject();
        root.put("version", SCHEMA_VERSION);
        root.put("globalOpacity", Math.round(VirtualGamepadElementLayout.clampOpacity(globalOpacity) * 10000.0d) / 10000.0d);

        JSONObject profiles = new JSONObject();
        profiles.put("landscape", landscape.toJson());
        profiles.put("portrait", portrait.toJson());
        root.put("profiles", profiles);
        return root;
    }

    /**
     * Parses a v1 JSON layout string, falling back cleanly to defaults if the payload is
     * null, empty, malformed, or an unsupported schema version.
     */
    public static VirtualGamepadLayoutDocument fromJsonString(
            String json,
            float defaultGlobalOpacity,
            boolean showGuideByDefault) {
        VirtualGamepadLayoutDocument fallback = VirtualGamepadLayoutStore.createDefaultDocument(
                defaultGlobalOpacity, false, showGuideByDefault);
        if (json == null || json.trim().isEmpty()) {
            return fallback;
        }
        try {
            JSONObject root = new JSONObject(json);
            int version = root.optInt("version", -1);
            if (version != SCHEMA_VERSION) {
                return fallback;
            }
            double rawGlobal = root.optDouble("globalOpacity", Double.NaN);
            float parsedGlobalOpacity = (!Double.isNaN(rawGlobal) && !Double.isInfinite(rawGlobal))
                    ? VirtualGamepadElementLayout.clampOpacity((float) rawGlobal)
                    : fallback.globalOpacity;

            JSONObject profilesObj = root.optJSONObject("profiles");
            if (profilesObj == null) {
                return new VirtualGamepadLayoutDocument(
                        parsedGlobalOpacity, fallback.landscape, fallback.portrait);
            }

            VirtualGamepadLayoutProfile parsedLandscape = VirtualGamepadLayoutProfile.fromJson(
                    profilesObj.optJSONObject("landscape"), fallback.landscape);
            VirtualGamepadLayoutProfile parsedPortrait = VirtualGamepadLayoutProfile.fromJson(
                    profilesObj.optJSONObject("portrait"), fallback.portrait);

            return new VirtualGamepadLayoutDocument(parsedGlobalOpacity, parsedLandscape, parsedPortrait);
        } catch (JSONException e) {
            return fallback;
        }
    }
}
