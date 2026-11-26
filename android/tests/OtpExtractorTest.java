import io.github.ctrixin.polaclip.OtpExtractor;
import io.github.ctrixin.polaclip.SecretDetector;

/** Plain-JVM check:  javac -d /tmp/o src/io/github/ctrixin/polaclip/{OtpExtractor,SecretDetector}.java tests/OtpExtractorTest.java && java -cp /tmp/o OtpExtractorTest */
public class OtpExtractorTest {
    static int fail = 0;
    static void eq(String in, String want) {
        String got = OtpExtractor.extract(in);
        boolean ok = want == null ? got == null : want.equals(got);
        if (!ok) { fail++; System.out.println("FAIL [" + in + "] want=" + want + " got=" + got); }
    }
    public static void main(String[] a) {
        eq("【某某银行】您的验证码为 482913，5分钟内有效，请勿泄露", "482913");
        eq("验证码：1234", "1234");
        eq("动态码 87654321 用于登录", "87654321");
        eq("Your verification code is 305912. Do not share.", "305912");
        eq("G-445566 is your Google verification code", "445566");
        eq("Use code 998877 to sign in", "998877");
        eq("123456是您的校验码", "123456");
        eq("Your OTP: 7788", "7788");
        eq("您尾号1234的卡消费200元", null);
        eq("快递已到，取件码 6-3-2201", null);
        eq("Call me at 13800138000 tonight", null);
        eq("验证码 123456789 过长", null);
        eq("明天下午3点开会", null);
        // ---- positives that must keep working
        eq("【银行】您尾号1234的卡本次验证码为 567890，请勿泄露", "567890");
        eq("Your Apple ID code is: 482913. Don't share it with anyone.", "482913");
        eq("Your login code: 7788 (expires in 10 minutes)", "7788");
        eq("【美团】登录验证码 2468，5分钟内有效", "2468");
        eq("[Steam] Your sign-in code is 90817", "90817");
        eq("PIN 4821 to verify your account", "4821");
        eq("One-time password 55667788", "55667788");
        // ---- negatives: logistics / postal / orders / phone fragments / card last-4 (OTP false positives)
        eq("【顺丰速运】您的快递单号 SF1234567 已签收", null);
        eq("您的运单号 75312345 已发出", null);
        eq("订单号 20241125 已发货，预计明天送达", null);
        eq("包裹已到驿站，取件码 6-3-2201，请凭码取件", null);
        eq("邮编 518000 广东省深圳市", null);
        eq("zip code 10001 New York", null);
        eq("Your order #45678 has shipped. Tracking code 99887766", null);
        eq("Promo code 2025 gets you 20% off", null);
        eq("Error code 4040: please retry", null);
        eq("您尾号 6789 的银行卡消费 128.00 元", null);
        eq("Card ending in 4321 was charged $25.00", null);
        eq("客服电话 95588，号码 0755-8820", null);
        eq("请致电 400-820-8820 或 13800138000", null);
        eq("双十一 2024年 大促，满 3000 元减 300", null);
        eq("Your code 2024 promo ends soon", null);
        eq("Meeting room 1203 at 10:30", null);
        if (!SecretDetector.looksSecret("sk-abcdEFGH1234567890abcd")) { fail++; System.out.println("FAIL secret sk"); }
        if (!SecretDetector.looksSecret("password: hunter2!x")) { fail++; System.out.println("FAIL secret pwd"); }
        if (SecretDetector.looksSecret("hello world this is text")) { fail++; System.out.println("FAIL secret false-positive"); }
        if (!SecretDetector.looksSecret(new String(new char[]{65,65,126,114,88,76,46,54,84,53,48,94,85,71,79}))) { fail++; System.out.println("FAIL strong password"); }
        if (SecretDetector.looksSecret("Aa1!" + "Aa1!")) { fail++; System.out.println("FAIL low entropy password"); }
        if (SecretDetector.looksSecret("Ab1!Name.png") || SecretDetector.looksSecret("C:\\Ab1!Name.png")) { fail++; System.out.println("FAIL filename or path"); }
        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }
}
