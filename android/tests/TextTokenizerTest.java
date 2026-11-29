import io.github.ctrixin.polaclip.TextTokenizer;
import java.util.Arrays;
public class TextTokenizerTest {
    public static void main(String[] args) {
        if (!TextTokenizer.tokenize("你好 world 123", false).equals(Arrays.asList("你好", "world", "123"))) throw new AssertionError();
        if (!TextTokenizer.join(Arrays.asList("你好", "world", "123")).equals("你好world 123")) throw new AssertionError();
        if (!TextTokenizer.tokenize("中 A1", true).equals(Arrays.asList("中", "A", "1"))) throw new AssertionError();
        if (!TextTokenizer.join(Arrays.asList("A", "1"), true).equals("A1")) throw new AssertionError("character join");
        System.out.println("ALL PASS");
    }
}
