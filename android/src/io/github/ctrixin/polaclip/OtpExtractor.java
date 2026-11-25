package io.github.ctrixin.polaclip;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Pulls a 4-8 digit verification code out of an SMS / app notification body.
 * Pure Java (no Android deps) so it can be unit-tested on a plain JVM.
 */
public final class OtpExtractor {
    private static final String KW =
            "(?:验证码|校验码|动态码|动态密码|确认码|安全码|授权码|登录码|"
            + "verification\\s*code|security\\s*code|confirmation\\s*code|login\\s*code|one[-\\s]?time\\s*(?:password|passcode|code|pin)|"
            + "passcode|otp|code|pin)";
    private static final String NUM = "(?<![0-9])([0-9]{4,8})(?![0-9])";

    /** "验证码：123456" / "code is 123456" — keyword first, digits within a short window. */
    private static final Pattern KEYWORD_THEN_CODE =
            Pattern.compile(KW + "[^0-9\\n]{0,24}" + NUM, Pattern.CASE_INSENSITIVE);
    /** "123456 是您的验证码" / "123456 is your verification code" — digits first. */
    private static final Pattern CODE_THEN_KEYWORD =
            Pattern.compile(NUM + "[^0-9\\n]{0,24}" + KW, Pattern.CASE_INSENSITIVE);

    private OtpExtractor() {}

    /** @return the code, or null when the text does not look like a verification message. */
    public static String extract(CharSequence text) {
        if (text == null || text.length() == 0 || text.length() > 600) return null;
        String s = text.toString();
        Matcher m = KEYWORD_THEN_CODE.matcher(s);
        if (m.find()) return m.group(1);
        m = CODE_THEN_KEYWORD.matcher(s);
        if (m.find()) return m.group(1);
        return null;
    }
}
