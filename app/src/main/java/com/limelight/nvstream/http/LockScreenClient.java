package com.limelight.nvstream.http;

import java.io.IOException;

import okhttp3.HttpUrl;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.ResponseBody;

/**
 * Client for SideLantern's /sidelantern/v1/lock-screen mTLS endpoints.
 * Tolerates 404/unsupported older hosts and network failures on status checks
 * so normal stream launches are never blocked.
 */
public final class LockScreenClient {
    public static final int STATUS_TIMEOUT_SECONDS = 5;
    public static final int UNLOCK_TIMEOUT_SECONDS = 15;

    /**
     * Minimal HTTP transport abstraction so unit tests can exercise all status
     * and unlock flows without real sockets.
     */
    public interface Transport {
        HttpResponse execute(Request request, int timeoutSeconds) throws IOException;
    }

    public static final class HttpResponse {
        public final int code;
        public final String body;

        public HttpResponse(int code, String body) {
            this.code = code;
            this.body = body;
        }
    }

    private final HttpUrl baseHttpsUrl;
    private final Transport transport;
    private final NvHTTP nvHttp;

    public LockScreenClient(NvHTTP nvHttp) {
        this.nvHttp = nvHttp;
        this.baseHttpsUrl = null;
        this.transport = null;
    }

    public LockScreenClient(HttpUrl baseHttpsUrl, Transport transport) {
        this.nvHttp = null;
        this.baseHttpsUrl = baseHttpsUrl;
        this.transport = transport;
    }

    public LockScreenStatus getStatus() {
        if (nvHttp != null) {
            return nvHttp.getLockScreenStatus();
        }
        if (baseHttpsUrl == null || transport == null) {
            return LockScreenStatus.unsupported(0);
        }
        Request request = LockScreenStatus.buildStatusRequest(baseHttpsUrl);
        if (request == null) {
            return LockScreenStatus.unsupported(0);
        }
        try {
            HttpResponse response = transport.execute(request, STATUS_TIMEOUT_SECONDS);
            if (response == null) {
                return LockScreenStatus.unsupported(0);
            }
            return LockScreenStatus.parse(response.code, response.body);
        } catch (IOException e) {
            return LockScreenStatus.unsupported(0);
        }
    }

    /**
     * Submits the user's macOS login password to unlock the host.
     * Never logs or persists the password.
     */
    public LockScreenStatus.UnlockResult unlock(String password) {
        if (password == null || password.isEmpty()) {
            return new LockScreenStatus.UnlockResult(
                    400, false, true, LockScreenStatus.REASON_INVALID_REQUEST, false);
        }
        if (nvHttp != null) {
            return nvHttp.unlockLockScreen(password);
        }
        if (baseHttpsUrl == null || transport == null) {
            return LockScreenStatus.UnlockResult.networkFailure();
        }
        Request request = LockScreenStatus.buildUnlockRequest(baseHttpsUrl, password);
        if (request == null) {
            return new LockScreenStatus.UnlockResult(
                    400, false, true, LockScreenStatus.REASON_INVALID_REQUEST, false);
        }
        try {
            HttpResponse response = transport.execute(request, UNLOCK_TIMEOUT_SECONDS);
            if (response == null) {
                return LockScreenStatus.UnlockResult.networkFailure();
            }
            return LockScreenStatus.UnlockResult.parse(response.code, response.body);
        } catch (IOException e) {
            return LockScreenStatus.UnlockResult.networkFailure();
        }
    }

    static HttpResponse executeWithClient(OkHttpClient client, Request request) throws IOException {
        try (Response response = client.newCall(request).execute()) {
            ResponseBody body = response.body();
            String bodyStr = body != null ? body.string() : null;
            return new HttpResponse(response.code(), bodyStr);
        }
    }
}
