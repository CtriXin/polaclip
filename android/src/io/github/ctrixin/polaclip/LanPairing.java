package io.github.ctrixin.polaclip;

import java.io.IOException;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URI;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * LAN auto-discovery pairing, pure Java: a discovered {@code _polaclip._tcp.} host, the 6-digit PIN rules and the
 * {@code POST /api/pair/exchange} client. The Android-only part (NsdManager) lives in {@code LanDiscovery}.
 */
public final class LanPairing {
    private LanPairing() {}

    public static final String SERVICE_TYPE = "_polaclip._tcp.";

    /** A PolaClip host seen on the local network. */
    public static final class Host {
        public final String serviceName;
        public final String name;
        public final String hostId;
        public final String hostName;
        public final int port;
        public final List<String> ipv4;
        public Host(String serviceName, String name, String hostId, String hostName, int port, List<String> ipv4) {
            this.serviceName = serviceName == null ? "" : serviceName;
            this.name = (name == null || name.trim().isEmpty()) ? this.serviceName : name.trim();
            this.hostId = hostId == null ? "" : hostId;
            this.hostName = hostName == null ? "" : hostName;
            this.port = port;
            this.ipv4 = ipv4 == null ? new ArrayList<String>() : new ArrayList<>(ipv4);
        }

        /** IPv4 addresses first, then the {@code .local} name (survives the host's IP changing). */
        public List<String> baseUrls() { return LanPairing.baseUrls(ipv4, hostName, port); }
        public String label() { return "发现局域网主机：" + name; }
    }

    public static List<String> baseUrls(List<String> ipv4, String hostName, int port) {
        List<String> out = new ArrayList<>();
        if (port <= 0 || port > 65535) return out;
        if (ipv4 != null) {
            for (String ip : ipv4) {
                if (ip != null && ip.matches("\\d{1,3}(\\.\\d{1,3}){3}")) out.add("http://" + ip + ":" + port);
            }
        }
        if (hostName != null) {
            String h = hostName.trim().replaceAll("^\\.+|\\.+$", "");
            if (!h.isEmpty() && h.matches("[A-Za-z0-9._-]+")) out.add("http://" + h + ":" + port);
        }
        return out;
    }

    /** Digits only, ASCII only: "482 916" and "482-916" both read as "482916". */
    public static String normalizePin(String raw) {
        if (raw == null) return "";
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < raw.length(); i++) {
            char c = raw.charAt(i);
            if (c >= '0' && c <= '9') sb.append(c);
        }
        return sb.toString();
    }

    public static boolean isValidPin(String raw) { return normalizePin(raw).length() == 6; }

    public enum Status { OK, INVALID_PIN, RATE_LIMITED, UNREACHABLE, BAD_RESPONSE }

    public static final class Result {
        public final Status status;
        /** Comma-separated hub list to store (only when {@code status == OK}). */
        public final String hubs;
        public final String token;
        Result(Status s, String hubs, String token) { this.status = s; this.hubs = hubs; this.token = token; }
    }

    /**
     * Turns the exchange response into the hub list to store. The hub the host reports is only trusted when its
     * hostname is one we actually reached (a rogue LAN host must not be able to re-point the phone at an outside
     * server); the addresses we reached it on always follow as fallbacks.
     */
    public static Result parseExchange(String json, List<String> reachedBases, String via) {
        Map<String, Object> o = MiniJson.asObject(MiniJson.tryParse(json));
        String hub = MiniJson.str(o, "hub", "");
        String token = PairingParser.cleanToken(MiniJson.str(o, "token", ""));
        if (token == null) return new Result(Status.BAD_RESPONSE, "", "");
        List<String> hubs = new ArrayList<>();
        String normalized = PairingParser.normalizeHubs(hub);
        if (normalized != null && !normalized.contains(",") && hostAllowed(normalized, reachedBases)) hubs.add(normalized);
        if (via != null && !via.isEmpty() && !hubs.contains(via)) hubs.add(via);
        if (reachedBases != null) for (String b : reachedBases) if (!hubs.contains(b)) hubs.add(b);
        if (hubs.isEmpty()) return new Result(Status.BAD_RESPONSE, "", "");
        String joined = PairingParser.normalizeHubs(String.join(",", hubs));
        if (joined == null) return new Result(Status.BAD_RESPONSE, "", "");
        return new Result(Status.OK, joined, token);
    }

    static boolean hostAllowed(String hubUrl, List<String> reachedBases) {
        String h = hostOf(hubUrl);
        if (h.isEmpty() || reachedBases == null) return false;
        for (String b : reachedBases) if (h.equalsIgnoreCase(hostOf(b))) return true;
        return false;
    }

    private static String hostOf(String url) {
        try {
            String h = new URI(url).getHost();
            return h == null ? "" : h.toLowerCase(Locale.ROOT);
        } catch (Exception e) {
            return "";
        }
    }

    /** Tries each base until one answers; stops early on a definite "wrong PIN" / "slow down". Blocking. */
    public static Result exchange(List<String> bases, String pin, int timeoutMs) {
        String digits = normalizePin(pin);
        if (digits.length() != 6) return new Result(Status.INVALID_PIN, "", "");
        byte[] body;
        Map<String, Object> req = new LinkedHashMap<>();
        req.put("pin", digits);
        body = MiniJson.stringify(req).getBytes(StandardCharsets.UTF_8);
        boolean sawBad = false;
        for (String base : bases) {
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection) new URL(base + "/api/pair/exchange").openConnection();
                c.setRequestMethod("POST");
                c.setConnectTimeout(timeoutMs);
                c.setReadTimeout(timeoutMs);
                c.setDoOutput(true);
                c.setFixedLengthStreamingMode(body.length);
                c.setRequestProperty("Content-Type", "application/json");
                try (OutputStream os = c.getOutputStream()) { os.write(body); }
                int code = c.getResponseCode();
                if (code == 200) {
                    Result r = parseExchange(HubApi.readBounded(c.getInputStream()), bases, base);
                    if (r.status == Status.OK) return r;
                    sawBad = true;
                } else if (code == 401 || code == 403) {
                    return new Result(Status.INVALID_PIN, "", "");
                } else if (code == 429) {
                    return new Result(Status.RATE_LIMITED, "", "");
                }
            } catch (IOException e) {
                // next base
            } finally {
                if (c != null) c.disconnect();
            }
        }
        return new Result(sawBad ? Status.BAD_RESPONSE : Status.UNREACHABLE, "", "");
    }

    public static String describe(Status s, String hostName) {
        switch (s) {
            case OK: return "已连接 " + hostName;
            case INVALID_PIN: return "配对码不正确，请核对主机上显示的 6 位数字";
            case RATE_LIMITED: return "尝试过于频繁，请 1 分钟后再试";
            case BAD_RESPONSE: return "主机返回了无法识别的配对信息";
            default: return "无法连接到 " + hostName + "，请确认两台设备在同一局域网";
        }
    }
}
