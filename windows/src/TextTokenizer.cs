using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace PolaClip
{
    /// Tokenizer used by the Windows Big-Bang note. It deliberately keeps the
    /// algorithm small and deterministic so it can also run in the test runner.
    static class TextTokenizer
    {
        public static IList<string> Tokenize(string text, bool characterMode)
        {
            return characterMode ? CharacterTokens(text) : WordTokens(text);
        }

        public static IList<string> WordTokens(string text)
        {
            var result = new List<string>();
            if (string.IsNullOrEmpty(text)) return result;

            var word = new StringBuilder();
            Action flush = delegate
            {
                if (word.Length > 0)
                {
                    result.Add(word.ToString());
                    word.Length = 0;
                }
            };

            for (int i = 0; i < text.Length; i++)
            {
                char c = text[i];
                if (char.IsWhiteSpace(c))
                {
                    flush();
                    continue;
                }
                if (IsAsciiWord(c))
                {
                    word.Append(c);
                    continue;
                }

                flush();
                if (char.IsHighSurrogate(c) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]))
                {
                    result.Add(new string(new[] { c, text[++i] }));
                }
                else
                {
                    result.Add(c.ToString());
                }
            }
            flush();
            return result;
        }

        public static IList<string> CharacterTokens(string text)
        {
            var result = new List<string>();
            if (string.IsNullOrEmpty(text)) return result;
            int[] starts = StringInfo.ParseCombiningCharacters(text);
            for (int i = 0; i < starts.Length; i++)
            {
                int start = starts[i];
                int end = i + 1 < starts.Length ? starts[i + 1] : text.Length;
                string token = text.Substring(start, end - start);
                if (!string.IsNullOrWhiteSpace(token)) result.Add(token);
            }
            return result;
        }

        public static string SmartJoin(IEnumerable<string> tokens)
        {
            if (tokens == null) return "";
            var result = new StringBuilder();
            string previous = null;
            foreach (string raw in tokens)
            {
                string token = raw ?? "";
                if (token.Length == 0) continue;
                if (ShouldInsertSpace(previous, token)) result.Append(' ');
                result.Append(token);
                previous = token;
            }
            return result.ToString();
        }

        static bool IsAsciiWord(char c)
        {
            return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                   (c >= '0' && c <= '9') || c == '_' || c == '-' ||
                   c == '.' || c == '/' || c == ':' || c == '@';
        }

        static bool ShouldInsertSpace(string previous, string current)
        {
            if (string.IsNullOrEmpty(previous) || string.IsNullOrEmpty(current)) return false;
            char a = previous[previous.Length - 1];
            char b = current[0];
            bool leftWord = IsAsciiWord(a);
            bool rightWord = IsAsciiWord(b);
            return leftWord && rightWord;
        }
    }
}
