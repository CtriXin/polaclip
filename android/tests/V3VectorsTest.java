import io.github.ctrixin.polaclip.MiniJson;
import io.github.ctrixin.polaclip.V3Crypto;
import io.github.ctrixin.polaclip.V3Crypto.Envelope;
import io.github.ctrixin.polaclip.V3Crypto.MailboxMsg;
import io.github.ctrixin.polaclip.V3Crypto.PairUri;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.security.KeyFactory;
import java.security.PrivateKey;
import java.security.spec.ECParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPrivateKeySpec;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Gate 1: PROTOCOL_V3 §14 — recompute every vector in {@code spec/v3/vectors.json} (87) from the inputs with the
 * Android {@link V3Crypto} implementation, run the 20 negative tamper cases, and the P-256 on-curve rejection checks.
 */
public class V3VectorsTest {
    static int pass = 0, fail = 0;

    static void check(boolean ok, String name) {
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (ok) pass++; else fail++;
    }

    static byte[] h(String s) { return V3Crypto.hexDecode(s); }
    static byte[] u(String s) { return s.getBytes(StandardCharsets.UTF_8); }
    static byte[] seq(int from, int n) { byte[] b = new byte[n]; for (int i = 0; i < n; i++) b[i] = (byte) (from + i); return b; }
    @SuppressWarnings("unchecked") static Map<String, Object> o(Object x) { return (Map<String, Object>) x; }
    @SuppressWarnings("unchecked") static List<Object> a(Object x) { return (List<Object>) x; }
    static String s(Map<String, Object> m, String k) { return (String) m.get(k); }
    static long l(Map<String, Object> m, String k) { return ((Number) m.get(k)).longValue(); }

    // ---- test-only affine P-256 scalar multiplication (JCA does not expose point ops; only used to check P3/P4)
    static final BigInteger P = V3Crypto.P256_P;
    static BigInteger[] add(BigInteger[] p1, BigInteger[] p2) {
        if (p1 == null) return p2;
        if (p2 == null) return p1;
        BigInteger lam;
        if (p1[0].equals(p2[0])) {
            if (!p1[1].equals(p2[1]) || p1[1].signum() == 0) return null;
            lam = p1[0].pow(2).multiply(BigInteger.valueOf(3)).subtract(BigInteger.valueOf(3)).multiply(p1[1].shiftLeft(1).modInverse(P)).mod(P);
        } else {
            lam = p2[1].subtract(p1[1]).multiply(p2[0].subtract(p1[0]).modInverse(P)).mod(P);
        }
        BigInteger x = lam.pow(2).subtract(p1[0]).subtract(p2[0]).mod(P);
        BigInteger y = lam.multiply(p1[0].subtract(x)).subtract(p1[1]).mod(P);
        return new BigInteger[]{x, y};
    }
    static byte[] scalarMultG(byte[] k) {
        ECPoint g = V3Crypto.p256().getGenerator();
        BigInteger[] r = null, q = {g.getAffineX(), g.getAffineY()};
        BigInteger n = new BigInteger(1, k);
        for (int i = 0; i < n.bitLength(); i++) {
            if (n.testBit(i)) r = add(r, q);
            q = add(q, q);
        }
        return V3Crypto.concat(new byte[]{4}, V3Crypto.to32(r[0]), V3Crypto.to32(r[1]));
    }
    static PrivateKey priv(byte[] k) throws Exception {
        ECParameterSpec ps = V3Crypto.p256();
        return KeyFactory.getInstance("EC").generatePrivate(new ECPrivateKeySpec(new BigInteger(1, k), ps));
    }

    public static void main(String[] args) throws Exception {
        String path = args.length > 0 ? args[0] : "../spec/v3/vectors.json";
        Map<String, Object> doc = o(MiniJson.parse(new String(Files.readAllBytes(Paths.get(path)), StandardCharsets.UTF_8)));
        check("v3.0-rc3".equals(doc.get("spec_version")) && l(doc, "protocol") == 3, "vectors.json is v3.0-rc3 / protocol 3");
        Map<String, Object> in = o(doc.get("inputs"));
        Map<String, Object> cases = o(doc.get("cases"));
        String room = s(in, "room_id"), dev = s(in, "device_id"), owner = s(in, "owner_device_id");
        byte[] gs1 = h(s(in, "group_secret_1_hex")), osec = h(s(in, "owner_secret_hex")), dsec = h(s(in, "device_secret_hex")),
                gs2 = h(s(in, "group_secret_2_hex"));
        long ts = l(in, "ts");

        // ---------------------------------------------------------------- compute every vector
        Map<String, String> got = new LinkedHashMap<>();
        V3Crypto.GroupKeys g1 = V3Crypto.groupKeys(room, gs1, 1), g2 = V3Crypto.groupKeys(room, gs2, 2);
        V3Crypto.OwnerKeys ok = V3Crypto.ownerKeys(room, osec);
        V3Crypto.DeviceKeys dk = V3Crypto.deviceKeys(room, dev, dsec);
        got.put("K1", V3Crypto.hex(g1.prk));
        got.put("K2", V3Crypto.hex(g1.content));
        got.put("K3", V3Crypto.hex(g1.groupMac));
        got.put("K4", V3Crypto.hex(ok.prk));
        got.put("K5", V3Crypto.hex(ok.authRelay));
        got.put("K6", V3Crypto.hex(ok.authLan));
        got.put("K8", V3Crypto.hex(dk.prk));
        got.put("K9", V3Crypto.hex(dk.relayAuth));
        got.put("K10", V3Crypto.hex(dk.lanAuth));
        got.put("K11", V3Crypto.hex(dk.wrap));
        got.put("K12", V3Crypto.deviceSecretHash(dsec));
        got.put("K13", V3Crypto.hex(g2.content));

        // envelopes E1–E17
        String inst = V3Crypto.b64u(h(s(in, "instance_id_hex")));
        got.put("E1", inst);
        String[][] envSpec = {
                // name, seq, meta, eph, ttl, target, innerKind, mime, raw hex, nonce from, ids: aad, header, inner, nonce, ct
                {"text", "42", "text", "0", "0", "", "text", null, V3Crypto.hex(u("hello polaclip")), "0", "E2", "E4", "E5", "E6", "E7"},
                {"otp", "43", "text", "1", "60", "", "otp", null, V3Crypto.hex(u("482916")), "64", "E9", "E10", null, "E11", "E12"},
                {"image", "44", "image", "0", "0", owner, "image", "image/png", "89504e470d0a1a0a0000000d49484452", "80", "E13", "E14", "E15", "E16", "E17"},
        };
        Envelope textEnv = null;
        for (String[] e : envSpec) {
            Envelope env = new Envelope();
            env.roomId = room; env.keyEpoch = 1; env.senderDeviceId = dev; env.instanceId = inst; env.seq = Long.parseLong(e[1]);
            env.ts = ts; env.metaKind = e[2]; env.ephemeral = e[3].equals("1"); env.ttlSeconds = Integer.parseInt(e[4]);
            env.targetDeviceId = e[5];
            byte[] raw = h(e[8]);
            byte[] inner = V3Crypto.buildInner(e[6], e[7], raw, 0);
            byte[] nonce = seq(Integer.parseInt(e[9]), 12);
            env.seal(g1.content, nonce, inner);
            got.put(e[10], V3Crypto.str(env.aad()));
            got.put(e[11], V3Crypto.innerHeaderJson(e[6], e[7], raw));
            if (e[12] != null) got.put(e[12], V3Crypto.hex(inner));
            got.put(e[13], env.nonce);
            got.put(e[14], env.ciphertext);
            if (e[0].equals("text")) {
                textEnv = env;
                got.put("E3", V3Crypto.hex(V3Crypto.sha256(env.aad())));
                got.put("E8", env.toJson());
            }
            // decrypt round trip + receiver-side parse
            Envelope back = Envelope.parse(env.toBytes());
            V3Crypto.Inner pi = V3Crypto.parseInner(back.open(g1.content), back.metaKind, back.ephemeral);
            check(Arrays.equals(pi.raw, raw) && pi.kind.equals(e[6]), "envelope " + e[0] + " round trip (seal → JSON → parse → open → inner)");
        }

        // L: limits
        got.put("L1", Integer.toString(V3Crypto.MAX_RAW_BYTES));
        long ctBytes = 4L + V3Crypto.MAX_HEADER + V3Crypto.MAX_RAW_BYTES + 16;
        long l3 = (ctBytes * 4 + 2) / 3;
        Envelope worst = new Envelope();
        worst.roomId = room; worst.keyEpoch = 4294967295L; worst.senderDeviceId = dev; worst.instanceId = inst;
        worst.seq = V3Crypto.MAX_SEQ; worst.ts = 9999999999L; worst.metaKind = "image"; worst.ephemeral = false; worst.ttlSeconds = 3600; // v3vec: longest literals ("false", "3600")
        worst.targetDeviceId = owner; worst.nonce = V3Crypto.b64u(new byte[12]); worst.ciphertext = "";
        got.put("L2", Long.toString(worst.toBytes().length + l3));
        got.put("L3", Long.toString(l3));
        got.put("L4", Integer.toString(V3Crypto.ENVELOPE_OVERHEAD));
        got.put("L5", Long.toString(5242880L + V3Crypto.ENVELOPE_OVERHEAD));
        got.put("L6", Long.toString(262144L + V3Crypto.ENVELOPE_OVERHEAD));
        got.put("L7", io.github.ctrixin.polaclip.V3Net.quotaBody("max_image_bytes"));

        // R: request signing
        byte[] rn = h(s(in, "request_nonce_hex"));
        String nonceB64 = V3Crypto.b64u(rn);
        byte[] e8 = textEnv.toBytes();
        String clipPath = "/r/" + room + "/api/clip";
        got.put("R1", V3Crypto.hex(V3Crypto.sha256(e8)));
        got.put("R2", V3Crypto.str(V3Crypto.canonical(V3Crypto.LABEL_REQ, "POST", clipPath, "", dev, ts, nonceB64, e8)));
        Map<String, String> hdr = V3Crypto.signHeaders("POST", clipPath, "", e8, dev, dk.relayAuth, ok.authRelay, null, false, ts, rn);
        got.put("R3", hdr.get("X-Pola-Sig"));
        got.put("R4", hdr.get("X-Pola-Owner-Sig"));
        String evPath = "/r/" + room + "/api/events", evQ = "meta=1&since=AAECAwQF:7";
        got.put("R5", V3Crypto.str(V3Crypto.canonical(V3Crypto.LABEL_REQ, "GET", evPath, evQ, dev, ts, nonceB64, new byte[0])));
        got.put("R6", V3Crypto.signHeaders("GET", evPath, evQ, new byte[0], dev, dk.relayAuth, null, null, false, ts, rn).get("X-Pola-Sig"));
        Map<String, String> grpH = V3Crypto.signHeaders("POST", "/api/clip", "", e8, dev, g1.groupMac, null, null, true, ts, rn);
        got.put("R7", grpH.get("X-Pola-Sig"));
        check("grp".equals(grpH.get("X-Pola-Auth")), "LAN direct signature carries X-Pola-Auth: grp");
        String base = s(in, "relay_base_url");
        String full = base + clipPath;
        got.put("R8", full);
        got.put("R9", V3Crypto.signedPath(base, full));
        String initBody = "{\"owner_auth\":\"" + V3Crypto.b64u(ok.authRelay) + "\",\"device\":{\"device_id\":\"" + dev
                + "\",\"relay_auth_key\":\"" + V3Crypto.b64u(dk.relayAuth) + "\"},\"epoch\":1}";
        got.put("R10", initBody);
        String initPath = "/r/" + room + "/api/room/init";
        byte[] admin = h(s(in, "admin_token_hex"));
        Map<String, String> ih = V3Crypto.signHeaders("POST", initPath, "", u(initBody), dev, dk.relayAuth, null, admin, false, ts, rn);
        got.put("R11", ih.get("X-Pola-Sig"));
        got.put("R12", V3Crypto.b64u(admin));
        got.put("R13", ih.get("X-Pola-Admin-Sig"));

        // X: mailbox + LAN
        List<V3Crypto.RosterEntry> r2 = Arrays.asList(new V3Crypto.RosterEntry(owner, "Owner Mac", "macos", "owner"),
                new V3Crypto.RosterEntry(dev, "Test Pixel", "android", "member"));
        String third = s(in, "third_device_id");
        List<V3Crypto.RosterEntry> r3 = new ArrayList<>(r2);
        r3.add(new V3Crypto.RosterEntry(third, "Office PC", "windows", "member"));
        MailboxMsg rekey = new MailboxMsg("rekey", room, dev, 2, 2);
        byte[] x2 = V3Crypto.mailboxPlaintext("rekey", 2, 2, gs2, r2, owner, ts);
        rekey.seal(dk.wrap, seq(0x10, 12), x2);
        got.put("X1", V3Crypto.str(rekey.aad()));
        got.put("X2", V3Crypto.str(x2));
        got.put("X3", rekey.ciphertext);
        MailboxMsg roster = new MailboxMsg("roster", room, dev, 1, 3);
        byte[] x5 = V3Crypto.mailboxPlaintext("roster", 1, 3, null, r3, owner, ts);
        roster.seal(dk.wrap, seq(0x18, 12), x5);
        got.put("X4", V3Crypto.str(roster.aad()));
        got.put("X5", V3Crypto.str(x5));
        got.put("X6", roster.ciphertext);
        got.put("X7", Long.toString(Math.floorDiv(ts, 86400L)));
        got.put("X8", V3Crypto.mdnsTag(g1.groupMac, room, ts));
        String helloN = V3Crypto.b64u(h(s(in, "lan_hello_n_hex")));
        got.put("X9", helloN);
        got.put("X10", V3Crypto.lanHelloProof(g1.groupMac, room, dev, helloN));
        got.put("X11", V3Crypto.sealLanHint(g1.content, room, 1, dev, s(in, "lan_url"), seq(0x20, 12)));

        // receiver checks on the vector mailbox messages
        MailboxMsg rkBack = MailboxMsg.from(MiniJson.parse(rekey.json()));
        V3Crypto.MailboxPlain mp = V3Crypto.checkMailboxPlain(rkBack, rkBack.open(dk.wrap), owner, dev);
        check(mp != null && mp.keyEpoch == 2 && Arrays.equals(mp.groupSecret, gs2)
                && V3Crypto.hex(V3Crypto.groupKeys(room, mp.groupSecret, 2).content).equals(V3Crypto.hex(g2.content))
                && !Arrays.equals(g2.content, g1.content), "X3 rekey opens, passes §6.5 checks, group_secret_2 → K13 ≠ K2");
        check(V3Crypto.checkMailboxPlain(rkBack, rkBack.open(dk.wrap), third, dev) == null, "rekey with issued_by ≠ owner_device_id dropped");
        check(!V3Crypto.str(x2).contains("owner_secret") && !V3Crypto.str(x5).contains("registry"), "X2 / X5 carry no owner_secret / registry (N1)");
        check(V3Crypto.openLanHint(g1.content, room, 1, dev, got.get("X11")).equals(s(in, "lan_url")), "X11 lan_hint opens to lan_url");
        check(V3Crypto.sanitizeLanUrl("http://192.168.1.20:8766").equals("http://192.168.1.20:8766")
                && V3Crypto.sanitizeLanUrl("http://8.8.8.8:8766") == null && V3Crypto.sanitizeLanUrl("http://u@10.0.0.1") == null
                && V3Crypto.sanitizeLanUrl("http://10.0.0.1/x") == null && V3Crypto.sanitizeLanUrl("http://mac.local:1") != null,
                "§9.2 client-side lan_url rules");

        // P: pairing
        Map<String, Object> pc = o(cases.get("pairing"));
        byte[] ejPriv = h(s(pc, "ej_private_hex")), ehPriv = h(s(pc, "eh_private_hex"));
        got.put("P1", V3Crypto.hex(V3Crypto.sha256(u("polaclip-v3-test-eJ"))));
        got.put("P2", V3Crypto.hex(V3Crypto.sha256(u("polaclip-v3-test-eH"))));
        byte[] EJ = scalarMultG(ejPriv), EH = scalarMultG(ehPriv);
        got.put("P3", V3Crypto.b64u(EJ));
        got.put("P4", V3Crypto.b64u(EH));
        byte[][] zj = V3Crypto.ecdh(priv(ejPriv), EH), zh = V3Crypto.ecdh(priv(ehPriv), EJ);
        check(Arrays.equals(zj[0], zh[0]), "ECDH(eJ, EH) == ECDH(eH, EJ) via JCA KeyAgreement");
        got.put("P5", V3Crypto.hex(zj[0]));
        got.put("P6", V3Crypto.hex(zj[1]));
        byte[] nJ = seq(0x70, 16), nH = seq(0x80, 16), sid = seq(0x90, 16);
        got.put("P7", V3Crypto.b64u(nJ));
        got.put("P8", V3Crypto.b64u(nH));
        got.put("P9", V3Crypto.b64u(sid));
        got.put("P10", V3Crypto.b64u(V3Crypto.pairCommit(EJ, nJ)));
        String name = s(pc, "name"), plat = s(pc, "platform");
        byte[] invite = h(s(in, "invite_token_hex"));
        String[][] modes = {{"lan", "P11", "P12", "P13", "P14", "P15", "P16"}, {"invite", "P19", "P20", "P21", "P22", "P23", "P24"}};
        byte[] lanTh = null, lanSeal = null, invTh = null, invSeal = null;
        for (String[] m : modes) {
            byte[] S = m[0].equals("lan") ? new byte[0] : invite;
            byte[] th = V3Crypto.transcript(sid, EH, nH, EJ, nJ, name, plat, m[0]);
            byte[][] k = V3Crypto.pairKeys(th, zj[1], S);
            got.put(m[1], V3Crypto.hex(th));
            got.put(m[2], V3Crypto.hex(k[0]));
            got.put(m[3], V3Crypto.hex(k[1]));
            got.put(m[4], V3Crypto.b64u(V3Crypto.proofJ(k[1], th)));
            got.put(m[5], V3Crypto.b64u(V3Crypto.proofH(k[1], th)));
            got.put(m[6], V3Crypto.sas(th, zj[1]));
            if (m[0].equals("lan")) { lanTh = th; lanSeal = k[0]; } else { invTh = th; invSeal = k[0]; }
        }
        byte[] grantNonce = seq(0xa0, 12);
        got.put("P17", V3Crypto.b64u(V3Crypto.sealGrant(lanSeal, lanTh, grantNonce, u("{\"v\":3,\"room_id\":\"" + room + "\"}"))));
        got.put("P18", V3Crypto.b64u(invite));
        byte[] badInvite = invite.clone();
        badInvite[31] ^= 1;
        byte[][] kBad = V3Crypto.pairKeys(invTh, zj[1], badInvite);
        got.put("P25", V3Crypto.b64u(V3Crypto.proofJ(kBad[1], invTh)));
        check(V3Crypto.sas(invTh, zj[1]).equals(got.get("P24")), "P25 session SAS still = P24 (SAS independent of S)");
        byte[] slot = V3Crypto.slotToken(invite);
        got.put("P26", V3Crypto.b64u(slot));
        got.put("P27", V3Crypto.slotTokenHash(slot));

        // ---------------------------------------------------------------- compare against vectors[]
        List<Object> vectors = a(doc.get("vectors"));
        check(vectors.size() == 87 && l(doc, "vector_count") == 87, "vector_count = 87");
        int vPass = 0;
        for (Object vo : vectors) {
            Map<String, Object> v = o(vo);
            String id = s(v, "id");
            Object want = v.get("value");
            String w = want instanceof String ? (String) want : String.valueOf(want);
            String g = got.get(id);
            boolean eq = g != null && g.equals(w);
            if (eq) vPass++;
            check(eq, "vector " + id + " (" + s(v, "name") + ")" + (eq ? "" : "  got=" + g + "  want=" + w));
        }
        System.out.println("VECTORS " + vPass + "/" + vectors.size());

        // ---------------------------------------------------------------- 20 negative tamper cases
        int nPass = 0;
        List<Object> neg = a(cases.get("negative"));
        for (Object no : neg) {
            Map<String, Object> n = o(no);
            String op = s(n, "op"), id = s(n, "id"), expect = s(n, "expect");
            boolean ok2;
            switch (op) {
                case "gcm_open": {
                    boolean opened;
                    try {
                        V3Crypto.gcmOpen(h(s(n, "key_hex")), V3Crypto.b64uDecode(s(n, "nonce"), 12), V3Crypto.b64uDecode(s(n, "ciphertext")),
                                h(s(n, "aad_hex")));
                        opened = true;
                    } catch (V3Crypto.V3Exception e) { opened = false; }
                    ok2 = expect.equals("auth_fail") && !opened;
                    break;
                }
                case "parse_inner": {
                    boolean eph = Boolean.TRUE.equals(n.get("ephemeral")) || "True".equals(n.get("ephemeral")) || "true".equals(n.get("ephemeral"));
                    V3Crypto.Inner r = null;
                    try { r = V3Crypto.parseInner(h(s(n, "inner_hex")), s(n, "meta_kind"), eph); } catch (V3Crypto.V3Exception e) { r = null; }
                    if (expect.equals("accept")) ok2 = r != null && V3Crypto.hex(r.raw).equals(s(n, "expect_raw_hex"));
                    else ok2 = r == null;
                    break;
                }
                case "proof":
                    ok2 = expect.equals("mismatch") && !s(n, "value").equals(s(n, "must_differ_from"))
                            && s(n, "value").equals(got.get("P25")) && s(n, "must_differ_from").equals(got.get("P22"))
                            && !V3Crypto.equal(V3Crypto.b64uDecode(s(n, "value")), V3Crypto.b64uDecode(got.get("P22")));
                    break;
                default:
                    ok2 = false;
            }
            if (ok2) nPass++;
            check(ok2, "negative " + id + " — " + s(n, "desc"));
        }
        System.out.println("NEGATIVE " + nPass + "/" + neg.size());

        // ---------------------------------------------------------------- envelope cases (outer JSON = E8 etc.)
        for (Object eo : a(cases.get("envelopes"))) {
            Map<String, Object> ec = o(eo);
            Envelope back = Envelope.parse(u(s(ec, "envelope_json")));
            boolean ok3 = back != null && back.toJson().equals(s(ec, "envelope_json"))
                    && V3Crypto.str(back.aad()).equals(s(ec, "aad"));
            V3Crypto.Inner pi = V3Crypto.parseInner(back.open(h(s(ec, "content_key_hex"))), back.metaKind, back.ephemeral);
            check(ok3 && V3Crypto.hex(pi.raw).equals(s(ec, "raw_hex")) && pi.kind.equals(s(ec, "inner_kind")),
                    "cases.envelopes." + s(ec, "name") + " parses, re-marshals exactly and opens");
        }
        for (Object ro : a(cases.get("requests"))) {
            Map<String, Object> rc = o(ro);
            byte[] body = u(s(rc, "body"));
            String c = V3Crypto.str(V3Crypto.canonical(s(rc, "label"), s(rc, "method"), s(rc, "path"), s(rc, "raw_query"),
                    s(rc, "device_id"), l(rc, "ts"), s(rc, "nonce"), body));
            check(c.equals(s(rc, "canonical")) && V3Crypto.sign(h(s(rc, "key_hex")), u(c)).equals(s(rc, "signature")),
                    "cases.requests." + s(rc, "id") + " canonical + signature");
        }
        Map<String, Object> bp = o(cases.get("base_path"));
        String prefixed = V3Crypto.b64u(V3Crypto.hmac(dk.relayAuth, V3Crypto.canonical(V3Crypto.LABEL_REQ, "POST",
                "/polaclip" + clipPath, "", dev, ts, nonceB64, e8)));
        check(prefixed.equals(s(bp, "signature_if_prefix_signed")) && !prefixed.equals(s(bp, "signature")),
                "base path prefix MUST NOT be signed (R8/R9)");

        // ---------------------------------------------------------------- P-256 point validation (§7.2, §13)
        check(V3Crypto.isValidP256Point(EJ) && V3Crypto.isValidP256Point(EH), "vector public keys are on P-256");
        byte[] offCurve = EJ.clone();
        offCurve[64] ^= 1;
        check(!V3Crypto.isValidP256Point(offCurve), "off-curve point (Y bit flip) rejected");
        boolean threw = false;
        try { V3Crypto.ecdh(priv(ehPriv), offCurve); } catch (V3Crypto.V3Exception e) { threw = true; }
        check(threw, "ECDH refuses an off-curve peer key (invalid-curve attack)");
        byte[] xTooBig = V3Crypto.concat(new byte[]{4}, V3Crypto.to32(P), Arrays.copyOfRange(EJ, 33, 65));
        check(!V3Crypto.isValidP256Point(xTooBig), "x ≥ p rejected");
        byte[] yTooBig = V3Crypto.concat(new byte[]{4}, Arrays.copyOfRange(EJ, 1, 33),
                V3Crypto.to32(new BigInteger(1, Arrays.copyOfRange(EJ, 33, 65)).add(P)));
        check(!V3Crypto.isValidP256Point(yTooBig), "y + p (non-reduced) rejected");
        byte[] compressed = V3Crypto.concat(new byte[]{2}, Arrays.copyOfRange(EJ, 1, 33));
        check(!V3Crypto.isValidP256Point(compressed) && !V3Crypto.isValidP256Point(new byte[65]), "compressed / zero point rejected");
        byte[] fresh = V3Crypto.publicBytes(V3Crypto.generateEcKeyPair().getPublic());
        check(fresh.length == 65 && V3Crypto.isValidP256Point(fresh), "generated KeyPairGenerator(EC, secp256r1) key exports as 65 B SEC1");

        // ---------------------------------------------------------------- strict b64u / schema / URI
        check(V3Crypto.b64uDecode("AAECAwQFBgcICQoL=", 12) == null && V3Crypto.b64uDecode("AAEC+wQF", -1) == null
                && V3Crypto.b64uDecode("AAEC/wQF", -1) == null && V3Crypto.b64uDecode("AAEC AwQF", -1) == null
                && V3Crypto.b64uDecode("AB", -1) == null, "strict b64u rejects '=', '+', '/', whitespace, non-canonical tails");
        String withDedup = s(o(a(cases.get("envelopes")).get(0)), "envelope_json").replace("}", ",\"dedup_tag\":\"x\"}");
        check(V3Crypto.classifyEnvelopeStrict(u(withDedup)).equals("unknown_field")
                && V3Crypto.classifyEnvelopeStrict(u("{\"kind\":\"text\",\"text\":\"hi\"}")).equals("e2ee_required")
                && V3Crypto.classifyEnvelopeStrict(e8).equals("ok"), "S11 strict schema: unknown_field / e2ee_required");
        Envelope bad = Envelope.parse(e8);
        bad.metaKind = "otp";
        check(!bad.validate(), "meta_kind otp is rejected (D5)");
        PairUri pu = new PairUri();
        pu.via = "relay"; pu.relay = "https://relay.example.com/polaclip"; pu.room = room; pu.sid = sid; pu.inviteToken = invite;
        pu.exp = ts + 120; pu.name = "Owner Mac 主机";
        PairUri pb = PairUri.parse(pu.toString());
        check(pb != null && pb.relay.equals(pu.relay) && pb.name.equals(pu.name) && Arrays.equals(pb.inviteToken, invite),
                "polaclip://v3/pair relay URI round trip");
        check(PairUri.parse(pu.toString() + "&x=1") == null && PairUri.parse(pu.toString().replace("https%3A", "http%3A")) == null
                && PairUri.parse(pu.toString() + "&via=lan") == null, "URI: unknown / duplicate param and non-https relay rejected");
        check(PairUri.isLegacy("polaclip://e2ee?relay=x&room=y&auth=z&key=k") && PairUri.isLegacy("clipsync://abc")
                && PairUri.isLegacy("polaclip://pair?hub=x&token=y") && !PairUri.isLegacy(pu.toString()), "legacy v2 / v2.1 links flagged");
        V3Crypto.Grant gr = new V3Crypto.Grant();
        gr.roomId = room; gr.deviceId = dev; gr.ownerDeviceId = owner; gr.deviceSecret = dsec; gr.groupSecret = gs1;
        gr.keyEpoch = 1; gr.rosterRev = 2; gr.issuedAt = ts; gr.roster = r2; gr.relay = "https://relay.example.com";
        check(V3Crypto.Grant.parse(gr.json()) != null, "grant JSON round trip");
        String gj = V3Crypto.str(gr.json());
        check(V3Crypto.Grant.parse(u(gj.replace("{\"v\":3,", "{\"v\":3,\"owner_secret\":\"x\","))) == null
                && V3Crypto.Grant.parse(u(gj.replace("{\"v\":3,", "{\"v\":3,\"role\":\"owner\","))) == null,
                "grant with owner_secret / role rejected (N1)");

        // replay window
        V3Crypto.ReplayGuard rg = new V3Crypto.ReplayGuard();
        boolean rOk = rg.accept("a", "i", 5) && !rg.accept("a", "i", 5) && rg.accept("a", "i", 3) && rg.accept("a", "i", 100)
                && !rg.accept("a", "i", 30) && rg.accept("a", "i", 40) && !rg.accept("a", "i", 40) && rg.accept("a", "j", 1);
        check(rOk, "64-bit sliding replay window");

        // receiver content dedup: consecutive 15s dedup only (allows A -> B -> A & >15s re-copy)
        V3Crypto.ContentDedup cd = new V3Crypto.ContentDedup();
        long t0 = 1_764_000_000_000L;
        boolean cdOk = !cd.seen("text", "ip-hash", t0)
                && cd.seen("text", "ip-hash", t0 + 5_000L)
                && !cd.seen("text", "other-hash", t0 + 360_000L)
                && !cd.seen("text", "ip-hash", t0 + 480_000L)
                && !cd.seen("text", "ip-hash", t0 + 500_000L);
        check(cdOk, "content dedup suppresses consecutive <=15s only and allows A -> B -> A & >15s re-copy");

        System.out.println(fail == 0 ? "ALL PASS (" + pass + ")" : fail + " FAILED of " + (pass + fail));
        System.out.println("GATE1 vectors=" + vPass + "/" + vectors.size() + " negative=" + nPass + "/" + neg.size());
        System.exit(fail == 0 && vPass == 87 && nPass == 20 ? 0 : 1);
    }
}
