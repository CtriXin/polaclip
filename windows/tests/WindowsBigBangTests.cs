using System;
using System.Linq;
using PolaClip;

static class WindowsBigBangTests
{
    static int failures;

    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) failures++;
    }

    public static int Run()
    {
        var words = TextTokenizer.WordTokens("你好 world 42");
        Check(words.SequenceEqual(new[] { "你", "好", "world", "42" }), "tokenizer: CJK, English and numbers");
        var chars = TextTokenizer.CharacterTokens("Á好");
        Check(chars.Count == 2 && chars[0] == "Á" && chars[1] == "好", "tokenizer: combining character stays together");
        Check(TextTokenizer.SmartJoin(new[] { "hello", "world", "你", "好" }) == "hello world你好", "tokenizer: smart joiner");
        Check(Secrets.ExtractOtp("验证码： 482913") == "482913", "secrets: labelled OTP");
        Check(Secrets.ExtractOtp("请使用 482913 登录") == "482913", "secrets: standalone ASCII OTP");
        Check(Secrets.ExtractOtp("id=550e8400-e29b-41d4-a716-446655440000") == null, "secrets: UUID is not an OTP");
        Check(Secrets.ExtractSecretValue("password: hunter2") == "hunter2", "secrets: labelled payload");
        Check(Secrets.ExtractSecretValue("urn:uuid:550e8400-e29b-41d4-a716-446655440000") == null, "secrets: namespaced UUID false positive");
        Check(Secrets.ExtractSecretValue("https://example.com/token") == null, "secrets: URL false positive");
        return failures;
    }
}
