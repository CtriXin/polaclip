package io.github.ctrixin.polaclip;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Pulls a 4-8 digit verification code out of an SMS / app notification body.
 * Pure Java (no Android deps) so it can be unit-tested on a plain JVM.
 *
 * <p>False positives are expensive (a code is pushed to every paired device), so the rules are strict:
 * <ul>
 *   <li>an explicit OTP keyword must sit right next to the digits (验证码 / verification code / OTP …);</li>
 *   <li>a weak keyword ("code", "PIN", "密码") only counts when the message also has login / verify context;</li>
 *   <li>the digits must be a standalone 4-8 digit run (no letters, '-', '.', '/', ':' glued on, except "G-123456");</li>
 *   <li>a run introduced by 尾号 / 卡号 / 单号 / 订单 / 邮编 / 电话 / tracking / order / zip … is never a code;</li>
 *   <li>logistics / bank / order notifications without an explicit OTP keyword are ignored entirely.</li>
 * </ul>
 */
public final class OtpExtractor {
    /** Explicit: these words alone make a message a verification message. */
    private static final String STRONG =
            "(?:验证码|校验码|动态码|动态密码|确认码|安全码|授权码|登录码|短信码|认证码|驗證碼|"
            + "verification\\s*code|security\\s*code|confirmation\\s*code|login\\s*code|sign[-\\s]?in\\s*code|"
            + "auth(?:entication|orization)?\\s*code|access\\s*code|one[-\\s]?time\\s*(?:password|passcode|code|pin)|"
            + "passcode|otp|2fa\\s*code)";
    /** Weak: "code" / "PIN" / "密码" are only trusted together with {@link #CONTEXT}. */
    private static final String WEAK = "(?:code|pin|密码)";
    private static final String KW = "(?:" + STRONG + "|" + WEAK + ")";
    private static final Pattern STRONG_P = Pattern.compile(STRONG, Pattern.CASE_INSENSITIVE);
    private static final Pattern CONTEXT = Pattern.compile(
            "(?:登录|登陆|验证|注册|身份|有效期|分钟内有效|请勿泄露|切勿|勿告诉|"
            + "sign\\s*in|log\\s*in|login|verify|verification|expires?|valid\\s+for|do\\s+not\\s+share|don't\\s+share|never\\s+share|"
            + "account|two[-\\s]?factor|2fa)", Pattern.CASE_INSENSITIVE);

    private static final String NUM = "(?<![0-9])([0-9]{4,8})(?![0-9])";
    /** "验证码：123456" / "code is 123456" — keyword first, digits within a short window. */
    private static final Pattern KEYWORD_THEN_CODE =
            Pattern.compile("(" + KW + ")[^0-9\\n]{0,16}?" + NUM, Pattern.CASE_INSENSITIVE);
    /** "123456 是您的验证码" / "123456 is your verification code" — digits first. */
    private static final Pattern CODE_THEN_KEYWORD =
            Pattern.compile(NUM + "[^0-9\\n]{0,24}?(" + KW + ")", Pattern.CASE_INSENSITIVE);

    /** Words that, right before the digits, mean "this number is NOT a code". */
    private static final Pattern NEG_BEFORE = Pattern.compile(
            "(?:尾号|末四位|末4位|后四位|卡号|账号|帐号|单号|运单|快递|订单|物流|包裹|邮编|邮政编码|电话|手机|号码|热线|客服|工号|房间|座位|车次|航班|"
            + "取件码|提货码|取餐号|排队号|金额|余额|消费|支付|"
            + "ending(?:\\s+in)?|card|acct|account\\s*(?:no|number|#)|tracking|order|parcel|shipment|zip|postal|postcode|"
            + "phone|tel|call|ext|room|flight|invoice|ref(?:erence)?|no\\.|#)[^0-9\\n]{0,6}$", Pattern.CASE_INSENSITIVE);
    /** Units right after the digits ("2024年", "5000元", "1234 USD") — amounts / dates / counts are never codes. */
    private static final Pattern NEG_AFTER = Pattern.compile(
            "^\\s*(?:年|月|日|号|元|块|分钟|小时|天|次|件|个|人|%|usd|rmb|cny|kg|km|mb|gb)", Pattern.CASE_INSENSITIVE);

    private OtpExtractor() {}

    /** @return the code, or null when the text does not look like a verification message. */
    public static String extract(CharSequence text) {
        if (text == null || text.length() == 0 || text.length() > 600) return null;
        String s = text.toString();
        boolean context = CONTEXT.matcher(s).find();
        String hit = scan(KEYWORD_THEN_CODE.matcher(s), s, 2, 1, context);
        if (hit != null) return hit;
        return scan(CODE_THEN_KEYWORD.matcher(s), s, 1, 2, context);
    }

    private static String scan(Matcher m, String s, int numGroup, int kwGroup, boolean context) {
        while (m.find()) {
            String kw = m.group(kwGroup);
            boolean strong = STRONG_P.matcher(kw).matches();
            if (!strong && !context) continue;
            int start = m.start(numGroup), end = m.end(numGroup);
            if (!standalone(s, start, end)) continue;
            String before = s.substring(Math.max(0, start - 10), start);
            if (NEG_BEFORE.matcher(before).find()) continue;
            if (NEG_AFTER.matcher(s.substring(end, Math.min(s.length(), end + 4))).find()) continue;
            // a weak "code" keyword may itself be part of "zip code" / "promo code" / "error code"
            if (!strong && weakKeywordIsNegative(s, m.start(kwGroup))) continue;
            return m.group(numGroup);
        }
        return null;
    }

    private static final Pattern WEAK_NEG_PREFIX = Pattern.compile(
            "(?:zip|postal|post|area|country|promo|promotion|coupon|discount|error|status|tracking|order|product|item|"
            + "sku|bar|qr|source|dial|region|access\\s+door|door|gift|referral|invite|voucher|取件|优惠|邀请|兑换|区号|邮政)\\s*$",
            Pattern.CASE_INSENSITIVE);

    private static boolean weakKeywordIsNegative(String s, int kwStart) {
        String before = s.substring(Math.max(0, kwStart - 16), kwStart);
        return WEAK_NEG_PREFIX.matcher(before).find();
    }

    /** No letters / separators glued to the digits ("SF1234567", "6-3-2201", "3.1415", "10:30", "2024/11"). */
    private static boolean standalone(String s, int start, int end) {
        if (start > 0) {
            char p = s.charAt(start - 1);
            if (Character.isLetter(p) && p < 0x80) return false;
            if (p == '.' || p == '/' || p == ':' || p == '+' || p == '*' || p == '#' || p == '¥' || p == '$') return false;
            if (p == '-') {
                // "G-123456" (Google style) is a code; "6-3-2201" / "400-820-8820" are not.
                boolean google = start >= 2 && Character.isUpperCase(s.charAt(start - 2))
                        && (start < 3 || !Character.isLetterOrDigit(s.charAt(start - 3)));
                if (!google) return false;
            }
        }
        if (end < s.length()) {
            char n = s.charAt(end);
            if (Character.isLetter(n) && n < 0x80) return false;
            if (n == '-' || n == '/' || n == '*' || n == '%') return false;
            if ((n == '.' || n == ':' || n == ',') && end + 1 < s.length() && Character.isDigit(s.charAt(end + 1))) return false;
        }
        return true;
    }
}
