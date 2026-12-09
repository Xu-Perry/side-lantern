package com.limelight;

import com.limelight.nvstream.http.LockScreenClient;
import com.limelight.nvstream.http.LockScreenStatus;

import org.json.JSONObject;
import org.junit.Test;

import java.io.IOException;
import java.util.ArrayList;
import java.util.List;

import okhttp3.HttpUrl;
import okhttp3.Request;
import okio.Buffer;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

public class LockScreenTest {

    private static String readBody(Request request) throws IOException {
        assertNotNull(request.body());
        Buffer buffer = new Buffer();
        request.body().writeTo(buffer);
        return buffer.readUtf8();
    }

    @Test
    public void buildsStatusAndUnlockRequestsOverHttpsOnly() throws Exception {
        HttpUrl httpsBase = HttpUrl.parse("https://192.168.1.50:47984");
        HttpUrl httpBase = HttpUrl.parse("http://192.168.1.50:47989");

        Request statusReq = LockScreenStatus.buildStatusRequest(httpsBase);
        assertNotNull(statusReq);
        assertEquals("GET", statusReq.method());
        assertEquals("/sidelantern/v1/lock-screen", statusReq.url().encodedPath());
        assertNull(statusReq.url().query());
        assertEquals("no-store", statusReq.header("Cache-Control"));

        assertNull(LockScreenStatus.buildStatusRequest(httpBase));
        assertNull(LockScreenStatus.buildStatusRequest(null));

        Request unlockReq = LockScreenStatus.buildUnlockRequest(httpsBase, "s3cr3t!\"\\");
        assertNotNull(unlockReq);
        assertEquals("POST", unlockReq.method());
        assertEquals("/sidelantern/v1/lock-screen/unlock", unlockReq.url().encodedPath());
        assertNull(unlockReq.url().query());
        assertEquals("no-store", unlockReq.header("Cache-Control"));
        assertTrue(unlockReq.body().contentType().toString().startsWith("application/json"));

        JSONObject bodyJson = new JSONObject(readBody(unlockReq));
        assertEquals("s3cr3t!\"\\", bodyJson.getString("password"));

        assertNull(LockScreenStatus.buildUnlockRequest(httpsBase, ""));
        assertNull(LockScreenStatus.buildUnlockRequest(httpsBase, null));
        assertNull(LockScreenStatus.buildUnlockRequest(httpBase, "secret"));
    }

    @Test
    public void parsesLockScreenStatusVariants() {
        LockScreenStatus lockedSupported = LockScreenStatus.parse(200,
                "{\"locked\":true,\"unlockSupported\":true,\"reason\":\"ok\",\"platform\":\"macos\"}");
        assertTrue(lockedSupported.supported);
        assertFalse(lockedSupported.isLegacyOrUnsupported());
        assertTrue(lockedSupported.locked);
        assertTrue(lockedSupported.unlockSupported);
        assertEquals("ok", lockedSupported.reason);
        assertEquals("macos", lockedSupported.platform);
        assertTrue(lockedSupported.shouldPromptUnlock());
        assertFalse(lockedSupported.shouldShowScreenSharingGuide());

        LockScreenStatus lockedNoVnc = LockScreenStatus.parse(200,
                "{\"locked\":true,\"unlockSupported\":false,\"reason\":\"screen_sharing_disabled\",\"platform\":\"macos\"}");
        assertTrue(lockedNoVnc.supported);
        assertTrue(lockedNoVnc.locked);
        assertFalse(lockedNoVnc.unlockSupported);
        assertEquals("screen_sharing_disabled", lockedNoVnc.reason);
        assertFalse(lockedNoVnc.shouldPromptUnlock());
        assertTrue(lockedNoVnc.shouldShowScreenSharingGuide());

        LockScreenStatus unlocked = LockScreenStatus.parse(200,
                "{\"locked\":false,\"unlockSupported\":true,\"reason\":\"ok\",\"platform\":\"macos\"}");
        assertTrue(unlocked.supported);
        assertFalse(unlocked.locked);
        assertFalse(unlocked.shouldPromptUnlock());
        assertFalse(unlocked.shouldShowScreenSharingGuide());

        LockScreenStatus windows = LockScreenStatus.parse(200,
                "{\"locked\":false,\"unlockSupported\":false,\"reason\":\"unsupported_platform\",\"platform\":\"windows\"}");
        assertTrue(windows.supported);
        assertEquals("windows", windows.platform);
        assertFalse(windows.shouldPromptUnlock());
        assertFalse(windows.shouldShowScreenSharingGuide());
    }

    @Test
    public void gracefullyFallsBackFor404AndMalformedResponses() {
        LockScreenStatus notFound = LockScreenStatus.parse(404, "<html>404 Not Found</html>");
        assertFalse(notFound.supported);
        assertTrue(notFound.isLegacyOrUnsupported());
        assertFalse(notFound.shouldPromptUnlock());
        assertFalse(notFound.shouldShowScreenSharingGuide());

        LockScreenStatus notImplemented = LockScreenStatus.parse(501, "");
        assertFalse(notImplemented.supported);
        assertTrue(notImplemented.isLegacyOrUnsupported());

        LockScreenStatus malformed = LockScreenStatus.parse(200, "{not valid json");
        assertFalse(malformed.supported);
        assertFalse(malformed.shouldPromptUnlock());
        assertFalse(malformed.shouldShowScreenSharingGuide());

        LockScreenStatus missingLocked = LockScreenStatus.parse(200, "{\"unlockSupported\":true}");
        assertFalse(missingLocked.supported);

        LockScreenStatus nonBoolLocked = LockScreenStatus.parse(200, "{\"locked\":\"true\"}");
        assertFalse(nonBoolLocked.supported);
    }

    @Test
    public void parsesUnlockResponsesAndMapsErrorMessages() {
        LockScreenStatus.UnlockResult ok = LockScreenStatus.UnlockResult.parse(200,
                "{\"unlocked\":true,\"locked\":false,\"reason\":\"ok\"}");
        assertTrue(ok.isSuccess());
        assertFalse(ok.locked);
        assertEquals("ok", ok.reason);

        LockScreenStatus.UnlockResult alreadyUnlocked = LockScreenStatus.UnlockResult.parse(200,
                "{\"unlocked\":true,\"locked\":false,\"reason\":\"already_unlocked\"}");
        assertTrue(alreadyUnlocked.isSuccess());
        assertEquals("already_unlocked", alreadyUnlocked.reason);

        LockScreenStatus.UnlockResult badCreds = LockScreenStatus.UnlockResult.parse(401,
                "{\"unlocked\":false,\"locked\":true,\"reason\":\"invalid_credentials\"}");
        assertFalse(badCreds.isSuccess());
        assertEquals(401, badCreds.httpStatusCode);
        assertEquals(R.string.sl_lock_screen_error_invalid_credentials,
                LockScreenStatus.UnlockResult.getErrorMessageResId(badCreds.httpStatusCode, badCreds.reason));

        LockScreenStatus.UnlockResult vncOff = LockScreenStatus.UnlockResult.parse(503,
                "{\"unlocked\":false,\"locked\":true,\"reason\":\"screen_sharing_disabled\"}");
        assertFalse(vncOff.isSuccess());
        assertEquals(R.string.sl_lock_screen_error_screen_sharing_disabled,
                LockScreenStatus.UnlockResult.getErrorMessageResId(vncOff.httpStatusCode, vncOff.reason));

        LockScreenStatus.UnlockResult stillLocked = LockScreenStatus.UnlockResult.parse(409,
                "{\"unlocked\":false,\"locked\":true,\"reason\":\"still_locked\"}");
        assertFalse(stillLocked.isSuccess());
        assertEquals(R.string.sl_lock_screen_error_still_locked,
                LockScreenStatus.UnlockResult.getErrorMessageResId(stillLocked.httpStatusCode, stillLocked.reason));

        LockScreenStatus.UnlockResult badReq = LockScreenStatus.UnlockResult.parse(400,
                "{\"unlocked\":false,\"locked\":true,\"reason\":\"invalid_request\"}");
        assertFalse(badReq.isSuccess());
        assertEquals(R.string.sl_lock_screen_error_invalid_request,
                LockScreenStatus.UnlockResult.getErrorMessageResId(badReq.httpStatusCode, badReq.reason));

        LockScreenStatus.UnlockResult unsupported = LockScreenStatus.UnlockResult.parse(400,
                "{\"unlocked\":false,\"locked\":false,\"reason\":\"unsupported_platform\"}");
        assertFalse(unsupported.isSuccess());
        assertEquals(R.string.sl_lock_screen_error_unsupported_platform,
                LockScreenStatus.UnlockResult.getErrorMessageResId(unsupported.httpStatusCode, unsupported.reason));

        // Non-JSON error body still classifies by HTTP status code
        LockScreenStatus.UnlockResult plain401 = LockScreenStatus.UnlockResult.parse(401, "");
        assertFalse(plain401.isSuccess());
        assertEquals(LockScreenStatus.REASON_INVALID_CREDENTIALS, plain401.reason);
        assertEquals(R.string.sl_lock_screen_error_invalid_credentials,
                LockScreenStatus.UnlockResult.getErrorMessageResId(plain401.httpStatusCode, plain401.reason));

        LockScreenStatus.UnlockResult netFail = LockScreenStatus.UnlockResult.networkFailure();
        assertFalse(netFail.isSuccess());
        assertTrue(netFail.networkError);
        assertEquals(R.string.sl_lock_screen_error_connection,
                LockScreenStatus.UnlockResult.getErrorMessageResId(netFail.httpStatusCode, netFail.reason));
    }

    @Test
    public void clientHandlesStatusFallbackAndUnlockRetryFlow() {
        HttpUrl base = HttpUrl.parse("https://192.168.1.50:47984");
        List<LockScreenClient.HttpResponse> responses = new ArrayList<>();
        List<String> paths = new ArrayList<>();

        LockScreenClient client = new LockScreenClient(base, (req, timeoutSec) -> {
            paths.add(req.method() + " " + req.url().encodedPath());
            LockScreenClient.HttpResponse next = responses.remove(0);
            if (next == null) {
                throw new IOException("simulated timeout");
            }
            return next;
        });

        // 1. 404 older host -> graceful fallback
        responses.add(new LockScreenClient.HttpResponse(404, "Not Found"));
        LockScreenStatus legacy = client.getStatus();
        assertFalse(legacy.supported);
        assertFalse(legacy.shouldPromptUnlock());
        assertFalse(legacy.shouldShowScreenSharingGuide());

        // 2. Network error on status -> graceful fallback
        responses.add(null);
        LockScreenStatus netErr = client.getStatus();
        assertFalse(netErr.supported);

        // 3. Locked + supported -> wrong password (401) -> retry -> 200 ok
        responses.add(new LockScreenClient.HttpResponse(200,
                "{\"locked\":true,\"unlockSupported\":true,\"reason\":\"ok\",\"platform\":\"macos\"}"));
        responses.add(new LockScreenClient.HttpResponse(401,
                "{\"unlocked\":false,\"locked\":true,\"reason\":\"invalid_credentials\"}"));
        responses.add(new LockScreenClient.HttpResponse(200,
                "{\"unlocked\":true,\"locked\":false,\"reason\":\"ok\"}"));

        LockScreenStatus status = client.getStatus();
        assertTrue(status.shouldPromptUnlock());

        LockScreenStatus.UnlockResult firstAttempt = client.unlock("wrong");
        assertFalse(firstAttempt.isSuccess());
        assertEquals(401, firstAttempt.httpStatusCode);

        LockScreenStatus.UnlockResult secondAttempt = client.unlock("correct");
        assertTrue(secondAttempt.isSuccess());

        // 4. Empty password rejected locally without calling transport
        int callsBefore = paths.size();
        LockScreenStatus.UnlockResult emptyRes = client.unlock("");
        assertFalse(emptyRes.isSuccess());
        assertEquals(400, emptyRes.httpStatusCode);
        assertEquals(callsBefore, paths.size());

        // 5. Network failure during unlock
        responses.add(null);
        LockScreenStatus.UnlockResult unlockNetFail = client.unlock("correct");
        assertFalse(unlockNetFail.isSuccess());
        assertTrue(unlockNetFail.networkError);

        assertEquals("GET /sidelantern/v1/lock-screen", paths.get(0));
        assertEquals("POST /sidelantern/v1/lock-screen/unlock", paths.get(3));
    }
}
