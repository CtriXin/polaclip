package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.hardware.biometrics.BiometricPrompt;
import android.os.Build;
import android.os.CancellationSignal;
import android.widget.Toast;

/**
 * Verification gate for 一键复制 of confidential pins, honoring Settings → 密钥复制验证:
 * <ul>
 *   <li>{@code 每次验证} — always ask;</li>
 *   <li>{@code 5 分钟内免验证（默认）} — one successful verification covers the next {@value #GRACE_MS} ms;</li>
 *   <li>{@code 免验证} — never ask.</li>
 * </ul>
 * Prefers {@link BiometricPrompt} (API 28+) with device-credential fallback; on older devices falls back to
 * {@link KeyguardManager#createConfirmDeviceCredentialIntent}. When the device has no screen lock (or
 * BiometricPrompt is unavailable) the copy is allowed — a biometric gate must never break a feature the
 * user cannot verify.
 */
final class SecretCopyGate {
    private static final long GRACE_MS = 5L * 60 * 1000;
    static final int REQ_DEVICE_CREDENTIAL = 977;
    private static long lastOkAt = 0;
    private static Runnable pending = null;

    private SecretCopyGate() {}

    /** Whether {@link #authorize} would actually prompt right now under the current policy. */
    static boolean needsAuth(Context ctx) {
        int policy = SyncPrefs.getSecretCopyAuth(ctx);
        if (policy == SyncPrefs.SECRET_AUTH_NEVER) return false;
        if (policy == SyncPrefs.SECRET_AUTH_ALWAYS) return true;
        return System.currentTimeMillis() - lastOkAt >= GRACE_MS;
    }

    /** Runs {@code onOk} immediately or after a successful verification. */
    static void authorize(Activity act, Runnable onOk) {
        authorize(act, onOk, null);
    }

    static void authorize(final Activity act, final Runnable onOk, final Runnable onFail) {
        if (act == null) return;
        if (!needsAuth(act)) {
            onOk.run();
            return;
        }
        if (Build.VERSION.SDK_INT >= 28) {
            try {
                BiometricPrompt.Builder b = new BiometricPrompt.Builder(act)
                        .setTitle("验证以复制机密内容")
                        .setNegativeButton("取消", act.getMainExecutor(), (d, w) -> {});
                if (Build.VERSION.SDK_INT >= 30) {
                    b.setAllowedAuthenticators(android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_WEAK
                            | android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL);
                } else {
                    b.setDeviceCredentialAllowed(true);
                }
                BiometricPrompt prompt = b.build();
                prompt.authenticate(new CancellationSignal(), act.getMainExecutor(),
                        new BiometricPrompt.AuthenticationCallback() {
                            @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult result) {
                                lastOkAt = System.currentTimeMillis();
                                onOk.run();
                            }
                            @Override public void onAuthenticationError(int code, CharSequence err) {
                                // 5 = canceled, 10 = user canceled, 13 = negative button — all quiet cancels.
                                if (code != BiometricPrompt.BIOMETRIC_ERROR_CANCELED
                                        && code != BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED
                                        && code != 13) {
                                    Toast.makeText(act, "验证未完成：" + err, Toast.LENGTH_SHORT).show();
                                }
                                if (onFail != null) onFail.run();
                            }
                        });
                return;
            } catch (Throwable t) {
                // BiometricPrompt unavailable on this device — fall through to the credential intent.
            }
        }
        KeyguardManager km = (KeyguardManager) act.getSystemService(Context.KEYGUARD_SERVICE);
        if (km != null && km.isKeyguardSecure()) {
            Intent i = km.createConfirmDeviceCredentialIntent("验证以复制机密内容", "PolaClip");
            if (i != null) {
                pending = onOk;
                try {
                    act.startActivityForResult(i, REQ_DEVICE_CREDENTIAL);
                    return;
                } catch (Throwable t) {
                    pending = null;
                }
            }
        }
        // No lock screen / nothing to verify with: allow the copy.
        onOk.run();
    }

    /**
     * Forwards {@code onActivityResult} from the hosting activity.
     * @return true when the request was consumed.
     */
    static boolean onActivityResult(int requestCode, int resultCode) {
        if (requestCode != REQ_DEVICE_CREDENTIAL) return false;
        Runnable r = pending;
        pending = null;
        if (resultCode == Activity.RESULT_OK && r != null) {
            lastOkAt = System.currentTimeMillis();
            r.run();
        }
        return true;
    }
}
