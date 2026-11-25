import io.github.ctrixin.polaclip.MiniJson;
import io.github.ctrixin.polaclip.V3Crypto;
import io.github.ctrixin.polaclip.V3Pairing;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * §7.1 / §7.3 pairing-window model ({@code cases.pair_window} in spec/v3/vectors.json, N2 / N3) run against the
 * Android owner window {@link V3Pairing.Window}: slot token, separate lan / invite commit quotas, single-mode SAS
 * candidate set, 3 SAS attempts, ≥ 2 matches close. Bound 3 × 3 / 10⁶ = 9 × 10⁻⁶.
 */
public class V3PairWindowTest {
    static int pass = 0, fail = 0;

    static void check(boolean ok, String name) {
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (ok) pass++; else fail++;
    }

    @SuppressWarnings("unchecked") static Map<String, Object> o(Object x) { return (Map<String, Object>) x; }
    @SuppressWarnings("unchecked") static List<Object> a(Object x) { return (List<Object>) x; }

    static byte[] commitBody(String mode) {
        return ("{\"v\":3,\"commit\":\"" + V3Crypto.b64u(V3Crypto.random(32)) + "\",\"name\":\"Test Pixel\",\"platform\":\"android\",\"mode\":\""
                + mode + "\"}").getBytes(StandardCharsets.UTF_8);
    }

    public static void main(String[] args) throws Exception {
        Map<String, Object> doc = o(MiniJson.parse(new String(Files.readAllBytes(Paths.get(args.length > 0 ? args[0] : "../spec/v3/vectors.json")),
                StandardCharsets.UTF_8)));
        Map<String, Object> cases = o(doc.get("cases"));
        byte[] invite = V3Crypto.random(32);
        for (Object co : a(cases.get("pair_window"))) {
            Map<String, Object> c = o(co);
            String name = (String) c.get("name");
            V3Pairing.Window w = new V3Pairing.Window(invite, System.currentTimeMillis());
            List<String> ids = new ArrayList<>();
            for (Object so : MiniJson.asArray(c.get("sessions"))) {
                Map<String, Object> s = o(so);
                ids.add(w.testInsertSession((String) s.get("mode"), (String) s.get("sas"), Boolean.TRUE.equals(s.get("verified"))));
            }
            boolean ok = true;
            for (Object st : a(c.get("steps"))) {
                Map<String, Object> s = o(st);
                if ("commit".equals(s.get("op"))) {
                    String mode = (String) s.get("mode"), tok = (String) s.get("slot_token");
                    byte[] token = "valid".equals(tok) ? V3Crypto.slotToken(invite) : "wrong".equals(tok) ? V3Crypto.random(32) : null;
                    int got = w.commit(commitBody(mode), mode, token, System.currentTimeMillis()).status;
                    ok &= got == ((Number) s.get("expect_status")).intValue();
                } else {
                    V3Pairing.Window.SasResult r = w.enterSas((String) s.get("sas"), System.currentTimeMillis());
                    int want = ((Number) s.get("expect_match")).intValue();
                    boolean matchOk = want < 0 ? r.matched == null : ids.get(want).equals(r.matched);
                    ok &= matchOk && w.isOpen() == Boolean.TRUE.equals(s.get("expect_window_open"));
                }
            }
            Object ec = c.get("expect_commits");
            if (ec != null) {
                Map<String, Object> e = o(ec);
                ok &= w.commitCount("lan") == ((Number) e.get("lan")).intValue() && w.commitCount("invite") == ((Number) e.get("invite")).intValue();
            }
            check(ok, "pair_window: " + name);
        }
        // real commit → reveal → SAS on the host window with the Android joiner primitives
        V3Pairing.Window w = new V3Pairing.Window(invite, System.currentTimeMillis());
        java.security.KeyPair eJ = V3Crypto.generateEcKeyPair();
        byte[] ej = V3Crypto.publicBytes(eJ.getPublic()), nj = V3Crypto.random(16);
        String cb = "{\"v\":3,\"commit\":\"" + V3Crypto.b64u(V3Crypto.pairCommit(ej, nj)) + "\",\"name\":\"Test Pixel\",\"platform\":\"android\",\"mode\":\"invite\"}";
        V3Pairing.Answer ca = w.commit(cb.getBytes(StandardCharsets.UTF_8), "invite", V3Crypto.slotToken(invite), System.currentTimeMillis());
        Map<String, Object> co = V3Crypto.parseObject(ca.body);
        byte[] sid = V3Crypto.b64uDecode((String) co.get("session_id"), 16), eh = V3Crypto.b64uDecode((String) co.get("EH"), 65),
                nh = V3Crypto.b64uDecode((String) co.get("nH"), 16);
        byte[][] z = V3Crypto.ecdh(eJ.getPrivate(), eh);
        byte[] th = V3Crypto.transcript(sid, eh, nh, ej, nj, "Test Pixel", "android", "invite");
        byte[][] k = V3Crypto.pairKeys(th, z[1], invite);
        // an off-curve EJ in reveal is refused (session dies, 401)
        byte[] bad = ej.clone();
        bad[64] ^= 1;
        String badReveal = "{\"session_id\":\"" + co.get("session_id") + "\",\"EJ\":\"" + V3Crypto.b64u(bad) + "\",\"nJ\":\"" + V3Crypto.b64u(nj)
                + "\",\"proof_J\":\"" + V3Crypto.b64u(V3Crypto.proofJ(k[1], th)) + "\"}";
        V3Pairing.Window w2 = new V3Pairing.Window(invite, System.currentTimeMillis());
        String cb2 = "{\"v\":3,\"commit\":\"" + V3Crypto.b64u(V3Crypto.pairCommit(bad, nj)) + "\",\"name\":\"Test Pixel\",\"platform\":\"android\",\"mode\":\"invite\"}";
        Map<String, Object> co2 = V3Crypto.parseObject(w2.commit(cb2.getBytes(StandardCharsets.UTF_8), "invite", V3Crypto.slotToken(invite), System.currentTimeMillis()).body);
        int badSt = w2.reveal(badReveal.replace((String) co.get("session_id"), (String) co2.get("session_id")).getBytes(StandardCharsets.UTF_8),
                "invite", System.currentTimeMillis()).status;
        check(badSt == 401, "host rejects an off-curve EJ at reveal (401, §13)");
        String reveal = "{\"session_id\":\"" + co.get("session_id") + "\",\"EJ\":\"" + V3Crypto.b64u(ej) + "\",\"nJ\":\"" + V3Crypto.b64u(nj)
                + "\",\"proof_J\":\"" + V3Crypto.b64u(V3Crypto.proofJ(k[1], th)) + "\"}";
        V3Pairing.Answer ra = w.reveal(reveal.getBytes(StandardCharsets.UTF_8), "invite", System.currentTimeMillis());
        Map<String, Object> ro = V3Crypto.parseObject(ra.body);
        check(ra.status == 202 && V3Crypto.equal(V3Crypto.b64uDecode((String) ro.get("proof_H"), 32), V3Crypto.proofH(k[1], th)),
                "reveal → 202 awaiting_confirmation with a valid proof_H");
        String sas = V3Crypto.sas(th, z[1]);
        V3Pairing.Window.SasResult r = w.enterSas(V3Crypto.formatSas(sas), System.currentTimeMillis());
        check(r.matched != null && !w.isOpen(), "owner types the SAS (with the display space) → single match, window closes");
        System.out.println(fail == 0 ? "ALL PASS (" + pass + ")" : fail + " FAILED of " + (pass + fail));
        System.exit(fail == 0 ? 0 : 1);
    }
}
