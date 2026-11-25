package io.github.ctrixin.polaclip;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The hub's plain-HTTP endpoints that are not the SSE stream or the clip push (pure JDK, so they are tested
 * against an in-process HTTP server): {@code GET /api/history} (sync history pull) and
 * {@code POST /api/devices/kick}.
 */
public final class HubApi {
    private HubApi() {}

    public static final int KICK_UNREACHABLE = -1;
    public static final int KICK_UNSUPPORTED = -2;
    public static final int KICK_UNAUTHORIZED = -3;
    public static final int KICK_FAILED = -4;
    private static final int MAX_JSON_BYTES = 4 * 1024 * 1024;

    /**
     * Parses the {@code GET /api/history} array: text + image metadata only. One-time codes, ephemeral clips
     * and targeted (device-to-device) clips are never part of shared history and are skipped even if a hub sent them.
     */
    public static List<ClipItem> parseHistory(String json, long nowMs) {
        List<ClipItem> out = new ArrayList<>();
        Object root = MiniJson.tryParse(json);
        for (Object o : MiniJson.asArray(root)) {
            Map<String, Object> m = MiniJson.asObject(o);
            String kind = MiniJson.str(m, "kind", "");
            if (!ClipItem.KIND_TEXT.equals(kind) && !ClipItem.KIND_IMAGE.equals(kind)) continue;
            if (MiniJson.bool(m, "ephemeral", false) || m.get("ttl_seconds") instanceof Number) continue;
            if (!MiniJson.str(m, "target_device", "").isEmpty() || !MiniJson.str(m, "target_device_id", "").isEmpty()) continue;
            long id = MiniJson.lng(m, "id", 0);
            int size = (int) Math.min(Integer.MAX_VALUE, MiniJson.lng(m, "size_bytes", 0));
            long time = ClipFormat.parseIso8601(MiniJson.str(m, "created_at", ""), nowMs);
            String text;
            if (ClipItem.KIND_IMAGE.equals(kind)) {
                text = ClipItem.imagePlaceholder(size);
            } else {
                text = MiniJson.str(m, "text", "");
                if (text.isEmpty()) continue;
            }
            out.add(new ClipItem(kind, text, MiniJson.str(m, "device", ""), MiniJson.str(m, "device_id", ""),
                    MiniJson.str(m, "platform", ""), MiniJson.str(m, "hash", ""), time, id, size));
        }
        return out;
    }

    /** First hub that answers 200 wins. @throws IOException when none of the hubs could be read. */
    public static List<ClipItem> fetchHistory(List<String> bases, String token, int timeoutMs) throws IOException {
        IOException last = new IOException("no hub");
        for (String base : bases) {
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection) new URL(base + "/api/history").openConnection();
                c.setConnectTimeout(timeoutMs);
                c.setReadTimeout(timeoutMs);
                c.setRequestProperty("Authorization", "Bearer " + token);
                int code = c.getResponseCode();
                if (code != 200) { last = new IOException("HTTP " + code); continue; }
                return parseHistory(readBounded(c.getInputStream()), System.currentTimeMillis());
            } catch (IOException e) {
                last = e;
            } finally {
                if (c != null) c.disconnect();
            }
        }
        throw last;
    }

    /** Metadata row from an E2EE room's {@code GET /api/history} (ciphertext is omitted and fetched via /raw). */
    public static final class E2eeHistoryMeta {
        public final long id;
        public final String metaKind;
        public final String device;
        public final String deviceId;
        public final String platform;
        public final long timeMs;
        public E2eeHistoryMeta(long id, String metaKind, String device, String deviceId, String platform, long timeMs) {
            this.id = id;
            this.metaKind = metaKind;
            this.device = device;
            this.deviceId = deviceId;
            this.platform = platform;
            this.timeMs = timeMs;
        }
    }

    /** Parses {@code kind == "e2ee"} rows from {@code GET /api/history}, ignoring plaintext / ephemeral / targeted rows. */
    public static List<E2eeHistoryMeta> parseE2eeHistoryMeta(String json, long nowMs) {
        List<E2eeHistoryMeta> out = new ArrayList<>();
        Object root = MiniJson.tryParse(json);
        for (Object o : MiniJson.asArray(root)) {
            Map<String, Object> m = MiniJson.asObject(o);
            if (!"e2ee".equals(MiniJson.str(m, "kind", ""))) continue;
            if (MiniJson.bool(m, "ephemeral", false) || m.get("ttl_seconds") instanceof Number) continue;
            String mk = MiniJson.str(m, "meta_kind", "");
            if ("otp".equals(mk)) continue;
            if (!MiniJson.str(m, "target_device", "").isEmpty() || !MiniJson.str(m, "target_device_id", "").isEmpty()) continue;
            long id = MiniJson.lng(m, "id", 0);
            if (id <= 0) continue;
            long time = ClipFormat.parseIso8601(MiniJson.str(m, "created_at", ""), nowMs);
            out.add(new E2eeHistoryMeta(id, mk, MiniJson.str(m, "device", ""),
                    MiniJson.str(m, "device_id", ""), MiniJson.str(m, "platform", ""), time));
        }
        return out;
    }

    /** Fetches {@code GET <base>/api/history} metadata for an E2EE room. */
    public static List<E2eeHistoryMeta> fetchE2eeHistoryMeta(String base, String token, int timeoutMs) throws IOException {
        HttpURLConnection c = null;
        try {
            c = (HttpURLConnection) new URL(base + "/api/history").openConnection();
            c.setConnectTimeout(timeoutMs);
            c.setReadTimeout(timeoutMs);
            c.setRequestProperty("Authorization", "Bearer " + token);
            int code = c.getResponseCode();
            if (code != 200) throw new IOException("HTTP " + code);
            return parseE2eeHistoryMeta(readBounded(c.getInputStream()), System.currentTimeMillis());
        } finally {
            if (c != null) c.disconnect();
        }
    }

    /** Fetches the full JSON E2EE envelope from {@code GET <base>/api/history/{id}/raw}. */
    public static Map<String, Object> fetchE2eeEnvelope(String base, String token, long id, int timeoutMs) throws IOException {
        HttpURLConnection c = null;
        try {
            c = (HttpURLConnection) new URL(base + "/api/history/" + id + "/raw").openConnection();
            c.setConnectTimeout(timeoutMs);
            c.setReadTimeout(timeoutMs);
            c.setRequestProperty("Authorization", "Bearer " + token);
            int code = c.getResponseCode();
            if (code != 200) throw new IOException("HTTP " + code);
            return MiniJson.asObject(MiniJson.tryParse(readBounded(c.getInputStream())));
        } finally {
            if (c != null) c.disconnect();
        }
    }

    /** @return number of devices kicked (&ge;0), or one of the negative KICK_* codes. */
    public static int kick(List<String> bases, String token, String deviceId, String deviceName, int timeoutMs) {
        Map<String, Object> body = new LinkedHashMap<>();
        if (deviceId != null && !deviceId.isEmpty()) body.put("device_id", deviceId);
        else if (deviceName != null && !deviceName.isEmpty()) body.put("device", deviceName);
        else return KICK_FAILED;
        byte[] payload = MiniJson.stringify(body).getBytes(StandardCharsets.UTF_8);
        int result = KICK_UNREACHABLE;
        for (String base : bases) {
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection) new URL(base + "/api/devices/kick").openConnection();
                c.setRequestMethod("POST");
                c.setConnectTimeout(timeoutMs);
                c.setReadTimeout(timeoutMs);
                c.setDoOutput(true);
                c.setFixedLengthStreamingMode(payload.length);
                c.setRequestProperty("Authorization", "Bearer " + token);
                c.setRequestProperty("Content-Type", "application/json");
                try (OutputStream os = c.getOutputStream()) { os.write(payload); }
                int code = c.getResponseCode();
                if (code == 200) {
                    Map<String, Object> r = MiniJson.asObject(MiniJson.tryParse(readBounded(c.getInputStream())));
                    return (int) MiniJson.lng(r, "kicked", 0);
                }
                if (code == 404) result = KICK_UNSUPPORTED;
                else if (code == 401 || code == 403) result = KICK_UNAUTHORIZED;
                else result = KICK_FAILED;
            } catch (IOException e) {
                // try the next hub
            } finally {
                if (c != null) c.disconnect();
            }
        }
        return result;
    }

    static String readBounded(InputStream in) throws IOException {
        try (InputStream is = in) {
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while ((n = is.read(buf)) > 0) {
                bos.write(buf, 0, n);
                if (bos.size() > MAX_JSON_BYTES) throw new IOException("response too large");
            }
            return new String(bos.toByteArray(), StandardCharsets.UTF_8);
        }
    }
}
