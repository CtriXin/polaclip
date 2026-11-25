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
        if (!SecretDetector.looksSecret("sk-abcdEFGH1234567890abcd")) { fail++; System.out.println("FAIL secret sk"); }
        if (!SecretDetector.looksSecret("password: hunter2!x")) { fail++; System.out.println("FAIL secret pwd"); }
        if (SecretDetector.looksSecret("hello world this is text")) { fail++; System.out.println("FAIL secret false-positive"); }
        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }
}
