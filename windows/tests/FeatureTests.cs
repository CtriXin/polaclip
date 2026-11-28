using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Text;
using PolaClip;

/// Unit tests for MarkdownStripper and PinboardStore. Run from ZipperTest.Main (tools/run-tests.sh).
/// (Protocol v3 crypto lives in V3VectorsTests / V3EngineTests / V3RelayInteropTests.)
static class FeatureTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    sealed class MemVault : IPinboardVault
    {
        public byte[] Data;
        public byte[] LoadBytes() { return Data; }
        public void SaveBytes(byte[] plainUtf8) { Data = (byte[])plainUtf8.Clone(); }
    }

    public static int Run()
    {
        failures = 0;
        MarkdownTests();
        PinboardTests();
        HistoryDedupTests();
        return failures;
    }

    static void HistoryDedupTests()
    {
        var history = new List<string>();
        Func<string, string> key = value => HistoryDedup.ContentKey(value, value, null);
        HistoryDedup.Promote(history, "A", key, 60);
        HistoryDedup.Promote(history, "B", key, 60);
        HistoryDedup.Promote(history, "A", key, 60);
        Check(history.Count == 2 && history[0] == "A" && history[1] == "B",
            "History: A -> B -> A promotes A to the top without duplicates");

        Check(HistoryDedup.NormalizeText("  A\r\nB\rC  ") == "A\nB\nC",
            "History: text dedup normalizes line endings and outer whitespace");
    }

    static void MarkdownTests()
    {
        Check(MarkdownStripper.LooksLikeMarkdown("# Title\n**bold**"), "Markdown: detects headings & bold");
        Check(!MarkdownStripper.LooksLikeMarkdown("plain text with snake_case_var"), "Markdown: ignores plain prose & snake_case");

        string src = "# Heading ##\n\n> Quoted **bold** and *italic* and ~~gone~~\n- [x] Done task\n- [ ] Open task\n- Bullet [PolaClip](https://example.com) with `code_val`\n\n```csharp\nint x = 1;\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\nEscaped \\*star\\*";
        string clean = MarkdownStripper.Strip(src);
        Check(clean.Contains("Heading") && !clean.Contains("# Heading"), "Markdown: strips ATX heading hashes");
        Check(clean.Contains("Quoted bold and italic and gone") && !clean.Contains("**") && !clean.Contains("~~"), "Markdown: strips quote prefix and emphasis");
        Check(clean.Contains("☑ Done task") && clean.Contains("☐ Open task"), "Markdown: converts task checkboxes");
        Check(clean.Contains("• Bullet PolaClip with code_val") && !clean.Contains("https://example.com"), "Markdown: converts bullets, links, and inline code");
        Check(clean.Contains("int x = 1;") && !clean.Contains("```"), "Markdown: unwraps code fences keeping code body");
        Check(clean.Contains("A  B") && clean.Contains("1  2") && !clean.Contains("|---|"), "Markdown: simplifies tables and drops separator row");
        Check(clean.Contains("Escaped *star*"), "Markdown: restores backslash-escaped punctuation");
        string inlineTbl = "要素自查：| 要素 | 状态 | |---|---| | CPA ≤ 45 | ✅ > 45 复盘 || 预算 | 6 万 |";
        Check(MarkdownStripper.LooksLikeMarkdown(inlineTbl), "Markdown: detects inline flattened table");
        string cleanTbl = MarkdownStripper.Strip(inlineTbl);
        Check(!cleanTbl.Contains("|---|") && cleanTbl.Contains("要素  状态") && cleanTbl.Contains("CPA ≤ 45  ✅ > 45 复盘") && cleanTbl.Contains("预算  6 万"), "Markdown: cleans inline flattened table preserving > operator");
        Check(MarkdownStripper.LooksLikeMarkdown("3. **同步进度...") && MarkdownStripper.Strip("3. **同步进度...") == "3. 同步进度...", "Markdown: detects and strips truncated bold");
    }

    static void PinboardTests()
    {
        var vault = new MemVault();
        var pb = new PinboardStore(vault);
        Check(pb.Groups.Count == 2 && pb.Groups[0].Name == "常用" && pb.Groups[1].Name == "密钥", "Pinboard: initializes built-in 常用 & 密钥 groups");

        var custom = pb.AddGroup("工作", "#2BB673");
        Check(custom != null && pb.Groups.Count == 3, "Pinboard: adds custom group");
        Check(pb.AddGroup("最近", "#3D8FFF") == null && pb.AddGroup("工作", "#3D8FFF") == null, "Pinboard: rejects duplicate or reserved '最近' group");

        var p1 = pb.Pin("hello world\nsecond line", "", "工作", "Notepad", false);
        Check(p1 != null && p1.Title == "hello world" && pb.CountIn("工作") == 1, "Pinboard: pins item with suggested first-line title");

        // Falbe audit #4: secret default title MUST NOT contain characters from secret body
        var sec = pb.Pin("sk-proj-SUPERSECRET9876543210", "", "密钥", "Browser", true);
        Check(sec != null && !sec.Title.Contains("sk-") && !sec.Title.Contains("SUPER") && !sec.Title.Contains("9876"), "Pinboard: secret default title never leaks secret characters");

        // Reload from persisted vault
        var pb2 = new PinboardStore(vault);
        Check(pb2.Groups.Count == 3 && pb2.CountIn("工作") == 1 && pb2.CountIn("密钥") == 1, "Pinboard: persists and reloads groups + items cleanly");

        // Rename & move & delete custom group (items fall back to 常用)
        Check(pb2.RenameItem(p1.Id, "新标题") && pb2.FindItem(p1.Id).Title == "新标题", "Pinboard: renames item");
        Check(pb2.DeleteGroup(custom.Id) && pb2.CountIn("常用") == 1, "Pinboard: deleting custom group moves its items to 常用");
        Check(!pb2.DeleteGroup(pb2.Groups[0].Id), "Pinboard: refuses to delete built-in group");
    }
}
