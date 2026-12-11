package com.limelight;

import android.content.SharedPreferences;

import com.limelight.preferences.PreferenceConfiguration;
import com.limelight.utils.NetHelper;

import org.junit.Test;

import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class DualBitrateAndRouteTest {

    @Test
    public void remoteBitrateDefaultsToMinOfLanAnd15MbpsClamped() {
        assertEquals(15000, PreferenceConfiguration.getDefaultRemoteBitrate(20000));
        assertEquals(15000, PreferenceConfiguration.getDefaultRemoteBitrate(80000));
        assertEquals(10000, PreferenceConfiguration.getDefaultRemoteBitrate(10000));
        assertEquals(500, PreferenceConfiguration.getDefaultRemoteBitrate(200));
        assertEquals(15000, PreferenceConfiguration.getDefaultRemoteBitrate(0));
        assertEquals(15000, PreferenceConfiguration.getDefaultRemoteBitrate(-1));

        InMemorySharedPreferences prefs = new InMemorySharedPreferences();
        prefs.edit()
                .putString("list_resolution", "1920x1080")
                .putString("list_fps", "60")
                .putInt("seekbar_bitrate_kbps", 40000)
                .apply();
        int lan = PreferenceConfiguration.readLanBitrate(prefs);
        assertEquals(40000, lan);
        assertEquals(15000, PreferenceConfiguration.readRemoteBitrate(prefs, lan));

        // Lower LAN bitrate is preserved as the remote default
        prefs.edit().putInt("seekbar_bitrate_kbps", 8000).apply();
        assertEquals(8000, PreferenceConfiguration.readRemoteBitrate(prefs, 8000));

        // Out-of-bounds stored remote bitrate is clamped
        prefs.edit().putInt("seekbar_remote_bitrate_kbps", 250000).apply();
        assertEquals(PreferenceConfiguration.MAX_BITRATE_KBPS,
                PreferenceConfiguration.readRemoteBitrate(prefs, 40000));
        prefs.edit().putInt("seekbar_remote_bitrate_kbps", 100).apply();
        assertEquals(PreferenceConfiguration.MIN_BITRATE_KBPS,
                PreferenceConfiguration.readRemoteBitrate(prefs, 40000));
    }

    @Test
    public void seedingRemoteBitrateInitializesOnceAndPreservesCustomValue() {
        InMemorySharedPreferences prefs = new InMemorySharedPreferences();
        prefs.edit().putInt("seekbar_bitrate_kbps", 50000).apply();

        assertFalse(prefs.contains("seekbar_remote_bitrate_kbps"));
        int seeded = PreferenceConfiguration.ensureRemoteBitrateSeeded(prefs, 50000);
        assertEquals(15000, seeded);
        assertEquals(15000, prefs.getInt("seekbar_remote_bitrate_kbps", 0));

        // User raises remote bitrate to 25 Mbps -> subsequent opens do NOT overwrite it
        prefs.edit().putInt("seekbar_remote_bitrate_kbps", 25000).apply();
        assertEquals(25000, PreferenceConfiguration.ensureRemoteBitrateSeeded(prefs, 50000));
        assertEquals(25000, prefs.getInt("seekbar_remote_bitrate_kbps", 0));
    }

    @Test
    public void liveVideoSavePersistsOnlyToActiveRouteAndResetClearsBoth() {
        InMemorySharedPreferences prefs = new InMemorySharedPreferences();
        prefs.edit()
                .putInt("seekbar_bitrate_kbps", 60000)
                .putInt("seekbar_remote_bitrate_kbps", 12000)
                .apply();

        // Remote in-stream adjustment must NOT clobber LAN bitrate
        PreferenceConfiguration.saveLiveVideoSettings(prefs, null, null, null, 8000, true);
        assertEquals(60000, prefs.getInt("seekbar_bitrate_kbps", 0));
        assertEquals(8000, prefs.getInt("seekbar_remote_bitrate_kbps", 0));

        // LAN in-stream adjustment must NOT clobber Remote bitrate
        PreferenceConfiguration.saveLiveVideoSettings(prefs, 2560, 1440, 120, 80000, false);
        assertEquals(80000, prefs.getInt("seekbar_bitrate_kbps", 0));
        assertEquals(8000, prefs.getInt("seekbar_remote_bitrate_kbps", 0));
        assertEquals("2560x1440", prefs.getString("list_resolution", ""));
        assertEquals("120", prefs.getString("list_fps", ""));

        // Reset clears both LAN and Remote bitrate keys
        PreferenceConfiguration.resetStreamingSettings(prefs);
        assertFalse(prefs.contains("seekbar_bitrate_kbps"));
        assertFalse(prefs.contains("seekbar_remote_bitrate_kbps"));
        assertFalse(prefs.contains("list_resolution"));
        assertFalse(prefs.contains("list_fps"));
    }

    @Test
    public void classifiesLanVsTailscaleLoopbackCgnatVpnAndWanRoutes() {
        // Direct LAN addresses -> LAN (false)
        assertFalse(NetHelper.isRemoteRoute("192.168.1.50", false, false, false, false));
        assertFalse(NetHelper.isRemoteRoute("10.0.0.12", false, false, false, false));
        assertFalse(NetHelper.isRemoteRoute("172.16.0.5", false, false, false, false));
        assertFalse(NetHelper.isRemoteRoute("fe80::1", false, false, false, false));
        assertFalse(NetHelper.isRemoteRoute("MacBook.local", false, false, false, false));
        assertFalse(NetHelper.isRemoteRoute("desktop", false, false, false, false));
        // Bare loopback without active tsnet target is not remote
        assertFalse(NetHelper.isRemoteRoute("127.0.0.1", false, false, false, false));
        // Stale loopbackTargetForUuid on a real LAN IP does not misclassify LAN as remote
        assertFalse(NetHelper.isRemoteRoute("192.168.1.50", false, false, true, false));

        // Embedded Tailscale loopback proxy -> Remote (true)
        assertTrue(NetHelper.isRemoteRoute("127.0.0.1", false, true, false, false));
        assertTrue(NetHelper.isRemoteRoute("127.0.0.1", false, false, true, false));
        assertTrue(NetHelper.isRemoteRoute("localhost", false, false, true, false));

        // Tailscale CGNAT 100.64.0.0/10 and Tailscale IPv6 ULA -> Remote (true)
        assertTrue(NetHelper.isRemoteRoute("100.64.0.2", false, false, false, false));
        assertTrue(NetHelper.isRemoteRoute("100.100.100.100", false, false, false, false));
        assertTrue(NetHelper.isRemoteRoute("100.127.255.254", false, false, false, false));
        assertTrue(NetHelper.isRemoteRoute("fd7a:115c:a1e0::ab12", false, false, false, false));

        // Public WAN IP / FQDN -> Remote (true)
        assertTrue(NetHelper.isRemoteRoute("203.0.113.10", false, false, false, false));
        assertTrue(NetHelper.isRemoteRoute("pc.example.com", false, false, false, false));

        // Explicit intent extra or active system VPN -> Remote (true)
        assertTrue(NetHelper.isRemoteRoute("192.168.1.50", true, false, false, false));
        assertTrue(NetHelper.isRemoteRoute("192.168.1.50", false, false, false, true));
    }

    private static final class InMemorySharedPreferences implements SharedPreferences {
        private final Map<String, Object> data = new HashMap<>();

        @Override
        public Map<String, ?> getAll() {
            return new HashMap<>(data);
        }

        @Override
        public String getString(String key, String defValue) {
            Object v = data.get(key);
            return v instanceof String ? (String) v : defValue;
        }

        @Override
        @SuppressWarnings("unchecked")
        public Set<String> getStringSet(String key, Set<String> defValues) {
            Object v = data.get(key);
            return v instanceof Set ? new HashSet<>((Set<String>) v) : defValues;
        }

        @Override
        public int getInt(String key, int defValue) {
            Object v = data.get(key);
            return v instanceof Integer ? (Integer) v : defValue;
        }

        @Override
        public long getLong(String key, long defValue) {
            Object v = data.get(key);
            return v instanceof Long ? (Long) v : defValue;
        }

        @Override
        public float getFloat(String key, float defValue) {
            Object v = data.get(key);
            return v instanceof Float ? (Float) v : defValue;
        }

        @Override
        public boolean getBoolean(String key, boolean defValue) {
            Object v = data.get(key);
            return v instanceof Boolean ? (Boolean) v : defValue;
        }

        @Override
        public boolean contains(String key) {
            return data.containsKey(key);
        }

        @Override
        public Editor edit() {
            return new Editor() {
                private final Map<String, Object> pending = new HashMap<>();
                private final Set<String> removals = new HashSet<>();
                private boolean clearAll = false;

                @Override
                public Editor putString(String key, String value) {
                    pending.put(key, value);
                    removals.remove(key);
                    return this;
                }

                @Override
                public Editor putStringSet(String key, Set<String> values) {
                    pending.put(key, values != null ? new HashSet<>(values) : null);
                    removals.remove(key);
                    return this;
                }

                @Override
                public Editor putInt(String key, int value) {
                    pending.put(key, value);
                    removals.remove(key);
                    return this;
                }

                @Override
                public Editor putLong(String key, long value) {
                    pending.put(key, value);
                    removals.remove(key);
                    return this;
                }

                @Override
                public Editor putFloat(String key, float value) {
                    pending.put(key, value);
                    removals.remove(key);
                    return this;
                }

                @Override
                public Editor putBoolean(String key, boolean value) {
                    pending.put(key, value);
                    removals.remove(key);
                    return this;
                }

                @Override
                public Editor remove(String key) {
                    removals.add(key);
                    pending.remove(key);
                    return this;
                }

                @Override
                public Editor clear() {
                    clearAll = true;
                    pending.clear();
                    removals.clear();
                    return this;
                }

                @Override
                public boolean commit() {
                    apply();
                    return true;
                }

                @Override
                public void apply() {
                    if (clearAll) {
                        data.clear();
                    }
                    for (String k : removals) {
                        data.remove(k);
                    }
                    for (Map.Entry<String, Object> e : pending.entrySet()) {
                        if (e.getValue() == null) {
                            data.remove(e.getKey());
                        } else {
                            data.put(e.getKey(), e.getValue());
                        }
                    }
                }
            };
        }

        @Override
        public void registerOnSharedPreferenceChangeListener(OnSharedPreferenceChangeListener listener) {}

        @Override
        public void unregisterOnSharedPreferenceChangeListener(OnSharedPreferenceChangeListener listener) {}
    }
}
