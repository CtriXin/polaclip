using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;

namespace PolaClip
{
    /// Turns Markdown (from ChatGPT, Notion, GitHub...) into clean plain text
    /// suitable for pasting into WeChat, Feishu or email: strips headings, quotes,
    /// code fences, emphasis, links and backslash escapes while keeping readable lists.
    static class MarkdownStripper
    {
        static readonly Regex[] Detectors = new[]
        {
            new Regex(@"^[ \t]{0,3}#{1,6}[ \t]+\S", RegexOptions.Multiline | RegexOptions.CultureInvariant),
            new Regex(@"\*\*[^*\n]+?\*\*", RegexOptions.CultureInvariant),
            new Regex(@"(?<!\w)__[^_\n]+?__(?!\w)", RegexOptions.CultureInvariant),
            new Regex(@"(?<![\w*\\])\*(?![\s*])[^*\n]+?(?<![\s\\])\*(?![\w*])", RegexOptions.CultureInvariant),
            new Regex(@"~~[^~\n]+?~~", RegexOptions.CultureInvariant),
            new Regex(@"^[ \t]*(```|~~~)", RegexOptions.Multiline | RegexOptions.CultureInvariant),
            new Regex(@"`[^`\n]+`", RegexOptions.CultureInvariant),
            new Regex(@"!?\[[^\]\n]+\]\([^)\s]+(?:\s+""[^""]*"")?\)", RegexOptions.CultureInvariant),
            new Regex(@"\\[*_`#\[\]()>~|!+\-.{}]", RegexOptions.CultureInvariant),
            new Regex(@"^[ \t]{0,3}>[ \t]", RegexOptions.Multiline | RegexOptions.CultureInvariant)
        };

        const string Escapable = "\\`*_{}[]()#+-.!>~|<\"'";
        const int PlaceholderBase = 0xE000;

        static readonly Regex HorizontalRuleRe = new Regex(@"^[ \t]{0,3}([-*_])([ \t]*\1){2,}[ \t]*$", RegexOptions.CultureInvariant);
        static readonly Regex TableSepRe = new Regex(@"^[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*(\|[ \t]*:?-{3,}:?[ \t]*)+\|?[ \t]*$", RegexOptions.CultureInvariant);
        static readonly Regex QuotePrefixRe = new Regex(@"^[ \t]{0,3}>[ \t]?", RegexOptions.CultureInvariant);
        static readonly Regex HeadingPrefixRe = new Regex(@"^[ \t]{0,3}#{1,6}([ \t]+|$)", RegexOptions.CultureInvariant);
        static readonly Regex HeadingSuffixRe = new Regex(@"[ \t]+#+[ \t]*$", RegexOptions.CultureInvariant);
        static readonly Regex BulletRe = new Regex(@"^([ \t]*)[-*+][ \t]+(\[([ xX])\][ \t]+)?", RegexOptions.CultureInvariant);
        static readonly Regex TrailingSpaceRe = new Regex(@"[ \t]+$", RegexOptions.CultureInvariant);
        static readonly Regex CodeSpanRe = new Regex(@"(`+)(.+?)\1", RegexOptions.CultureInvariant);

        sealed class InlineRule
        {
            public Regex Pattern;
            public string Replacement;
        }

        static readonly InlineRule[] InlineRules = new[]
        {
            new InlineRule { Pattern = new Regex(@"!\[([^\]]*)\]\([^)]*\)", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"\[([^\]]+)\]\([^)\s]+(?:\s+""[^""]*"")?\)", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"\[\]\(([^)\s]+)\)", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"<((?:https?|mailto):[^>\s]+)>", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"\*\*(?=\S)(.+?)(?<=\S)\*\*", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"(?<!\w)__(?=\S)(.+?)(?<=\S)__(?!\w)", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"~~(?=\S)(.+?)(?<=\S)~~", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"(?<![\w*])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?![\w*])", RegexOptions.CultureInvariant), Replacement = "$1" },
            new InlineRule { Pattern = new Regex(@"(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])", RegexOptions.CultureInvariant), Replacement = "$1" }
        };

        /// True when text carries Markdown formatting worth stripping.
        public static bool LooksLikeMarkdown(string text)
        {
            if (string.IsNullOrEmpty(text) || text.Length > 2000000) return false;
            for (int i = 0; i < Detectors.Length; i++)
                if (Detectors[i].IsMatch(text)) return true;
            return false;
        }

        public static string Strip(string text)
        {
            if (string.IsNullOrEmpty(text)) return "";
            string normalized = text.Replace("\r\n", "\n").Replace("\r", "\n");
            string[] lines = normalized.Split('\n');
            var output = new List<string>();
            string fence = null;

            for (int idx = 0; idx < lines.Length; idx++)
            {
                string raw = lines[idx];
                string trimmed = raw.Trim(' ', '\t');
                if (fence != null)
                {
                    if (trimmed.Length >= fence.Length && AllSameChar(trimmed, fence[0]))
                        fence = null;
                    else
                        output.Add(raw);
                    continue;
                }
                if (trimmed.StartsWith("```", StringComparison.Ordinal) || trimmed.StartsWith("~~~", StringComparison.Ordinal))
                {
                    fence = LeadingRun(trimmed, trimmed[0]);
                    continue;
                }
                string stripped = StripBlock(raw);
                if (stripped != null) output.Add(stripped);
            }

            var tidy = new List<string>();
            for (int i = 0; i < output.Count; i++)
            {
                string line = TrailingSpaceRe.Replace(output[i], "");
                if (line.Length == 0 && (tidy.Count == 0 || tidy[tidy.Count - 1].Length == 0)) continue;
                tidy.Add(line);
            }
            while (tidy.Count > 0 && tidy[tidy.Count - 1].Length == 0)
                tidy.RemoveAt(tidy.Count - 1);
            return string.Join("\n", tidy.ToArray());
        }

        static bool AllSameChar(string s, char ch)
        {
            if (s.Length == 0) return false;
            for (int i = 0; i < s.Length; i++)
                if (s[i] != ch) return false;
            return true;
        }

        static string LeadingRun(string s, char ch)
        {
            int n = 0;
            while (n < s.Length && s[n] == ch) n++;
            return s.Substring(0, n);
        }

        static string StripBlock(string raw)
        {
            string line = raw;
            if (HorizontalRuleRe.IsMatch(line)) return "";
            if (TableSepRe.IsMatch(line)) return null;

            while (QuotePrefixRe.IsMatch(line))
                line = QuotePrefixRe.Replace(line, "", 1);

            if (HeadingPrefixRe.IsMatch(line))
            {
                line = HeadingPrefixRe.Replace(line, "", 1);
                line = HeadingSuffixRe.Replace(line, "");
            }

            Match bm = BulletRe.Match(line);
            if (bm.Success)
            {
                string indent = bm.Groups[1].Value;
                Group boxGroup = bm.Groups[3];
                string mark = !boxGroup.Success ? "• " : (boxGroup.Value == " " ? "☐ " : "☑ ");
                line = indent + mark + line.Substring(bm.Length);
            }

            string t = line.Trim(' ', '\t');
            if (t.Length > 1 && t[0] == '|' && t[t.Length - 1] == '|')
            {
                string inner = t.Substring(1, t.Length - 2);
                string[] cells = inner.Split('|');
                for (int i = 0; i < cells.Length; i++) cells[i] = cells[i].Trim(' ', '\t');
                line = string.Join("  ", cells);
            }

            return StripInline(line);
        }

        public static string StripInline(string line)
        {
            var hidden = new StringBuilder(line.Length);
            int i = 0;
            while (i < line.Length)
            {
                if (line[i] == '\\' && i + 1 < line.Length)
                {
                    int escIdx = Escapable.IndexOf(line[i + 1]);
                    if (escIdx >= 0)
                    {
                        hidden.Append((char)(PlaceholderBase + escIdx));
                        i += 2;
                        continue;
                    }
                }
                hidden.Append(line[i]);
                i++;
            }

            var result = new StringBuilder();
            string rest = hidden.ToString();
            while (true)
            {
                Match m = CodeSpanRe.Match(rest);
                if (!m.Success)
                {
                    result.Append(Restore(Unwrap(rest), false));
                    break;
                }
                result.Append(Restore(Unwrap(rest.Substring(0, m.Index)), false));
                string code = m.Groups[2].Value;
                if (code.Length > 2 && code[0] == ' ' && code[code.Length - 1] == ' ')
                    code = code.Substring(1, code.Length - 2);
                result.Append(Restore(code, true));
                rest = rest.Substring(m.Index + m.Length);
            }
            return result.ToString();
        }

        static string Unwrap(string s)
        {
            string cur = s;
            for (int i = 0; i < InlineRules.Length; i++)
                cur = InlineRules[i].Pattern.Replace(cur, InlineRules[i].Replacement);
            return cur;
        }

        static string Restore(string s, bool keepBackslash)
        {
            var sb = new StringBuilder(s.Length);
            for (int i = 0; i < s.Length; i++)
            {
                int v = s[i];
                if (v >= PlaceholderBase && v < PlaceholderBase + Escapable.Length)
                {
                    if (keepBackslash) sb.Append('\\');
                    sb.Append(Escapable[v - PlaceholderBase]);
                }
                else
                {
                    sb.Append(s[i]);
                }
            }
            return sb.ToString();
        }
    }
}
