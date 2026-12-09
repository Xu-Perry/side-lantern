package com.limelight.tailscale;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.widget.Toast;

import com.limelight.LimeLog;
import com.limelight.R;
import com.limelight.nvstream.http.ComputerDetails;
import com.sidelantern.tsnet.tsnetmobile.Client;
import com.sidelantern.tsnet.tsnetmobile.EventListener;
import com.sidelantern.tsnet.tsnetmobile.Tsnetmobile;

import java.io.File;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Application-wide singleton managing the embedded tsnet-mobile client,
 * Tailscale auth lifecycle, peer list refresh, and on-demand 127.0.0.1
 * loopback proxy targeting.
 */
public final class TailscaleManager {
    private static final String PREFS_NAME = "sidelantern_tailscale";
    private static final String KEY_ENABLED = "enabled";

    public interface Listener {
        void onTailscaleStateChanged(TailscaleState state);
    }

    private static volatile TailscaleManager instance;

    private final Context appContext;
    private final SharedPreferences prefs;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final ExecutorService executor = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "TailscaleManager");
        t.setDaemon(true);
        return t;
    });
    private final List<Listener> listeners = new CopyOnWriteArrayList<>();

    private Client client;
    private boolean started = false;
    private volatile TailscaleState state = TailscaleState.stopped();
    private volatile String activeTargetIp = "";
    private volatile int activeTargetBasePort = TailscaleState.DEFAULT_BASE_PORT;
    private volatile String activeTargetUuid = null;

    private TailscaleManager(Context context) {
        this.appContext = context.getApplicationContext();
        this.prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
    }

    public static TailscaleManager getInstance(Context context) {
        if (instance == null) {
            synchronized (TailscaleManager.class) {
                if (instance == null) {
                    instance = new TailscaleManager(context);
                }
            }
        }
        return instance;
    }

    public static TailscaleManager getInstanceIfInitialized() {
        return instance;
    }

    /**
     * Returns true when the given address points to 127.0.0.1 while an embedded
     * Tailscale loopback target is active (used to force 1024B WireGuard-safe MTU).
     */
    public static boolean isActiveLoopbackTarget(ComputerDetails.AddressTuple address) {
        TailscaleManager mgr = instance;
        if (mgr == null || address == null) {
            return false;
        }
        return TailscaleState.isLoopbackProxyActive(address.address, mgr.activeTargetIp);
    }

    public static boolean isLoopbackTargetForUuid(String uuid) {
        TailscaleManager mgr = instance;
        if (mgr == null || uuid == null || uuid.isEmpty()) {
            return false;
        }
        String targetIp = mgr.activeTargetIp;
        String targetUuid = mgr.activeTargetUuid;
        return targetIp != null && !targetIp.isEmpty() && uuid.equals(targetUuid);
    }

    public static boolean isLoopbackTargetRunningForUuid(String uuid) {
        TailscaleManager mgr = instance;
        if (mgr == null) {
            return false;
        }
        TailscaleState current = mgr.state;
        return TailscaleState.shouldPreserveLoopbackTarget(
                uuid,
                mgr.activeTargetUuid,
                mgr.activeTargetIp,
                current != null ? current.phase : TailscaleState.PHASE_STOPPED);
    }

    public static int getActiveTargetBasePort() {
        TailscaleManager mgr = instance;
        return mgr != null ? mgr.activeTargetBasePort : TailscaleState.DEFAULT_BASE_PORT;
    }

    public boolean isEnabled() {
        return prefs.getBoolean(KEY_ENABLED, false);
    }

    public TailscaleState getState() {
        return state;
    }

    public String getActiveTargetIp() {
        return activeTargetIp;
    }

    public void addListener(Listener listener) {
        if (listener != null && !listeners.contains(listener)) {
            listeners.add(listener);
        }
    }

    public void removeListener(Listener listener) {
        listeners.remove(listener);
    }

    public void startIfEnabled() {
        if (isEnabled()) {
            executor.execute(this::ensureStartedLocked);
        }
    }

    public void onAppForegrounded() {
        if (!isEnabled()) {
            return;
        }
        executor.execute(() -> {
            ensureStartedLocked();
            if (client != null && state.isRunning()) {
                try {
                    client.refreshPeers();
                    publishState(TailscaleState.parse(client.getStateJSON()));
                } catch (Exception e) {
                    LimeLog.warning("Tailscale foreground refresh failed: " + e.getMessage());
                }
            }
        });
    }

    public void setEnabled(boolean enabled) {
        prefs.edit().putBoolean(KEY_ENABLED, enabled).apply();
        executor.execute(() -> {
            if (enabled) {
                ensureStartedLocked();
            } else {
                stopLocked();
            }
        });
    }

    public void login() {
        executor.execute(() -> {
            ensureStartedLocked();
            if (client == null) {
                return;
            }
            try {
                client.login();
                publishState(TailscaleState.parse(client.getStateJSON()));
            } catch (Exception e) {
                LimeLog.warning("Tailscale login failed: " + e.getMessage());
                publishState(TailscaleState.errorState(e.getMessage()));
            }
        });
    }

    public void logout() {
        executor.execute(() -> {
            clearTargetMetadata();
            if (client == null) {
                return;
            }
            try {
                client.logout();
                publishState(TailscaleState.parse(client.getStateJSON()));
            } catch (Exception e) {
                LimeLog.warning("Tailscale logout failed: " + e.getMessage());
                publishState(TailscaleState.errorState(e.getMessage()));
            }
        });
    }

    public void refreshPeers() {
        executor.execute(() -> {
            if (client == null) {
                return;
            }
            try {
                client.refreshPeers();
                publishState(TailscaleState.parse(client.getStateJSON()));
            } catch (Exception e) {
                LimeLog.warning("Tailscale refreshPeers failed: " + e.getMessage());
            }
        });
    }

    /**
     * Points the local 127.0.0.1 loopback forwarder to the given Tailnet peer IP.
     * Blocks on the calling background thread so callers can immediately probe 127.0.0.1.
     */
    public void setTargetBlocking(String targetIp, int basePort) throws Exception {
        final String safeIp = targetIp != null ? targetIp.trim() : "";
        final int safePort = basePort > 0 ? basePort : TailscaleState.DEFAULT_BASE_PORT;
        synchronized (this) {
            if (client == null) {
                throw new IllegalStateException("Tailscale client is not running");
            }
            if (!safeIp.equals(activeTargetIp)) {
                activeTargetUuid = null;
            }
            client.setTarget(safeIp, safePort);
            activeTargetIp = safeIp;
            activeTargetBasePort = safePort;
            publishState(TailscaleState.parse(client.getStateJSON()));
        }
    }

    public void setActiveTargetUuid(String uuid, String targetIp) {
        if (targetIp != null && targetIp.equals(activeTargetIp)) {
            activeTargetUuid = uuid;
        }
    }

    public void openAuthUrl(Activity activity, String authUrl) {
        if (activity == null || !TailscaleState.isValidAuthUrl(authUrl)) {
            if (activity != null) {
                Toast.makeText(activity, R.string.sl_ts_auth_url_invalid, Toast.LENGTH_SHORT).show();
            }
            return;
        }
        try {
            Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(authUrl));
            activity.startActivity(intent);
        } catch (Exception e) {
            LimeLog.warning("Failed to open Tailscale auth URL: " + e.getMessage());
            Toast.makeText(activity, R.string.sl_ts_auth_url_invalid, Toast.LENGTH_SHORT).show();
        }
    }

    private synchronized void ensureStartedLocked() {
        if (started && client != null
                && !TailscaleState.PHASE_STOPPED.equals(state.phase)
                && !TailscaleState.PHASE_ERROR.equals(state.phase)) {
            return;
        }
        try {
            if (client == null) {
                File stateDir = new File(appContext.getFilesDir(), "tailscale");
                if (!stateDir.exists()) {
                    //noinspection ResultOfMethodCallIgnored
                    stateDir.mkdirs();
                }
                String hostname = TailscaleState.formatClientHostname(Build.MODEL);
                EventListener listener = stateJSON -> {
                    TailscaleState parsed = TailscaleState.parse(stateJSON);
                    activeTargetIp = parsed.targetIp;
                    activeTargetBasePort = parsed.targetBasePort;
                    if (parsed.targetIp.isEmpty()) {
                        activeTargetUuid = null;
                    }
                    publishState(parsed);
                };
                client = Tsnetmobile.newClient(stateDir.getAbsolutePath(), hostname, listener);
            }
            client.start();
            started = true;
            publishState(TailscaleState.parse(client.getStateJSON()));
        } catch (Exception e) {
            started = false;
            LimeLog.warning("Failed to start embedded Tailscale: " + e.getMessage());
            publishState(TailscaleState.errorState(e.getMessage()));
        }
    }

    private synchronized void stopLocked() {
        started = false;
        clearTargetMetadata();
        if (client != null) {
            try {
                client.stop();
            } catch (Exception e) {
                LimeLog.warning("Failed to stop embedded Tailscale: " + e.getMessage());
            }
        }
        publishState(TailscaleState.stopped());
    }

    private void clearTargetMetadata() {
        activeTargetIp = "";
        activeTargetBasePort = TailscaleState.DEFAULT_BASE_PORT;
        activeTargetUuid = null;
    }

    private void publishState(TailscaleState next) {
        this.state = next != null ? next : TailscaleState.stopped();
        mainHandler.post(() -> {
            for (Listener l : listeners) {
                l.onTailscaleStateChanged(this.state);
            }
        });
    }
}
