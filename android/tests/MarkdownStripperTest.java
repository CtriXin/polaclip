import io.github.ctrixin.polaclip.MarkdownStripper;

public class MarkdownStripperTest {
    static int pass = 0, fail = 0;

    static void eq(String in, String want, String name) {
        String got = MarkdownStripper.strip(in);
        boolean ok = want.equals(got);
        if (ok) pass++; else fail++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : "\n   in : " + esc(in) + "\n   got: " + esc(got) + "\n   want: " + esc(want)));
    }

    static void check(boolean ok, String name) {
        if (ok) pass++; else fail++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
    }

    static String esc(String s) { return s.replace("\n", "\\n").replace("\t", "\\t"); }

    public static void main(String[] a) {
        eq("**bold** and __also bold__", "bold and also bold", "bold (** and __)");
        eq("*italic* and _italic_", "italic and italic", "italic (* and _)");
        eq("***both***", "both", "bold+italic");
        eq("~~gone~~ text", "gone text", "strikethrough");
        eq("use `npm i` now", "use npm i now", "inline code keeps content");
        eq("run ``a ` b`` ok", "run a ` b ok", "double-backtick code span");
        eq("### Title\nbody", "Title\nbody", "heading");
        eq("# Top #\n###### Deep", "Top\nDeep", "heading with closing hashes / h6");
        eq("price is 5 \\* 3 \\_ok\\_ \\#1", "price is 5 * 3 _ok_ #1", "backslash escapes become literals");
        eq("\\*\\*not bold\\*\\*", "**not bold**", "escaped bold markers are not stripped");
        eq("see [the docs](https://example.com/a_b) now", "see the docs now", "link keeps its text");
        eq("[](https://example.com)", "https://example.com", "empty link text falls back to url");
        eq("![logo](a.png) text", "logo text", "image keeps alt text");
        eq("<https://example.com/x>", "https://example.com/x", "autolink");
        eq("> quoted\n> > nested", "quoted\nnested", "blockquote markers");
        eq("```js\nconst a = **1**;\nlet _b_ = 2\n```\nafter **x**", "const a = **1**;\nlet _b_ = 2\nafter x", "fenced code kept verbatim, fences dropped");
        eq("~~~\nraw *x*\n~~~", "raw *x*", "tilde fence");
        eq("```\nunterminated *x*", "unterminated *x*", "unterminated fence keeps the rest verbatim");
        eq("| a | b |\n|---|:-:|\n| 1 | 2 |", "a\tb\n1\t2", "table -> tab separated rows");
        eq("text\n\n---\n\nmore", "text\n\nmore", "horizontal rule dropped");
        eq("- [ ] todo\n- [x] done", "☐ todo\n☑ done", "task list boxes");
        eq("1. one\n2. two\n- bullet", "1. one\n2. two\n- bullet", "plain lists are untouched");

        // must NOT be mangled
        eq("my_snake_case_name and file_name_v2", "my_snake_case_name and file_name_v2", "snake_case untouched");
        eq("2 * 3 * 4 = 24", "2 * 3 * 4 = 24", "spaced asterisks (math) untouched");
        eq("https://example.com/a_b_c?x=1*2", "https://example.com/a_b_c?x=1*2", "url untouched");
        eq("C:\\Users\\xin\\file.txt", "C:\\Users\\xin\\file.txt", "windows path untouched");
        eq("just plain text.", "just plain text.", "plain text unchanged");
        eq("", "", "empty");
        eq("中文 **加粗** 和 `代码` 以及 [链接](http://a.cn)", "中文 加粗 和 代码 以及 链接", "CJK mixed");
        eq("a\r\nb **c**", "a\nb c", "CRLF normalised");

        // idempotent
        String md = "## T\n**a** _b_ `c` [d](e) \\* f";
        String once = MarkdownStripper.strip(md);
        check(MarkdownStripper.strip(once).equals(once), "strip is idempotent: " + esc(once));

        // containsMarkdown drives the button
        check(MarkdownStripper.containsMarkdown("**bold**"), "containsMarkdown: bold");
        check(MarkdownStripper.containsMarkdown("`code`"), "containsMarkdown: code");
        check(MarkdownStripper.containsMarkdown("### Heading"), "containsMarkdown: heading");
        check(MarkdownStripper.containsMarkdown("5 \\* 3"), "containsMarkdown: escaped star");
        check(MarkdownStripper.containsMarkdown("[t](http://x.y)"), "containsMarkdown: link");
        check(!MarkdownStripper.containsMarkdown("plain text, snake_case and 2 * 3"), "containsMarkdown: plain text is false");
        check(!MarkdownStripper.containsMarkdown("https://example.com/a_b_c"), "containsMarkdown: bare url is false");
        check(!MarkdownStripper.containsMarkdown(null) && !MarkdownStripper.containsMarkdown("   "), "containsMarkdown: null / blank");

        System.out.println(pass + " passed, " + fail + " failed");
        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }
}
