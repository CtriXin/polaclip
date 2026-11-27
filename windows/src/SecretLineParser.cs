using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;

namespace PolaClip
{
    sealed class SecretLine
    {
        public readonly string Label, RawLine, CopyValue;
        public SecretLine(string label, string raw, string value)
        {
            Label = label;
            RawLine = raw;
            CopyValue = value;
        }
    }

    static class SecretLineParser
    {
        static readonly Regex Prose = new Regex("[，。！？；（）【】《》]");
        static readonly Regex Columns = new Regex(@"\t+| {2,}");
        static readonly Regex EmbeddedUrl = new Regex(@"(?<=\s)(?:https?|ssh)://[^\s<>]+", RegexOptions.IgnoreCase);
        static readonly Regex Url = new Regex(@"^(?:https?|ssh)://", RegexOptions.IgnoreCase);
        static readonly Regex Label = new Regex(@"^([\p{L}\p{N}_ -]{1,24})\s*[:：=]\s*(\S.*)$");
        static readonly Regex Tuple = new Regex(@"^[!-~]{2,}[ ]+[!-~]{2,}(?:[ ]+[!-~]{2,})?$");

        public static List<SecretLine> Parse(string text)
        {
            var result = new List<SecretLine>();
            foreach (string line in Regex.Split(text ?? "", @"\r\n|\r|\n"))
            {
                if (Prose.IsMatch(line)) Add(result, line);
                else foreach (string cell in Columns.Split(line)) SplitCell(result, cell.Trim());
            }
            return result;
        }

        static void SplitCell(List<SecretLine> result, string cell)
        {
            int start = 0;
            foreach (Match match in EmbeddedUrl.Matches(cell))
            {
                if (cell.LastIndexOf("](", match.Index, StringComparison.Ordinal) >
                    cell.LastIndexOf(')', match.Index)) continue;
                string prefix = cell.Substring(start, match.Index - start).Trim();
                // A URL immediately following a label belongs to that field.
                if (Label.IsMatch(prefix + " x") && Regex.IsMatch(prefix, "[:：=]$")) continue;
                Add(result, prefix);
                Add(result, match.Value);
                start = match.Index + match.Length;
            }
            string rest = cell.Substring(start).Trim();
            if (!Url.IsMatch(rest) && !Label.IsMatch(rest) && !rest.Contains("](") && Tuple.IsMatch(rest))
            {
                string[] tokens = rest.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                if (Array.Exists(tokens, StrongToken))
                {
                    foreach (string token in tokens) Add(result, token);
                    return;
                }
            }
            Add(result, rest);
        }

        static bool StrongToken(string token)
        {
            int classes = (Regex.IsMatch(token, "[a-z]") ? 1 : 0) + (Regex.IsMatch(token, "[A-Z]") ? 1 : 0)
                + (Regex.IsMatch(token, "[0-9]") ? 1 : 0) + (Regex.IsMatch(token, "[^A-Za-z0-9]") ? 1 : 0);
            return classes >= 3 || Regex.IsMatch(token, "^(?:[0-9a-fA-F]{16,}|[A-Za-z0-9_+/=-]{20,})$") && classes >= 2;
        }

        static void Add(List<SecretLine> result, string raw)
        {
            raw = raw.Trim();
            if (raw.Length == 0) return;
            var match = Label.Match(raw);
            bool field = match.Success && !Url.IsMatch(raw) && !Prose.IsMatch(raw) && !match.Groups[2].Value.StartsWith("//", StringComparison.Ordinal);
            result.Add(field ? new SecretLine(match.Groups[1].Value.Trim(), raw, match.Groups[2].Value) : new SecretLine(null, raw, raw));
        }
    }

    enum StickyBurnOutcome { None, Line, Whole }

    sealed class StickyBurnState
    {
        public int Remaining { get; private set; }
        public StickyBurnState(int count) { Remaining = count; }

        public StickyBurnOutcome OnCopied(bool enabled, bool all)
        {
            if (!enabled || Remaining == 0) return StickyBurnOutcome.None;
            if (all) Remaining = 0;
            else Remaining--;
            return Remaining == 0 ? StickyBurnOutcome.Whole : StickyBurnOutcome.Line;
        }
    }

    static class StickySettings
    {
        public const string AutoBurnKey = "StickyAutoBurnOnCopy";
        public static bool GetAutoBurn(IKeyValueStore store) { return store.GetString(AutoBurnKey) == "1"; }
        public static void SetAutoBurn(IKeyValueStore store, bool enabled) { store.SetString(AutoBurnKey, enabled ? "1" : "0"); }
    }
}
