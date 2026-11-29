package io.github.ctrixin.polaclip;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/** Android-independent DBNet components and CTC decoding, shared by inference and JVM tests. */
public final class OcrPostProcess {
    private OcrPostProcess() {}
    public static final class Box {
        public final float left, top, right, bottom;
        Box(float l, float t, float r, float b) { left = l; top = t; right = r; bottom = b; }
    }
    public static List<Box> boxes(float[][] map) {
        int h = map.length, w = map[0].length;
        boolean[] seen = new boolean[w * h];
        int[] queue = new int[w * h];
        List<Box> out = new ArrayList<>();
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            int seed = y * w + x;
            if (seen[seed] || map[y][x] < .3f) continue;
            int head = 0, tail = 0, l = x, r = x, t = y, b = y;
            double score = 0;
            queue[tail++] = seed; seen[seed] = true;
            while (head < tail) {
                int p = queue[head++], px = p % w, py = p / w;
                l = Math.min(l, px); r = Math.max(r, px); t = Math.min(t, py); b = Math.max(b, py);
                score += map[py][px];
                for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {
                    int nx = px + dx, ny = py + dy;
                    if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
                    int n = ny * w + nx;
                    if (!seen[n] && map[ny][nx] >= .3f) { seen[n] = true; queue[tail++] = n; }
                }
            }
            if (tail < 6 || b - t < 2 || r - l < 2 || score / tail < .5) continue;
            // DB unclip distance = area * ratio / perimeter. Axis-aligned crops suit screenshot text.
            float distance = (r - l + 1f) * (b - t + 1f) * 1.5f / (2 * (r - l + b - t + 2f));
            out.add(new Box(Math.max(0, l - distance) / w, Math.max(0, t - distance) / h,
                    Math.min(w, r + 1 + distance) / w, Math.min(h, b + 1 + distance) / h));
            if (out.size() >= 1000) break;
        }
        out.sort(Comparator.comparingDouble(a -> a.top));
        // Sort each visual row left-to-right without a non-transitive comparator.
        for (int i = 0; i < out.size();) {
            int end = i + 1; Box first = out.get(i);
            while (end < out.size() && out.get(end).top - first.top < (first.bottom - first.top) * .5f) end++;
            out.subList(i, end).sort(Comparator.comparingDouble(a -> a.left)); i = end;
        }
        return out;
    }
    public static String decode(float[][] logits, List<String> dictionary) {
        StringBuilder text = new StringBuilder(); int previous = -1;
        for (float[] step : logits) {
            int best = 0;
            for (int j = 1; j < step.length; j++) if (step[j] > step[best]) best = j;
            if (best != 0 && best != previous) {
                if (best <= dictionary.size()) text.append(dictionary.get(best - 1));
                else if (best == dictionary.size() + 1) text.append(' ');
            }
            previous = best;
        }
        return text.toString().trim();
    }
}
