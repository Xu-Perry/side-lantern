package com.limelight.utils;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.graphics.Color;
import android.os.Build;
import android.text.InputType;
import android.text.method.PasswordTransformationMethod;
import android.util.TypedValue;
import android.view.KeyEvent;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import com.limelight.R;
import com.limelight.binding.PlatformBinding;
import com.limelight.nvstream.http.ComputerDetails;
import com.limelight.nvstream.http.LockScreenClient;
import com.limelight.nvstream.http.LockScreenStatus;
import com.limelight.nvstream.http.NvHTTP;

import java.io.IOException;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Checks whether a paired host is locked before launching a stream and prompts
 * for remote unlock (or shows the Screen Sharing setup guide) when needed.
 */
public final class LockScreenPrompt {
    private static final AtomicBoolean checkInFlight = new AtomicBoolean(false);

    private LockScreenPrompt() {}

    /**
     * Queries /sidelantern/v1/lock-screen on a background thread.
     * - If locked and unlockSupported: shows a password AlertDialog, submits to
     *   /sidelantern/v1/lock-screen/unlock (never logging or persisting the password),
     *   handles 401/409/503 with inline error and retry, and runs {@code onLaunch} on 200.
     * - If locked and !unlockSupported: shows a Screen Sharing guide dialog with
     *   Cancel / Continue Anyway.
     * - Otherwise (unlocked, 404/older host, non-macOS, or network error): runs {@code onLaunch}
     *   immediately so normal streaming is never broken.
     */
    public static void checkAndLaunch(final Activity parent,
                                      final ComputerDetails computer,
                                      final String uniqueId,
                                      final Runnable onLaunch) {
        if (parent == null || computer == null || onLaunch == null) {
            return;
        }
        if (computer.serverCert == null || computer.activeAddress == null) {
            onLaunch.run();
            return;
        }
        if (!checkInFlight.compareAndSet(false, true)) {
            return;
        }

        new Thread(() -> {
            LockScreenClient client = null;
            LockScreenStatus status = LockScreenStatus.unsupported(0);
            try {
                NvHTTP httpConn = new NvHTTP(
                        ServerHelper.getCurrentAddressFromComputer(computer),
                        computer.httpsPort,
                        uniqueId,
                        computer.serverCert,
                        PlatformBinding.getCryptoProvider(parent));
                client = new LockScreenClient(httpConn);
                status = client.getStatus();
                if ((computer.hostPlatform == null || computer.hostPlatform.isEmpty())
                        && status.platform != null && !status.platform.isEmpty()) {
                    computer.hostPlatform = status.platform.trim().toLowerCase(java.util.Locale.US);
                }
            } catch (IOException ignored) {
                // Fall back to launching directly on error.
            }

            final LockScreenClient resolvedClient = client;
            final LockScreenStatus resolvedStatus = status;
            parent.runOnUiThread(() -> {
                checkInFlight.set(false);
                if (isActivityGone(parent)) {
                    return;
                }
                if (resolvedClient != null && resolvedStatus.shouldPromptUnlock()) {
                    showUnlockDialog(parent, resolvedClient, onLaunch);
                } else if (resolvedStatus.shouldShowScreenSharingGuide()) {
                    showScreenSharingGuideDialog(parent, onLaunch);
                } else {
                    onLaunch.run();
                }
            });
        }, "LockScreenCheck").start();
    }

    /**
     * Triggered explicitly from the Host Management menu ("Remote Unlock").
     * Queries lock-screen status and opens the unlock prompt or Screen Sharing guide,
     * or shows a concise toast if already unlocked / unsupported.
     */
    public static void promptManualUnlock(final Activity parent,
                                          final ComputerDetails computer,
                                          final String uniqueId) {
        if (parent == null || computer == null || computer.serverCert == null || computer.activeAddress == null) {
            if (parent != null) {
                Toast.makeText(parent, R.string.sl_lock_screen_not_supported_toast, Toast.LENGTH_SHORT).show();
            }
            return;
        }
        if (!checkInFlight.compareAndSet(false, true)) {
            return;
        }
        new Thread(() -> {
            LockScreenClient client = null;
            LockScreenStatus status = LockScreenStatus.unsupported(0);
            try {
                NvHTTP httpConn = new NvHTTP(
                        ServerHelper.getCurrentAddressFromComputer(computer),
                        computer.httpsPort,
                        uniqueId,
                        computer.serverCert,
                        PlatformBinding.getCryptoProvider(parent));
                client = new LockScreenClient(httpConn);
                status = client.getStatus();
                if ((computer.hostPlatform == null || computer.hostPlatform.isEmpty())
                        && status.platform != null && !status.platform.isEmpty()) {
                    computer.hostPlatform = status.platform.trim().toLowerCase(java.util.Locale.US);
                }
            } catch (IOException ignored) {
                // Handled below via status.supported == false.
            }

            final LockScreenClient resolvedClient = client;
            final LockScreenStatus resolvedStatus = status;
            parent.runOnUiThread(() -> {
                checkInFlight.set(false);
                if (isActivityGone(parent)) {
                    return;
                }
                if (resolvedClient != null && resolvedStatus.shouldPromptUnlock()) {
                    showUnlockDialog(parent, resolvedClient, () ->
                            Toast.makeText(parent, R.string.sl_lock_screen_already_unlocked, Toast.LENGTH_SHORT).show());
                } else if (resolvedStatus.shouldShowScreenSharingGuide()) {
                    showScreenSharingGuideDialog(parent, () -> {});
                } else if (resolvedStatus.supported && !resolvedStatus.locked) {
                    Toast.makeText(parent, R.string.sl_lock_screen_already_unlocked, Toast.LENGTH_SHORT).show();
                } else {
                    Toast.makeText(parent, R.string.sl_lock_screen_not_supported_toast, Toast.LENGTH_SHORT).show();
                }
            });
        }, "LockScreenManualCheck").start();
    }

    private static void showUnlockDialog(final Activity parent,
                                         final LockScreenClient client,
                                         final Runnable onLaunch) {
        int padH = dpToPx(parent, 20);
        int padTop = dpToPx(parent, 8);
        int padBottom = dpToPx(parent, 4);

        LinearLayout container = new LinearLayout(parent);
        container.setOrientation(LinearLayout.VERTICAL);
        container.setPadding(padH, padTop, padH, padBottom);

        final EditText passwordInput = new EditText(parent);
        passwordInput.setHint(R.string.sl_lock_screen_password_hint);
        passwordInput.setSingleLine(true);
        passwordInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        passwordInput.setTransformationMethod(PasswordTransformationMethod.getInstance());
        passwordInput.setImeOptions(EditorInfo.IME_ACTION_DONE);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            passwordInput.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        }
        container.addView(passwordInput, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT));

        final TextView statusView = new TextView(parent);
        statusView.setVisibility(View.GONE);
        statusView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        LinearLayout.LayoutParams statusParams = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT);
        statusParams.topMargin = dpToPx(parent, 8);
        container.addView(statusView, statusParams);

        final int defaultStatusColor = statusView.getCurrentTextColor();
        final int errorStatusColor = Color.parseColor("#EF5350");

        final AlertDialog dialog = new AlertDialog.Builder(parent)
                .setTitle(R.string.sl_lock_screen_title)
                .setMessage(R.string.sl_lock_screen_message)
                .setView(container)
                .setPositiveButton(R.string.sl_lock_screen_unlock, null)
                .setNegativeButton(R.string.sl_cancel, null)
                .create();

        dialog.setOnDismissListener(d -> passwordInput.setText(""));

        final AtomicBoolean submitting = new AtomicBoolean(false);

        final Runnable submitAction = () -> {
            if (!dialog.isShowing() || !submitting.compareAndSet(false, true)) {
                return;
            }
            final String password = passwordInput.getText() != null
                    ? passwordInput.getText().toString()
                    : "";
            if (password.isEmpty()) {
                submitting.set(false);
                statusView.setTextColor(errorStatusColor);
                statusView.setText(R.string.sl_lock_screen_error_empty_password);
                statusView.setVisibility(View.VISIBLE);
                return;
            }

            final Button unlockButton = dialog.getButton(DialogInterface.BUTTON_POSITIVE);
            if (unlockButton != null) {
                unlockButton.setEnabled(false);
            }
            passwordInput.setEnabled(false);
            statusView.setTextColor(defaultStatusColor);
            statusView.setText(R.string.sl_lock_screen_unlocking);
            statusView.setVisibility(View.VISIBLE);

            new Thread(() -> {
                final LockScreenStatus.UnlockResult result = client.unlock(password);
                parent.runOnUiThread(() -> {
                    submitting.set(false);
                    if (isActivityGone(parent) || !dialog.isShowing()) {
                        return;
                    }
                    if (result.isSuccess()) {
                        passwordInput.setText("");
                        dialog.dismiss();
                        onLaunch.run();
                    } else {
                        if (unlockButton != null) {
                            unlockButton.setEnabled(true);
                        }
                        passwordInput.setEnabled(true);
                        if (result.httpStatusCode == 401
                                || LockScreenStatus.REASON_INVALID_CREDENTIALS.equals(result.reason)) {
                            passwordInput.setText("");
                            passwordInput.requestFocus();
                        }
                        statusView.setTextColor(errorStatusColor);
                        statusView.setText(LockScreenStatus.UnlockResult.getErrorMessageResId(
                                result.httpStatusCode, result.reason));
                        statusView.setVisibility(View.VISIBLE);
                    }
                });
            }, "LockScreenUnlock").start();
        };

        passwordInput.setOnEditorActionListener((v, actionId, event) -> {
            boolean isDone = actionId == EditorInfo.IME_ACTION_DONE
                    || (event != null && event.getKeyCode() == KeyEvent.KEYCODE_ENTER
                    && event.getAction() == KeyEvent.ACTION_DOWN);
            if (isDone) {
                submitAction.run();
                return true;
            }
            return false;
        });

        dialog.setOnShowListener(d -> {
            Button unlockButton = dialog.getButton(DialogInterface.BUTTON_POSITIVE);
            if (unlockButton != null) {
                unlockButton.setOnClickListener(v -> submitAction.run());
            }
        });

        dialog.show();
    }

    private static void showScreenSharingGuideDialog(final Activity parent, final Runnable onLaunch) {
        new AlertDialog.Builder(parent)
                .setTitle(R.string.sl_lock_screen_title)
                .setMessage(R.string.sl_lock_screen_unsupported_message)
                .setPositiveButton(R.string.sl_lock_screen_continue_anyway, (d, which) -> onLaunch.run())
                .setNegativeButton(R.string.sl_cancel, null)
                .show();
    }

    private static boolean isActivityGone(Activity activity) {
        return activity.isFinishing() || activity.isDestroyed();
    }

    private static int dpToPx(Activity activity, int dp) {
        return Math.round(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, dp, activity.getResources().getDisplayMetrics()));
    }
}
