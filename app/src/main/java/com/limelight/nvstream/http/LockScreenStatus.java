package com.limelight.nvstream.http;

import com.limelight.R;

import org.json.JSONException;
import org.json.JSONObject;

import okhttp3.HttpUrl;
import okhttp3.MediaType;
import okhttp3.Request;
import okhttp3.RequestBody;

/**
 * Protocol models, JSON parsers, and HTTPS request builders for SideLantern's
 * /sidelantern/v1/lock-screen remote unlock API.
 */
public final class LockScreenStatus {
    public static final String PATH_STATUS = "/sidelantern/v1/lock-screen";
    public static final String PATH_UNLOCK = "/sidelantern/v1/lock-screen/unlock";

    public static final String REASON_OK = "ok";
    public static final String REASON_ALREADY_UNLOCKED = "already_unlocked";
    public static final String REASON_INVALID_CREDENTIALS = "invalid_credentials";
    public static final String REASON_SCREEN_SHARING_DISABLED = "screen_sharing_disabled";
    public static final String REASON_STILL_LOCKED = "still_locked";
    public static final String REASON_INVALID_REQUEST = "invalid_request";
    public static final String REASON_UNSUPPORTED_PLATFORM = "unsupported_platform";
    public static final String REASON_CONNECTION_FAILED = "connection_failed";

    private static final MediaType JSON_MEDIA_TYPE = MediaType.get("application/json; charset=utf-8");

    public final int httpStatusCode;
    public final boolean supported;
    public final boolean locked;
    public final boolean unlockSupported;
    public final String reason;
    public final String platform;

    public LockScreenStatus(int httpStatusCode,
                            boolean supported,
                            boolean locked,
                            boolean unlockSupported,
                            String reason,
                            String platform) {
        this.httpStatusCode = httpStatusCode;
        this.supported = supported;
        this.locked = locked;
        this.unlockSupported = unlockSupported;
        this.reason = reason;
        this.platform = platform;
    }

    public static LockScreenStatus unsupported(int httpStatusCode) {
        return new LockScreenStatus(httpStatusCode, false, false, false, null, null);
    }

    /**
     * Parses a GET /sidelantern/v1/lock-screen response.
     * Any non-200 status (including 404/501 on older hosts) or malformed JSON
     * gracefully degrades to {@code supported == false} so normal streaming proceeds.
     */
    public static LockScreenStatus parse(int httpStatusCode, String jsonBody) {
        if (httpStatusCode != 200 || jsonBody == null || jsonBody.trim().isEmpty()) {
            return unsupported(httpStatusCode);
        }
        try {
            JSONObject obj = new JSONObject(jsonBody);
            if (!obj.has("locked") || obj.isNull("locked")) {
                return unsupported(httpStatusCode);
            }
            Object lockedVal = obj.get("locked");
            if (!(lockedVal instanceof Boolean)) {
                return unsupported(httpStatusCode);
            }
            boolean locked = (Boolean) lockedVal;
            boolean unlockSupported = obj.optBoolean("unlockSupported", false);
            String reason = optNonEmptyString(obj, "reason");
            String platform = optNonEmptyString(obj, "platform");
            return new LockScreenStatus(httpStatusCode, true, locked, unlockSupported, reason, platform);
        } catch (JSONException e) {
            return unsupported(httpStatusCode);
        }
    }

    public boolean isLegacyOrUnsupported() {
        return !supported || httpStatusCode == 404 || httpStatusCode == 501;
    }

    public boolean shouldPromptUnlock() {
        return supported && locked && unlockSupported;
    }

    public boolean shouldShowScreenSharingGuide() {
        return supported && locked && !unlockSupported;
    }

    /**
     * Response model for POST /sidelantern/v1/lock-screen/unlock.
     */
    public static final class UnlockResult {
        public final int httpStatusCode;
        public final boolean unlocked;
        public final boolean locked;
        public final String reason;
        public final boolean networkError;

        public UnlockResult(int httpStatusCode,
                            boolean unlocked,
                            boolean locked,
                            String reason,
                            boolean networkError) {
            this.httpStatusCode = httpStatusCode;
            this.unlocked = unlocked;
            this.locked = locked;
            this.reason = reason;
            this.networkError = networkError;
        }

        public static UnlockResult networkFailure() {
            return new UnlockResult(0, false, true, REASON_CONNECTION_FAILED, true);
        }

        public static UnlockResult parse(int httpStatusCode, String jsonBody) {
            boolean unlocked = false;
            boolean locked = httpStatusCode != 200;
            String reason = null;

            if (jsonBody != null && !jsonBody.trim().isEmpty()) {
                try {
                    JSONObject obj = new JSONObject(jsonBody);
                    if (obj.has("unlocked") && obj.get("unlocked") instanceof Boolean) {
                        unlocked = obj.getBoolean("unlocked");
                    }
                    if (obj.has("locked") && obj.get("locked") instanceof Boolean) {
                        locked = obj.getBoolean("locked");
                    }
                    reason = optNonEmptyString(obj, "reason");
                } catch (JSONException ignored) {
                    // Fall back to HTTP status code classification below.
                }
            }

            if (reason == null) {
                switch (httpStatusCode) {
                    case 200:
                        reason = unlocked ? REASON_OK : REASON_STILL_LOCKED;
                        break;
                    case 401:
                        reason = REASON_INVALID_CREDENTIALS;
                        break;
                    case 503:
                        reason = REASON_SCREEN_SHARING_DISABLED;
                        break;
                    case 409:
                        reason = REASON_STILL_LOCKED;
                        break;
                    case 400:
                        reason = REASON_INVALID_REQUEST;
                        break;
                    default:
                        reason = REASON_CONNECTION_FAILED;
                        break;
                }
            }

            return new UnlockResult(httpStatusCode, httpStatusCode == 200 && unlocked, locked, reason, false);
        }

        public boolean isSuccess() {
            return httpStatusCode == 200 && unlocked;
        }

        public static int getErrorMessageResId(int httpStatusCode, String reason) {
            if (reason != null) {
                switch (reason) {
                    case REASON_INVALID_CREDENTIALS:
                        return R.string.sl_lock_screen_error_invalid_credentials;
                    case REASON_SCREEN_SHARING_DISABLED:
                        return R.string.sl_lock_screen_error_screen_sharing_disabled;
                    case REASON_STILL_LOCKED:
                        return R.string.sl_lock_screen_error_still_locked;
                    case REASON_UNSUPPORTED_PLATFORM:
                        return R.string.sl_lock_screen_error_unsupported_platform;
                    case REASON_INVALID_REQUEST:
                        return R.string.sl_lock_screen_error_invalid_request;
                    case REASON_CONNECTION_FAILED:
                        return R.string.sl_lock_screen_error_connection;
                    default:
                        break;
                }
            }
            switch (httpStatusCode) {
                case 401:
                    return R.string.sl_lock_screen_error_invalid_credentials;
                case 503:
                    return R.string.sl_lock_screen_error_screen_sharing_disabled;
                case 409:
                    return R.string.sl_lock_screen_error_still_locked;
                case 400:
                    return R.string.sl_lock_screen_error_invalid_request;
                default:
                    return R.string.sl_lock_screen_error_connection;
            }
        }
    }

    public static Request buildStatusRequest(HttpUrl baseHttpsUrl) {
        if (!isValidHttpsBase(baseHttpsUrl)) {
            return null;
        }
        HttpUrl url = baseHttpsUrl.newBuilder()
                .encodedPath(PATH_STATUS)
                .query(null)
                .fragment(null)
                .build();
        return new Request.Builder()
                .url(url)
                .get()
                .header("Cache-Control", "no-store")
                .build();
    }

    public static Request buildUnlockRequest(HttpUrl baseHttpsUrl, String password) {
        if (!isValidHttpsBase(baseHttpsUrl) || password == null || password.isEmpty()) {
            return null;
        }
        HttpUrl url = baseHttpsUrl.newBuilder()
                .encodedPath(PATH_UNLOCK)
                .query(null)
                .fragment(null)
                .build();
        JSONObject payload = new JSONObject();
        try {
            payload.put("password", password);
        } catch (JSONException e) {
            return null;
        }
        return new Request.Builder()
                .url(url)
                .post(RequestBody.create(payload.toString(), JSON_MEDIA_TYPE))
                .header("Cache-Control", "no-store")
                .build();
    }

    private static boolean isValidHttpsBase(HttpUrl baseHttpsUrl) {
        return baseHttpsUrl != null
                && "https".equals(baseHttpsUrl.scheme())
                && !baseHttpsUrl.host().isEmpty();
    }

    private static String optNonEmptyString(JSONObject obj, String key) {
        if (!obj.has(key) || obj.isNull(key)) {
            return null;
        }
        Object val = obj.opt(key);
        if (!(val instanceof String)) {
            return null;
        }
        String str = (String) val;
        return str.isEmpty() ? null : str;
    }
}
