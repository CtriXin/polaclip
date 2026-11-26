package io.github.ctrixin.polaclip;

import java.util.function.Predicate;

/** Sealed credential write and its user-visible status. */
final class GroupCredentialWrite {
    interface Sealer { String seal(String plaintext) throws Exception; }

    private volatile String warning = "";

    String warning() { return warning; }

    synchronized boolean save(String json, Sealer sealer, Predicate<String> commit) {
        try {
            String sealed = json == null ? null : sealer.seal(json);
            if (commit.test(sealed)) {
                warning = "";
                return true;
            }
            warning = "无法保存同步组凭据，请重试";
        } catch (Exception e) {
            warning = "Android Keystore 无法加密同步组凭据，请解锁设备后重试";
        }
        return false;
    }
}
