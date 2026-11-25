import com.sun.net.httpserver.HttpServer;
import io.github.ctrixin.polaclip.ClipItem;
import io.github.ctrixin.polaclip.HubApi;
import io.github.ctrixin.polaclip.LanPairing;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public class HubApiTest {
    static int pass = 0, fail = 0;
    static void check(boolean ok, String name) {
        if (ok) pass++; else fail++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
    }

    static final String HISTORY = "[" +
        "{\"id\":7,\"kind\":\"text\",\"text\":\"from mac\",\"size_bytes\":8,\"hash\":\"h7\",\"device\":\"Mac\",\"device_id\":\"m1\",\"platform\":\"macos\",\"created_at\":\"2026-11-25T07:00:00Z\"}," +
        "{\"id\":8,\"kind\":\"image\",\"mime\":\"image/png\",\"size_bytes\":204800,\"hash\":\"h8\",\"device\":\"iPhone\",\"device_id\":\"i1\",\"platform\":\"ios\",\"created_at\":\"2026-11-25T07:01:00.500Z\"}," +
        "{\"id\":9,\"kind\":\"otp\",\"text\":\"123456\",\"hash\":\"h9\",\"device\":\"Phone\"}," +
        "{\"id\":10,\"kind\":\"text\",\"text\":\"private\",\"hash\":\"h10\",\"device\":\"Mac\",\"target_device_id\":\"f1\"}," +
        "{\"id\":11,\"kind\":\"text\",\"text\":\"gone\",\"hash\":\"h11\",\"device\":\"Mac\",\"ephemeral\":true}," +
        "{\"id\":12,\"kind\":\"text\",\"text\":\"\",\"hash\":\"h12\",\"device\":\"Mac\"}" +
        "]";

    static String body(InputStream in) throws java.io.IOException {
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        byte[] buf = new byte[1024];
        int n;
        while ((n = in.read(buf)) > 0) b.write(buf, 0, n);
        return new String(b.toByteArray(), StandardCharsets.UTF_8);
    }

    public static void main(String[] args) throws Exception {
        // ---- parseHistory (no network)
        List<ClipItem> items = HubApi.parseHistory(HISTORY, 42);
        check(items.size() == 2, "history: otp / targeted / ephemeral / empty-text clips skipped, 2 kept (" + items.size() + ")");
        check(items.get(0).text.equals("from mac") && items.get(0).clipId == 7 && items.get(0).hash.equals("h7")
                && items.get(0).timeMs == java.time.Instant.parse("2026-11-25T07:00:00Z").toEpochMilli(), "history text item fields + created_at");
        check(items.get(1).isImage() && items.get(1).clipId == 8 && items.get(1).sizeBytes == 204800
                && items.get(1).text.contains("200KB") && items.get(1).timeMs == java.time.Instant.parse("2026-11-25T07:01:00.500Z").toEpochMilli(), "history image item is a lazy placeholder");
        check(HubApi.parseHistory("not json", 1).isEmpty() && HubApi.parseHistory("{}", 1).isEmpty(), "history: malformed -> empty");

        // ---- LanPairing pure rules
        check(LanPairing.normalizePin("482 916").equals("482916") && LanPairing.normalizePin("482-916").equals("482916") && LanPairing.normalizePin("４８２916").equals("916"), "PIN normalisation (ASCII digits only)");
        check(LanPairing.isValidPin(" 123 456 ") && !LanPairing.isValidPin("12345") && !LanPairing.isValidPin("1234567") && !LanPairing.isValidPin(null), "PIN must be exactly 6 digits");
        LanPairing.Host h = new LanPairing.Host("Xin MacBook Pro 16", "Xin MacBook Pro 16", "id1", "Xins-MacBook-Pro.local.", 8765, Arrays.asList("192.168.1.5", "not-an-ip"));
        check(h.baseUrls().equals(Arrays.asList("http://192.168.1.5:8765", "http://Xins-MacBook-Pro.local:8765")), "host base urls: ipv4 first then .local: " + h.baseUrls());
        check(h.label().equals("发现局域网主机：Xin MacBook Pro 16"), "host label");
        check(LanPairing.baseUrls(Arrays.asList("10.0.0.2"), "", 0).isEmpty(), "port 0 -> no urls (unresolved host)");

        // parseExchange hardening: a rogue host must not re-point us at an outside server
        List<String> reached = Arrays.asList("http://192.168.1.5:8765");
        LanPairing.Result ok = LanPairing.parseExchange("{\"hub\":\"http://192.168.1.5:8765\",\"token\":\"abc123\"}", reached, "http://192.168.1.5:8765");
        check(ok.status == LanPairing.Status.OK && ok.hubs.equals("http://192.168.1.5:8765") && ok.token.equals("abc123"), "exchange response accepted");
        LanPairing.Result rogue = LanPairing.parseExchange("{\"hub\":\"https://evil.example.com\",\"token\":\"abc123\"}", reached, "http://192.168.1.5:8765");
        check(rogue.status == LanPairing.Status.OK && rogue.hubs.equals("http://192.168.1.5:8765"), "foreign hub in response is ignored, the address we reached is used");
        check(LanPairing.parseExchange("{\"hub\":\"http://192.168.1.5:8765\"}", reached, "x").status == LanPairing.Status.BAD_RESPONSE, "missing token -> bad response");
        check(LanPairing.parseExchange("{\"token\":\"has space\"}", reached, "x").status == LanPairing.Status.BAD_RESPONSE, "bad token -> bad response");
        check(LanPairing.parseExchange("garbage", reached, "x").status == LanPairing.Status.BAD_RESPONSE, "garbage -> bad response");

        // ---- network: in-process hub
        final List<String> seen = new ArrayList<>();
        HttpServer srv = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
        final int[] pairHits = {0};
        srv.createContext("/api/history", ex -> {
            seen.add("history auth=" + ex.getRequestHeaders().getFirst("Authorization"));
            boolean authed = "Bearer tok".equals(ex.getRequestHeaders().getFirst("Authorization"));
            byte[] b = (authed ? HISTORY : "{}").getBytes(StandardCharsets.UTF_8);
            ex.sendResponseHeaders(authed ? 200 : 401, b.length);
            ex.getResponseBody().write(b);
            ex.close();
        });
        srv.createContext("/api/devices/kick", ex -> {
            String req = body(ex.getRequestBody());
            seen.add("kick " + ex.getRequestMethod() + " " + req);
            int code = "Bearer tok".equals(ex.getRequestHeaders().getFirst("Authorization")) ? 200 : 401;
            byte[] b = (req.contains("gone-id") ? "{\"kicked\":0}" : "{\"kicked\":1}").getBytes(StandardCharsets.UTF_8);
            ex.sendResponseHeaders(code, b.length);
            ex.getResponseBody().write(b);
            ex.close();
        });
        srv.createContext("/api/pair/exchange", ex -> {
            String req = body(ex.getRequestBody());
            seen.add("pair " + req);
            pairHits[0]++;
            int code;
            String out;
            if (req.contains("999999")) { code = 429; out = "{\"error\":\"too_many_attempts\"}"; }
            else if (req.contains("123456")) { code = 200; out = "{\"hub\":\"http://127.0.0.1:" + srv_port(ex) + "\",\"token\":\"secret-token\"}"; }
            else { code = 401; out = "{\"error\":\"invalid_pin\"}"; }
            byte[] b = out.getBytes(StandardCharsets.UTF_8);
            ex.sendResponseHeaders(code, b.length);
            ex.getResponseBody().write(b);
            ex.close();
        });
        srv.start();
        String base = "http://127.0.0.1:" + srv.getAddress().getPort();
        try {
            List<ClipItem> pulled = HubApi.fetchHistory(Arrays.asList("http://127.0.0.1:1", base), "tok", 2000);
            check(pulled.size() == 2 && seen.contains("history auth=Bearer tok"), "fetchHistory skips a dead hub, uses Bearer auth");
            boolean threw = false;
            try { HubApi.fetchHistory(Arrays.asList(base), "wrong", 2000); } catch (java.io.IOException e) { threw = true; }
            check(threw, "fetchHistory throws on 401");

            check(HubApi.kick(Arrays.asList(base), "tok", "dev-1", "Win", 2000) == 1, "kick -> 1 device");
            check(seen.contains("kick POST {\"device_id\":\"dev-1\"}"), "kick sends device_id when known");
            check(HubApi.kick(Arrays.asList(base), "tok", "", "Win PC", 2000) == 1 && seen.contains("kick POST {\"device\":\"Win PC\"}"), "kick falls back to device name");
            check(HubApi.kick(Arrays.asList(base), "tok", "gone-id", "", 2000) == 0, "kick of an offline device -> 0");
            check(HubApi.kick(Arrays.asList(base), "bad", "d", "", 2000) == HubApi.KICK_UNAUTHORIZED, "kick with a wrong token");
            check(HubApi.kick(Arrays.asList("http://127.0.0.1:1"), "tok", "d", "", 1000) == HubApi.KICK_UNREACHABLE, "kick unreachable hub");
            check(HubApi.kick(Arrays.asList(base), "tok", "", "", 1000) == HubApi.KICK_FAILED, "kick without id or name is rejected locally");

            LanPairing.Result good = LanPairing.exchange(Arrays.asList(base), "123 456", 2000);
            check(good.status == LanPairing.Status.OK && good.token.equals("secret-token") && good.hubs.equals(base), "PIN exchange success -> hub + token");
            check(seen.contains("pair {\"pin\":\"123456\"}"), "PIN is sent as normalised digits");
            check(LanPairing.exchange(Arrays.asList(base), "000000", 2000).status == LanPairing.Status.INVALID_PIN, "wrong PIN -> INVALID_PIN");
            check(LanPairing.exchange(Arrays.asList(base), "999999", 2000).status == LanPairing.Status.RATE_LIMITED, "429 -> RATE_LIMITED");
            int before = pairHits[0];
            check(LanPairing.exchange(Arrays.asList(base), "12", 2000).status == LanPairing.Status.INVALID_PIN && pairHits[0] == before, "malformed PIN never hits the network");
            check(LanPairing.exchange(Arrays.asList("http://127.0.0.1:1"), "123456", 1000).status == LanPairing.Status.UNREACHABLE, "dead host -> UNREACHABLE");
            LanPairing.Result viaFallback = LanPairing.exchange(Arrays.asList("http://127.0.0.1:1", base), "123456", 1500);
            check(viaFallback.status == LanPairing.Status.OK && viaFallback.hubs.contains(base), "PIN exchange falls through to the next reachable address");
        } finally {
            srv.stop(0);
        }

        System.out.println(pass + " passed, " + fail + " failed");
        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }

    static int srv_port(com.sun.net.httpserver.HttpExchange ex) { return ex.getLocalAddress().getPort(); }
}
