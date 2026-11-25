package io.github.ctrixin.polaclip;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Turns Markdown into the plain text a person would have typed (pure Java, JVM-testable) — the
 * 「去 Markdown 复制」 action. Code spans / fenced code keep their content verbatim, backslash escapes
 * ({@code \*}) become the literal character, links and images keep their visible text, and things that merely
 * <i>look</i> like Markdown to a naive regex ({@code snake_case_name}, {@code 2 * 3 * 4}, URLs) are left alone.
 */
public final class MarkdownStripper {
    private MarkdownStripper() {}

    private static final char OPEN = '\u0000';
    private static final char CLOSE = '\u0001';

    private static final Pattern PLACEHOLDER = Pattern.compile("\u0000(\\d+)\u0001");
    private static final Pattern FENCE = Pattern.compile("^\\s{0,3}(```+|~~~+)[^\\n]*$");
    private static final Pattern INLINE_CODE = Pattern.compile("(`+)(.+?)\\1");
    private static final Pattern ESCAPE = Pattern.compile("\\\\([\\\\`*_{}\\[\\]()#+\\-.!>~|<])");
    private static final Pattern HEADING = Pattern.compile("^\\s{0,3}#{1,6}\\s+(.*?)(?:\\s+#+)?\\s*$");
    private static final Pattern HR = Pattern.compile("^\\s{0,3}([-*_])(?:\\s*\\1){2,}\\s*$");
    private static final Pattern QUOTE = Pattern.compile("^(\\s{0,3}>\\s?)+");
    private static final Pattern TASK = Pattern.compile("^(\\s*)[-*+]\\s+\\[([ xX])\\]\\s+");
    private static final Pattern TABLE_SEP = Pattern.compile("^\\s*\\|?\\s*:?-+:?\\s*(\\|\\s*:?-+:?\\s*)*\\|?\\s*$");
    private static final Pattern IMAGE = Pattern.compile("!\\[([^\\]]*)\\]\\(\\s*<?[^)\\s>]*>?(?:\\s+\"[^\"]*\")?\\s*\\)");
    private static final Pattern LINK = Pattern.compile("\\[([^\\]]*)\\]\\(\\s*<?([^)\\s>]*)>?(?:\\s+\"[^\"]*\")?\\s*\\)");
    private static final Pattern AUTOLINK = Pattern.compile("<(https?://[^>\\s]+)>");
    private static final Pattern BOLD_ITALIC = Pattern.compile("\\*\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*\\*");
    private static final Pattern BOLD_STAR = Pattern.compile("\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*");
    private static final Pattern BOLD_UNDER = Pattern.compile("(?<![\\p{L}\\p{N}_])__(?=\\S)(.+?)(?<=\\S)__(?![\\p{L}\\p{N}_])");
    private static final Pattern STRIKE = Pattern.compile("~~(?=\\S)(.+?)(?<=\\S)~~");
    private static final Pattern ITALIC_STAR = Pattern.compile("(?<![\\*\\p{L}\\p{N}])\\*(?=[^\\s*])([^*\\n]+?)(?<=[^\\s*])\\*(?![\\*\\p{L}\\p{N}])");
    private static final Pattern ITALIC_UNDER = Pattern.compile("(?<![\\p{L}\\p{N}_])_(?=[^\\s_])([^_\\n]+?)(?<=[^\\s_])_(?![\\p{L}\\p{N}_])");

    /** True when {@link #strip} would change the text, i.e. the 「去 Markdown 复制」 button is worth showing. */
    public static boolean containsMarkdown(String text) {
        if (text == null || text.trim().isEmpty()) return false;
        return !strip(text).equals(text.replace("\r\n", "\n"));
    }

    public static String strip(String input) {
        if (input == null || input.isEmpty()) return "";
        String s = input.replace("\r\n", "\n").replace('\r', '\n');
        List<String> vault = new ArrayList<>();
        String[] lines = s.split("\n", -1);
        List<String> out = new ArrayList<>();

        boolean inFence = false;
        String fenceMark = "";
        for (String raw : lines) {
            Matcher f = FENCE.matcher(raw);
            if (f.matches()) {
                String mark = f.group(1);
                if (!inFence) { inFence = true; fenceMark = mark.substring(0, 1); continue; }
                if (mark.startsWith(fenceMark)) { inFence = false; continue; }
            }
            if (inFence) { out.add(hold(vault, raw)); continue; }
            out.add(stripLine(raw, vault));
        }
        // An unterminated fence simply keeps everything after it verbatim (already vaulted).

        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < out.size(); i++) {
            String line = out.get(i);
            if (line == null) continue; // dropped (hr / table separator)
            if (sb.length() > 0 || i > 0) { /* keep line breaks between kept lines */ }
            sb.append(line).append('\n');
        }
        if (sb.length() > 0) sb.setLength(sb.length() - 1);
        String res = restore(sb.toString(), vault);
        // collapse the blank-line runs left behind by dropped rules / fences
        res = res.replaceAll("\n{3,}", "\n\n");
        return res;
    }

    private static String stripLine(String raw, List<String> vault) {
        String line = raw;

        if (HR.matcher(line).matches()) return null;
        if (line.indexOf('|') >= 0 && TABLE_SEP.matcher(line).matches() && line.contains("-")) return null;

        Matcher q = QUOTE.matcher(line);
        if (q.find()) line = line.substring(q.end());

        Matcher h = HEADING.matcher(line);
        if (h.matches()) line = h.group(1);

        Matcher t = TASK.matcher(line);
        if (t.find()) line = t.group(1) + ("x".equalsIgnoreCase(t.group(2)) ? "☑ " : "☐ ") + line.substring(t.end());

        // table row: |a|b| -> a<TAB>b
        String trimmed = line.trim();
        if (trimmed.length() > 2 && trimmed.startsWith("|") && trimmed.endsWith("|")) {
            String[] cells = trimmed.substring(1, trimmed.length() - 1).split("\\|", -1);
            StringBuilder row = new StringBuilder();
            for (int i = 0; i < cells.length; i++) {
                if (i > 0) row.append('\t');
                row.append(cells[i].trim());
            }
            line = row.toString();
        }

        // 1) inline code spans keep their content verbatim
        line = replaceVaulting(INLINE_CODE, line, vault, 2);
        // 2) escapes become literal characters, hidden from the emphasis passes below
        Matcher e = ESCAPE.matcher(line);
        StringBuffer eb = new StringBuffer();
        while (e.find()) e.appendReplacement(eb, Matcher.quoteReplacement(hold(vault, e.group(1))));
        e.appendTail(eb);
        line = eb.toString();

        line = IMAGE.matcher(line).replaceAll("$1");
        line = replaceLinks(line);
        line = AUTOLINK.matcher(line).replaceAll("$1");
        line = BOLD_ITALIC.matcher(line).replaceAll("$1");
        line = BOLD_STAR.matcher(line).replaceAll("$1");
        line = BOLD_UNDER.matcher(line).replaceAll("$1");
        line = STRIKE.matcher(line).replaceAll("$1");
        line = ITALIC_STAR.matcher(line).replaceAll("$1");
        line = ITALIC_UNDER.matcher(line).replaceAll("$1");
        return line;
    }

    private static String replaceLinks(String line) {
        Matcher m = LINK.matcher(line);
        StringBuffer sb = new StringBuffer();
        while (m.find()) {
            String label = m.group(1).trim();
            String url = m.group(2);
            m.appendReplacement(sb, Matcher.quoteReplacement(label.isEmpty() ? url : label));
        }
        m.appendTail(sb);
        return sb.toString();
    }

    private static String replaceVaulting(Pattern p, String line, List<String> vault, int group) {
        Matcher m = p.matcher(line);
        StringBuffer sb = new StringBuffer();
        while (m.find()) {
            String body = m.group(group);
            if (body.length() >= 2 && body.startsWith(" ") && body.endsWith(" ") && body.trim().length() > 0) {
                body = body.substring(1, body.length() - 1);
            }
            m.appendReplacement(sb, Matcher.quoteReplacement(hold(vault, body)));
        }
        m.appendTail(sb);
        return sb.toString();
    }

    private static String hold(List<String> vault, String content) {
        vault.add(content);
        return OPEN + String.valueOf(vault.size() - 1) + CLOSE;
    }

    private static String restore(String s, List<String> vault) {
        if (vault.isEmpty()) return s;
        Matcher m = PLACEHOLDER.matcher(s);
        StringBuffer sb = new StringBuffer();
        while (m.find()) {
            int idx = Integer.parseInt(m.group(1));
            m.appendReplacement(sb, Matcher.quoteReplacement(idx >= 0 && idx < vault.size() ? vault.get(idx) : ""));
        }
        m.appendTail(sb);
        return sb.toString();
    }
}
