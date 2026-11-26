package io.github.ctrixin.polaclip;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.util.Arrays;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * Protocol v3 HTTP transport (§5, §10): every request is signed with {@code X-Pola-*} HMAC headers; no bearer
 * token, {@code X-Token} or {@code ?token=} exists anywhere. Pure Java ({@link HttpURLConnection}), JVM-testable.
 */
public final class V3Net {
    private V3Net() {}

    public static final int MAX_RESPONSE = V3Crypto.MAX_BODY + 16 * 1024;

    public static final class Response {
        public final int status;
        public final byte[] body;
        public final Map<String, String> headers;

        Response(int status, byte[] body, Map<String, String> headers) { this.status = status; this.body = body; this.headers = headers; }

        public Map<String, Object> json() { return V3Crypto.parseObject(body); }

        public String error() {
            Map<String, Object> o = json();
            Object e = o == null ? null : o.get("error");
            return e instanceof String ? (String) e : null;
        }

        public boolean isQuota() { return status == 429 && "quota".equals(error()); }

        public String quotaLimit() {
            if (!isQuota()) return null;
            Object l = json().get("limit");
            return l instanceof String ? (String) l : "unknown";
        }

        public String header(String name) { return headers.get(name.toLowerCase(Locale.ROOT)); }
    }

    /** A signed service endpoint: relay ({@code prefix = /r/<room>}), owner LAN hub or a member's direct inbox. */
    public static final class Endpoint {
        public final String base, prefix, deviceId;
        public final byte[] devKey;
        public byte[] ownerKey, adminKey;
        public boolean grp;
        public final V3Crypto.Clock clock;

        public Endpoint(String base, String prefix, String deviceId, byte[] devKey, V3Crypto.Clock clock) {
            this.base = base; this.prefix = prefix == null ? "" : prefix; this.deviceId = deviceId; this.devKey = devKey; this.clock = clock;
        }

        public String signedPath(String route) { return prefix + "/api/" + route; }

        public String url(String route, String query) {
            return base + signedPath(route) + (query == null || query.isEmpty() ? "" : "?" + query);
        }

        public Map<String, String> headers(String method, String route, String query, byte[] body, boolean owner, boolean admin) {
            return V3Crypto.signHeaders(method, signedPath(route), query == null ? "" : query, body == null ? new byte[0] : body,
                    deviceId, devKey, owner ? ownerKey : null, admin ? adminKey : null, grp, clock.now(), null);
        }

        /** Opens (but does not read) a signed connection; used for SSE. */
        public HttpURLConnection open(String method, String route, String query, byte[] body, int connectMs, int readMs,
                                      Map<String, String> extra) throws IOException {
            Map<String, String> h = headers(method, route, query, body, false, false);
            if (extra != null) for (Map.Entry<String, String> e : extra.entrySet()) if (!h.containsKey(e.getKey())) h.put(e.getKey(), e.getValue());
            return connect(url(route, query), method, h, body, connectMs, readMs);
        }

        /** Signed call; a 401 {@code stale_ts} corrects the clock from {@code X-Pola-Server-Ts} and retries once (§5.3). */
        public Response call(String method, String route, String query, byte[] body, boolean owner, boolean admin, int timeoutMs)
                throws IOException {
            for (int attempt = 0; ; attempt++) {
                long sent = System.currentTimeMillis();
                Response r = request(url(route, query), method, headers(method, route, query, body, owner, admin), body,
                        Math.min(timeoutMs, 8000), timeoutMs);
                if (r.status == 401 && attempt == 0 && "stale_ts".equals(r.error())) {
                    String st = r.header("X-Pola-Server-Ts");
                    if (st != null) {
                        try { clock.update(Long.parseLong(st.trim()), sent, System.currentTimeMillis()); continue; }
                        catch (NumberFormatException ignored) {}
                    }
                }
                return r;
            }
        }

        public Response call(String method, String route, byte[] body, boolean owner) throws IOException {
            return call(method, route, "", body, owner, false, 15000);
        }

        public Response get(String route) throws IOException { return call("GET", route, "", null, false, false, 15000); }
    }

    static boolean isDirect(String url) {
        String host = V3Crypto.hostOf(url);
        return V3Crypto.isLoopbackHost(host) || V3Crypto.lanHostOk(host);
    }

    public static HttpURLConnection connect(String url, String method, Map<String, String> headers, byte[] body, int connectMs, int readMs)
            throws IOException {
        URL u = new URL(url);
        HttpURLConnection c = (HttpURLConnection) (isDirect(url) ? u.openConnection(Proxy.NO_PROXY) : u.openConnection());
        c.setRequestMethod(method);
        c.setConnectTimeout(connectMs);
        c.setReadTimeout(readMs);
        c.setUseCaches(false);
        c.setInstanceFollowRedirects(false);
        if (headers != null) for (Map.Entry<String, String> e : headers.entrySet()) c.setRequestProperty(e.getKey(), e.getValue());
        if (body != null) {
            c.setDoOutput(true);
            c.setRequestProperty("Content-Type", "application/json");
            c.setFixedLengthStreamingMode(body.length);
            // Large uploads: let the relay refuse by Content-Length (413 / 429 quota) before we stream megabytes.
            if (body.length > (1 << 20)) c.setRequestProperty("Expect", "100-continue");
            try (OutputStream os = c.getOutputStream()) { os.write(body); }
        }
        return c;
    }

    public static Response request(String url, String method, Map<String, String> headers, byte[] body, int connectMs, int readMs)
            throws IOException {
        HttpURLConnection c = connect(url, method, headers, body, connectMs, readMs);
        try {
            int code = c.getResponseCode();
            Map<String, String> h = new HashMap<>();
            for (Map.Entry<String, List<String>> e : c.getHeaderFields().entrySet()) {
                if (e.getKey() != null && !e.getValue().isEmpty()) h.put(e.getKey().toLowerCase(Locale.ROOT), e.getValue().get(0));
            }
            InputStream in = code >= 400 ? c.getErrorStream() : c.getInputStream();
            return new Response(code, readAll(in, MAX_RESPONSE), h);
        } finally {
            c.disconnect();
        }
    }

    public static byte[] readAll(InputStream in, int max) throws IOException {
        if (max < 0) throw new IllegalArgumentException("negative byte limit");
        if (in == null) return new byte[0];
        try (InputStream is = in) {
            byte[] data = new byte[Math.min(max, 16 * 1024)];
            int size = 0;
            while (size < max) {
                if (size == data.length) {
                    int next = (int) Math.min(max, 2L * data.length);
                    data = Arrays.copyOf(data, next);
                }
                int n = is.read(data, size, data.length - size);
                if (n < 0) return Arrays.copyOf(data, size);
                if (n == 0) {
                    int value = is.read();
                    if (value < 0) return Arrays.copyOf(data, size);
                    data[size++] = (byte) value;
                } else {
                    size += n;
                }
            }
            if (is.read() != -1) throw new IOException("response too large");
            return data;
        }
    }

    /** {@code GET /api/health}; corrects the clock from {@code ts}. Throws when unreachable / not JSON. */
    public static Map<String, Object> health(String base, V3Crypto.Clock clock, int timeoutMs) throws IOException {
        long sent = System.currentTimeMillis();
        Response r = request(base + "/api/health", "GET", null, null, timeoutMs, timeoutMs);
        Map<String, Object> o = r.json();
        if (r.status != 200 || o == null) throw new IOException("health HTTP " + r.status);
        Long ts = V3Crypto.jlong(o.get("ts"));
        if (clock != null && ts != null) clock.update(ts, sent, System.currentTimeMillis());
        return o;
    }

    public interface SseHandler { boolean onEvent(String type, String data) throws Exception; }

    /** An SSE line or accumulated {@code data:} payload beyond {@link #MAX_SSE_LINE} aborts the stream. */
    public static final int MAX_SSE_LINE = MAX_RESPONSE;

    /**
     * Bounded line reader: unlike {@code BufferedReader.readLine} a peer that never sends '\n' cannot grow the
     * buffer without limit. Throws {@link IOException} over {@link #MAX_SSE_LINE} UTF-8 bytes.
     */
    private static String readLineBounded(InputStream in) throws IOException {
        ByteArrayOutputStream buf = new ByteArrayOutputStream(256);
        int b;
        while ((b = in.read()) >= 0) {
            if (b == '\n') break;
            if (buf.size() >= MAX_SSE_LINE) throw new IOException("sse line too long");
            buf.write(b);
        }
        if (b < 0 && buf.size() == 0) return null;
        byte[] raw = buf.toByteArray();
        int len = raw.length;
        if (len > 0 && raw[len - 1] == '\r') len--;
        return new String(raw, 0, len, StandardCharsets.UTF_8);
    }

    /** Minimal SSE reader: {@code event:} / {@code data:} lines, blank line resets, {@code :} comments ignored. */
    public static void readEvents(InputStream in, SseHandler h) throws Exception {
        String type = "";
        StringBuilder data = new StringBuilder();
        String line;
        while ((line = readLineBounded(in)) != null) {
            if (line.startsWith("event:")) {
                type = line.substring(6).trim();
            } else if (line.startsWith("data:")) {
                data.append(line.substring(5).trim());
                if (data.length() > MAX_SSE_LINE) throw new IOException("sse data too long");
                boolean go = h.onEvent(type.isEmpty() ? "message" : type, data.toString());
                type = "";
                data.setLength(0);
                if (!go) return;
            } else if (line.isEmpty()) {
                type = "";
                data.setLength(0);
            }
        }
    }

    // ------------------------------------------------------------------ §10.5.2 / §11.1 quota

    /** Exact §10.5.2 body ({@code §14 L7} for max_image_bytes). */
    public static String quotaBody(String limit) { return "{\"error\":\"quota\",\"limit\":\"" + limit + "\"}"; }

    public static final String WIFI_OR_SELF_HOST = "请在同一 Wi-Fi 下发送或自建中继";

    /** §11.1 user copy per {@code limit} (four platforms identical). */
    public static String quotaMessage(String limit, long maxDevices) {
        if (limit == null) limit = "";
        switch (limit) {
            case "max_image_bytes": return "图片超过中继大小上限，" + WIFI_OR_SELF_HOST;
            case "max_text_bytes": return "文本超过中继大小上限，" + WIFI_OR_SELF_HOST;
            case "max_devices_per_room": return "该中继每个组最多 " + maxDevices + " 台设备，无法再添加";
            case "max_clips_per_min": return "发送过于频繁，已暂停同步，请稍后再试";
            case "max_bytes_per_day": return "今天的中继流量已用完，" + WIFI_OR_SELF_HOST + "；明天自动恢复";
            case "rooms_per_ip_hour": return "此网络创建组过于频繁，请稍后再试";
            default: return "中继拒绝了本次发送（超出使用限制）";
        }
    }

    public static String formatSize(long n) {
        return n >= (1 << 20) ? String.format(Locale.ROOT, "%.1f MB", n / 1048576.0) : String.format(Locale.ROOT, "%.0f KB", n / 1024.0);
    }
}
