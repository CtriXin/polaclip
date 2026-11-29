package io.github.ctrixin.polaclip;

import java.text.BreakIterator;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

public final class TextTokenizer {
    private TextTokenizer() {}
    public static List<String> tokenize(String text, boolean characters) {
        List<String> out = new ArrayList<>();
        if (text == null) return out;
        if (characters) {
            text.codePoints().filter(c -> !Character.isWhitespace(c)).forEach(c -> out.add(new String(Character.toChars(c))));
        } else {
            BreakIterator words = BreakIterator.getWordInstance(Locale.CHINA);
            words.setText(text);
            int start = words.first();
            for (int end = words.next(); end != BreakIterator.DONE; start = end, end = words.next()) {
                String token = text.substring(start, end);
                if (!token.trim().isEmpty()) out.add(token);
            }
        }
        return out;
    }
    public static String join(List<String> tokens) {
        StringBuilder out = new StringBuilder();
        for (String token : tokens) {
            if (token.isEmpty()) continue;
            if (out.length() > 0 && latin(out.charAt(out.length() - 1)) && latin(token.charAt(0))) out.append(' ');
            out.append(token);
        }
        return out.toString();
    }
    private static boolean latin(char c) { return c < 128 && Character.isLetterOrDigit(c); }
    public static String join(List<String> tokens, boolean characters) {
        if (!characters) return join(tokens);
        StringBuilder out = new StringBuilder(); for (String token : tokens) out.append(token); return out.toString();
    }
}
