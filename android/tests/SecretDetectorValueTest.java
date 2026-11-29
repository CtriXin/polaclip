import io.github.ctrixin.polaclip.SecretDetector;
public class SecretDetectorValueTest {
    public static void main(String[] args) {
        if (!"abc123".equals(SecretDetector.extractSecretValue("password: abc123"))) throw new AssertionError();
        if (!"sk-test_1234567890123456".equals(SecretDetector.extractSecretValue("use sk-test_1234567890123456"))) throw new AssertionError();
        if (SecretDetector.looksSecret("中文描述1234567890ABC")) throw new AssertionError("unicode false positive");
        if (SecretDetector.looksSecret("mcp:123e4567-e89b-12d3-a456-426614174000")) throw new AssertionError("uuid false positive");
        System.out.println("ALL PASS");
    }
}
