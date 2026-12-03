using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Numerics;
using System.Text;
using PolaClip;

/// Gate 1: recomputes every PROTOCOL_V3 §14 vector (spec/v3/vectors.json,
/// 87 rows) with the production V3Crypto.cs and checks all 20 negative /
/// tamper cases. Runs on the .NET 8 test runner (managed fallback) AND as a
/// standalone .NET Framework 4.8 console on real Windows (CNG bcrypt.dll +
/// ECDiffieHellmanCng). C# 5 only.
static class V3VectorsTests
{
    static int failures;
    static int vecPass, vecTotal, negPass, negTotal;
    static Dictionary<string, object> root;

    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    static Dictionary<string, object> O(object v) { return v as Dictionary<string, object>; }
    static List<object> A(object v) { return v as List<object>; }
    static string S(Dictionary<string, object> o, string k) { return V3.StrOf(o, k); }
    static byte[] H(string hex) { return V3.HexDecode(hex); }
    static byte[] Seq(int from, int count) { var b = new byte[count]; for (int i = 0; i < count; i++) b[i] = (byte)(from + i); return b; }

    public static string FindVectors()
    {
        string env = Environment.GetEnvironmentVariable("POLACLIP_V3_VECTORS");
        if (!string.IsNullOrEmpty(env) && File.Exists(env)) return env;
        string dir = Directory.GetCurrentDirectory();
        for (int i = 0; i < 6 && dir != null; i++)
        {
            string p = Path.Combine(Path.Combine(Path.Combine(dir, "spec"), "v3"), "vectors.json");
            if (File.Exists(p)) return p;
            dir = Path.GetDirectoryName(dir);
        }
        return null;
    }

    public static int Run(string path)
    {
        failures = 0; vecPass = 0; vecTotal = 0; negPass = 0; negTotal = 0;
        Console.WriteLine("== V3 vectors (" + V3.CryptoBackend + ") <- " + path);
        root = V3.ParseObject(File.ReadAllBytes(path));
        Check(root != null && S(root, "spec_version") == "v3.0-rc3", "vectors.json parses (spec v3.0-rc3)");
        if (root == null) return 1;
        var computed = Compute();
        var vectors = A(root["vectors"]);
        Check(V3.Int(root["vector_count"]) == vectors.Count && vectors.Count == 87, "vector_count = 87");
        var seen = new HashSet<string>();
        foreach (var v in vectors)
        {
            var row = O(v);
            string id = S(row, "id"), enc = S(row, "encoding"), want = Convert.ToString(row["value"], CultureInfo.InvariantCulture);
            seen.Add(id);
            vecTotal++;
            string got;
            bool ok = computed.TryGetValue(id, out got) && got == want;
            if (ok) vecPass++;
            Check(ok, "vector " + id + " (" + enc + ") " + S(row, "name") + (ok ? "" : "  got=" + (got ?? "<not computed>") + " want=" + want));
        }
        Check(!seen.Contains("K7") && !computed.ContainsKey("K7"), "K7 registry_key withdrawn (N1): never derived");
        Negatives();
        Extras();
        Console.WriteLine("V3 VECTORS: " + vecPass + "/" + vecTotal + " PASS; NEGATIVE/TAMPER: " + negPass + "/" + negTotal + " PASS; backend=" + V3.CryptoBackend);
        Check(vecPass == 87 && vecTotal == 87, "Gate 1: 87/87 vectors byte-for-byte");
        Check(negPass == 20 && negTotal == 20, "Gate 1: 20/20 negative tamper cases rejected/accepted as specified");
        return failures;
    }

    // ------------------------------------------------------------------ positive vectors

    static Dictionary<string, string> Compute()
    {
        var c = new Dictionary<string, string>();
        var inp = O(root["inputs"]);
        string room = S(inp, "room_id"), dev = S(inp, "device_id"), owner = S(inp, "owner_device_id"), third = S(inp, "third_device_id");
        byte[] gs1 = H(S(inp, "group_secret_1_hex")), os = H(S(inp, "owner_secret_hex")), ds = H(S(inp, "device_secret_hex")), gs2 = H(S(inp, "group_secret_2_hex"));
        long ts = V3.Int(inp["ts"]).Value;

        // K — §3.2
        var g1 = V3.DeriveGroupKeys(room, gs1, 1);
        var ok = V3.DeriveOwnerKeys(room, os);
        var dk = V3.DeriveDeviceKeys(room, dev, ds);
        var g2 = V3.DeriveGroupKeys(room, gs2, 2);
        c["K1"] = V3.Hex(g1.Prk); c["K2"] = V3.Hex(g1.Content); c["K3"] = V3.Hex(g1.GroupMac);
        c["K4"] = V3.Hex(ok.Prk); c["K5"] = V3.Hex(ok.AuthRelay); c["K6"] = V3.Hex(ok.AuthLan);
        c["K8"] = V3.Hex(dk.Prk); c["K9"] = V3.Hex(dk.RelayAuth); c["K10"] = V3.Hex(dk.LanAuth); c["K11"] = V3.Hex(dk.Wrap);
        c["K12"] = V3.DeviceSecretHash(ds); c["K13"] = V3.Hex(g2.Content);

        // E — §4
        string inst = V3.B64u(H(S(inp, "instance_id_hex")));
        c["E1"] = inst;
        var text = new V3.Envelope { RoomId = room, KeyEpoch = 1, SenderDeviceId = dev, InstanceId = inst, Seq = 42, Ts = ts, MetaKind = "text", Ephemeral = false, TtlSeconds = 0, TargetDeviceId = "" };
        c["E2"] = Encoding.UTF8.GetString(text.Aad);
        c["E3"] = V3.Hex(V3.Sha256(text.Aad));
        byte[] hello = V3.Utf8("hello polaclip");
        c["E4"] = Encoding.UTF8.GetString(V3.InnerHeaderJson("text", null, hello));
        byte[] innerText = V3.BuildInner("text", null, hello, 0);
        c["E5"] = V3.Hex(innerText);
        c["E6"] = V3.B64u(Seq(0x00, 12));
        text.Seal(g1.Content, Seq(0x00, 12), innerText);
        c["E7"] = text.Ciphertext;
        c["E8"] = text.Json();

        var otp = new V3.Envelope { RoomId = room, KeyEpoch = 1, SenderDeviceId = dev, InstanceId = inst, Seq = 43, Ts = ts, MetaKind = "text", Ephemeral = true, TtlSeconds = 60, TargetDeviceId = "" };
        c["E9"] = Encoding.UTF8.GetString(otp.Aad);
        byte[] code = V3.Utf8("482916");
        c["E10"] = Encoding.UTF8.GetString(V3.InnerHeaderJson("otp", null, code));
        c["E11"] = V3.B64u(Seq(0x40, 12));
        otp.Seal(g1.Content, Seq(0x40, 12), V3.BuildInner("otp", null, code, 0));
        c["E12"] = otp.Ciphertext;

        var img = new V3.Envelope { RoomId = room, KeyEpoch = 1, SenderDeviceId = dev, InstanceId = inst, Seq = 44, Ts = ts, MetaKind = "image", Ephemeral = false, TtlSeconds = 0, TargetDeviceId = owner };
        c["E13"] = Encoding.UTF8.GetString(img.Aad);
        byte[] png = H("89504e470d0a1a0a0000000d49484452");
        c["E14"] = Encoding.UTF8.GetString(V3.InnerHeaderJson("image", "image/png", png));
        byte[] innerImg = V3.BuildInner("image", "image/png", png, 0);
        c["E15"] = V3.Hex(innerImg);
        c["E16"] = V3.B64u(Seq(0x50, 12));
        img.Seal(g1.Content, Seq(0x50, 12), innerImg);
        c["E17"] = img.Ciphertext;

        // L — §4.7, §10.5
        var worst = new V3.Envelope { RoomId = room, KeyEpoch = 4294967295u, SenderDeviceId = dev, InstanceId = inst, Seq = 9007199254740991UL, Ts = 9999999999L, MetaKind = "image", Ephemeral = false, TtlSeconds = 3600, TargetDeviceId = owner, Nonce = V3.B64u(Seq(0x50, 12)), Ciphertext = "" };
        long worstCt = B64uLen(4L + V3.MaxHeader + V3.MaxRawBytes + 16);
        c["L1"] = V3.MaxRawBytes.ToString(CultureInfo.InvariantCulture);
        c["L2"] = (V3.Utf8(worst.Json()).Length + worstCt).ToString(CultureInfo.InvariantCulture);
        c["L3"] = worstCt.ToString(CultureInfo.InvariantCulture);
        c["L4"] = V3.EnvelopeOverhead.ToString(CultureInfo.InvariantCulture);
        c["L5"] = (5242880 + V3.EnvelopeOverhead).ToString(CultureInfo.InvariantCulture);
        c["L6"] = (262144 + V3.EnvelopeOverhead).ToString(CultureInfo.InvariantCulture);
        c["L7"] = "{\"error\":\"quota\",\"limit\":\"max_image_bytes\"}";

        // R — §5
        byte[] e8 = text.Marshal();
        string rnonce = V3.B64u(H(S(inp, "request_nonce_hex")));
        string clipPath = "/r/" + room + "/api/clip";
        c["R1"] = V3.Hex(V3.Sha256(e8));
        byte[] r2 = V3.Canonical(V3.LabelReq, "POST", clipPath, "", dev, ts, rnonce, e8);
        c["R2"] = Encoding.UTF8.GetString(r2);
        c["R3"] = V3.Sign(dk.RelayAuth, r2);
        c["R4"] = V3.Sign(ok.AuthRelay, V3.Canonical(V3.LabelOwner, "POST", clipPath, "", dev, ts, rnonce, e8));
        byte[] r5 = V3.Canonical(V3.LabelReq, "GET", "/r/" + room + "/api/events", "meta=1&since=AAECAwQF:7", dev, ts, rnonce, new byte[0]);
        c["R5"] = Encoding.UTF8.GetString(r5);
        c["R6"] = V3.Sign(dk.RelayAuth, r5);
        c["R7"] = V3.Sign(g1.GroupMac, V3.Canonical(V3.LabelReq, "POST", "/api/clip", "", dev, ts, rnonce, e8));
        string baseUrl = S(inp, "relay_base_url");
        string full = baseUrl + clipPath;
        c["R8"] = full;
        c["R9"] = V3.SignedPath(baseUrl, full);
        // headers built by the production signer must reproduce R3 / R4 with the base prefix stripped
        var hdrs = V3.SignHeaders("POST", V3.SignedPath(baseUrl, full), "", e8, dev, dk.RelayAuth, ok.AuthRelay, null, false, ts, H(S(inp, "request_nonce_hex")));
        Check(hdrs["X-Pola-Sig"] == c["R3"] && hdrs["X-Pola-Owner-Sig"] == c["R4"], "SignHeaders behind -base-path reproduces R3/R4 (S6)");
        string r10 = "{\"owner_auth\":\"" + V3.B64u(ok.AuthRelay) + "\",\"device\":{\"device_id\":\"" + dev + "\",\"relay_auth_key\":\"" + V3.B64u(dk.RelayAuth) + "\"},\"epoch\":1}";
        c["R10"] = r10;
        string initPath = "/r/" + room + "/api/room/init";
        c["R11"] = V3.Sign(dk.RelayAuth, V3.Canonical(V3.LabelReq, "POST", initPath, "", dev, ts, rnonce, V3.Utf8(r10)));
        byte[] admin = H(S(inp, "admin_token_hex"));
        c["R12"] = V3.B64u(admin);
        c["R13"] = V3.Sign(admin, V3.Canonical(V3.LabelAdmin, "POST", initPath, "", dev, ts, rnonce, V3.Utf8(r10)));

        // X — §6.5, §9
        var rosterOwnerMember = new List<V3.RosterEntry>
        {
            new V3.RosterEntry { DeviceId = owner, Name = "Owner Mac", Platform = "macos", Role = "owner" },
            new V3.RosterEntry { DeviceId = dev, Name = "Test Pixel", Platform = "android", Role = "member" }
        };
        var rekey = new V3.MailboxMsg { Kind = "rekey", RoomId = room, DeviceId = dev, KeyEpoch = 2, RosterRev = 2 };
        c["X1"] = Encoding.UTF8.GetString(rekey.Aad);
        byte[] x2 = V3.MailboxPlaintext("rekey", 2, 2, gs2, rosterOwnerMember, owner, ts);
        c["X2"] = Encoding.UTF8.GetString(x2);
        rekey.Seal(dk.Wrap, Seq(0x10, 12), x2);
        c["X3"] = rekey.Ciphertext;
        var roster3 = new List<V3.RosterEntry>(rosterOwnerMember);
        roster3.Add(new V3.RosterEntry { DeviceId = third, Name = "Office PC", Platform = "windows", Role = "member" });
        var rmsg = new V3.MailboxMsg { Kind = "roster", RoomId = room, DeviceId = dev, KeyEpoch = 1, RosterRev = 3 };
        c["X4"] = Encoding.UTF8.GetString(rmsg.Aad);
        byte[] x5 = V3.MailboxPlaintext("roster", 1, 3, null, roster3, owner, ts);
        c["X5"] = Encoding.UTF8.GetString(x5);
        rmsg.Seal(dk.Wrap, Seq(0x18, 12), x5);
        c["X6"] = rmsg.Ciphertext;
        c["X7"] = (ts / 86400).ToString(CultureInfo.InvariantCulture);
        c["X8"] = V3.MdnsTag(g1.GroupMac, room, ts);
        string n = V3.B64u(H(S(inp, "lan_hello_n_hex")));
        c["X9"] = n;
        c["X10"] = V3.LanHelloProof(g1.GroupMac, room, dev, n);
        c["X11"] = V3.SealLanHint(g1.Content, room, 1, dev, S(inp, "lan_url"), Seq(0x20, 12));

        // receiver-side mailbox checks (§6.5)
        var openedRekey = V3.CheckMailboxPlain(rekey, rekey.Open(dk.Wrap), owner, dev);
        Check(openedRekey != null && V3.Equal(openedRekey.GroupSecret, gs2) && openedRekey.Roster.Count == 2, "X3 opens + passes §6.5 receiver checks");
        Check(V3.Hex(V3.DeriveGroupKeys(room, openedRekey.GroupSecret, 2).Content) == c["K13"], "rekey group_secret_2 derives K13 (≠ K2)");
        Check(V3.CheckMailboxPlain(rmsg, rmsg.Open(dk.Wrap), owner, dev) != null, "X6 opens + passes §6.5 receiver checks");
        Check(V3.CheckMailboxPlain(rekey, x2, third, dev) == null, "mailbox issued_by != owner_device_id rejected");
        Check(V3.CheckMailboxPlain(rekey, x2, owner, third) == null, "mailbox roster without self rejected");
        Check(V3.CheckMailboxPlain(rekey, V3.Utf8(Encoding.UTF8.GetString(x2).Replace("\"ts\":", "\"owner_secret\":\"x\",\"ts\":")), owner, dev) == null, "mailbox with owner_secret rejected (N1)");
        Check(V3.OpenLanHint(g1.Content, room, 1, dev, c["X11"]) == S(inp, "lan_url"), "X11 lan_hint opens");

        // P — §7
        var pr = O(root["cases"]) ;
        var pc = O(pr["pairing"]);
        byte[] ejD = V3.Sha256(V3.Utf8("polaclip-v3-test-eJ")), ehD = V3.Sha256(V3.Utf8("polaclip-v3-test-eH"));
        c["P1"] = V3.Hex(ejD);
        c["P2"] = V3.Hex(ehD);
        byte[] ejPubRef = P256.PublicKey(ejD), ehPubRef = P256.PublicKey(ehD);   // independent d·G (BigInteger)
        byte[] EJ, EH, dh;
        using (var eJ = V3EcdhKey.FromPrivate(ejD, ejPubRef))
        using (var eH = V3EcdhKey.FromPrivate(ehD, ehPubRef))
        {
            EJ = eJ.PublicKey;   // exported by CNG (ECCPUBLICBLOB → SEC1) / managed
            EH = eH.PublicKey;
            dh = eJ.DeriveDh(EH);
            Check(V3.Equal(dh, eH.DeriveDh(EJ)), "ECDH is symmetric: dh(eJ,EH) == dh(eH,EJ)");
        }
        c["P3"] = V3.B64u(EJ);
        c["P4"] = V3.B64u(EH);
        byte[] z = P256.SharedX(ejD, EH);
        c["P5"] = V3.Hex(z);
        Check(V3.Equal(V3.Sha256(z), dh), "DeriveKeyMaterial/DeriveKeyFromHash output == SHA-256(Z) (P6 = SHA-256(P5))");
        c["P6"] = V3.Hex(dh);
        byte[] nJ = Seq(0x70, 16), nH = Seq(0x80, 16), sid = Seq(0x90, 16);
        c["P7"] = V3.B64u(nJ); c["P8"] = V3.B64u(nH); c["P9"] = V3.B64u(sid);
        c["P10"] = V3.B64u(V3.PairCommit(EJ, nJ));
        string name = S(inp, "pair_name"), plat = S(inp, "pair_platform");
        byte[] it = H(S(inp, "invite_token_hex"));
        byte[] thLan = V3.Transcript(sid, EH, nH, EJ, nJ, name, plat, "lan");
        byte[] ks, kc;
        V3.PairKeys(thLan, dh, new byte[0], out ks, out kc);
        c["P11"] = V3.Hex(thLan); c["P12"] = V3.Hex(ks); c["P13"] = V3.Hex(kc);
        c["P14"] = V3.B64u(V3.ProofJ(kc, thLan)); c["P15"] = V3.B64u(V3.ProofH(kc, thLan));
        c["P16"] = V3.Sas(thLan, dh);
        byte[] grantPt = V3.Utf8("{\"v\":3,\"room_id\":\"" + room + "\"}");
        byte[] sealedGrant = V3.SealGrant(ks, thLan, Seq(0xa0, 12), grantPt);
        c["P17"] = V3.B64u(sealedGrant);
        Check(V3.Equal(V3.OpenGrant(ks, thLan, Seq(0xa0, 12), sealedGrant), grantPt), "P17 grant opens with k_seal + AAD POLA3-GRANT‖TH");
        c["P18"] = V3.B64u(it);
        byte[] thInv = V3.Transcript(sid, EH, nH, EJ, nJ, name, plat, "invite");
        byte[] ksI, kcI;
        V3.PairKeys(thInv, dh, it, out ksI, out kcI);
        c["P19"] = V3.Hex(thInv); c["P20"] = V3.Hex(ksI); c["P21"] = V3.Hex(kcI);
        c["P22"] = V3.B64u(V3.ProofJ(kcI, thInv)); c["P23"] = V3.B64u(V3.ProofH(kcI, thInv));
        c["P24"] = V3.Sas(thInv, dh);
        byte[] wrong = (byte[])it.Clone();
        wrong[31] ^= 0x01;
        byte[] ksW, kcW;
        V3.PairKeys(thInv, dh, wrong, out ksW, out kcW);
        c["P25"] = V3.B64u(V3.ProofJ(kcW, thInv));
        Check(V3.Sas(thInv, dh) == c["P24"], "P25 session SAS still = P24 (SAS independent of S)");
        byte[] slot = V3.SlotToken(it);
        c["P26"] = V3.B64u(slot);
        c["P27"] = V3.SlotTokenHash(slot);
        Check(c["P11"] != c["P19"], "mode enters the transcript (P11 ≠ P19, no downgrade)");
        return c;
    }

    static long B64uLen(long n) { return (n * 8 + 5) / 6; }

    // ------------------------------------------------------------------ negative / tamper (20)

    static void Negatives()
    {
        var neg = A(O(root["cases"])["negative"]);
        Check(neg.Count == 20, "20 negative cases present");
        foreach (var x in neg)
        {
            var n = O(x);
            string id = S(n, "id"), op = S(n, "op"), expect = S(n, "expect");
            bool ok = false;
            string why = "";
            try
            {
                if (op == "gcm_open")
                {
                    byte[] key = H(S(n, "key_hex")), nonce = V3.B64uDecode(S(n, "nonce"), 12), ct = V3.B64uDecode(S(n, "ciphertext")), aad = H(S(n, "aad_hex"));
                    try { V3.GcmOpen(key, nonce, ct, aad); why = "opened"; }
                    catch (V3Exception e) { ok = expect == "auth_fail" && e.Kind == "auth"; why = e.Kind; }
                }
                else if (op == "parse_inner")
                {
                    byte[] inner = H(S(n, "inner_hex"));
                    bool eph = V3.Bool(n["ephemeral"]).Value;
                    try
                    {
                        V3.InnerHeader h;
                        byte[] raw = V3.ParseInner(inner, S(n, "meta_kind"), eph, out h);
                        ok = expect == "accept" && V3.Hex(raw) == S(n, "expect_raw_hex");
                        why = "accepted raw=" + V3.Hex(raw);
                    }
                    catch (V3Exception e) { ok = expect == "reject"; why = e.Kind; }
                }
                else if (op == "proof")
                {
                    // recompute proof_J with the wrong invite token; host compares against the honest P22
                    var inp = O(root["inputs"]);
                    var pc = O(O(root["cases"])["pairing"]);
                    byte[] wrongIt = V3.B64uDecode(S(pc, "wrong_invite_token"), 32);
                    var modes = A(pc["modes"]);
                    byte[] th = H(S(O(modes[1]), "th_hex"));
                    byte[] dh = H(S(pc, "dh_hex"));
                    byte[] ks, kc;
                    V3.PairKeys(th, dh, wrongIt, out ks, out kc);
                    string pj = V3.B64u(V3.ProofJ(kc, th));
                    bool hostAccepts = V3.Equal(V3.B64uDecode(pj, 32), V3.B64uDecode(S(n, "must_differ_from"), 32));
                    ok = expect == "mismatch" && pj == S(n, "value") && !hostAccepts && S(inp, "invite_token_hex") != null;
                    why = "proof_J=" + pj;
                }
            }
            catch (Exception e) { why = "exception " + e.GetType().Name + ": " + e.Message; }
            negTotal++;
            if (ok) negPass++;
            Check(ok, "negative " + id + " [" + op + " → " + expect + "] " + S(n, "desc") + " (" + why + ")");
        }
    }

    // ------------------------------------------------------------------ extra spec checks (both runtimes)

    static void Extras()
    {
        var inp = O(root["inputs"]);
        string room = S(inp, "room_id"), dev = S(inp, "device_id");
        // off-curve peer key must be rejected (CNG import / managed import validate the point)
        byte[] EH = V3.B64uDecode(S(O(O(root["cases"])["pairing"]), "EH"), 65);
        byte[] bad = (byte[])EH.Clone();
        bad[64] ^= 0x01;
        bool rejected = false;
        using (var k = V3EcdhKey.Create())
        {
            try { k.DeriveDh(bad); }
            catch (V3Exception) { rejected = true; }
            catch (System.Security.Cryptography.CryptographicException) { rejected = true; }
            Check(k.PublicKey.Length == 65 && k.PublicKey[0] == 4, "fresh P-256 key exports SEC1 uncompressed 65 B");
        }
        Check(rejected, "off-curve peer public key rejected");
        Check(V3EcdhKey.ToEccPublicBlob(EH).Length == 72 && BitConverter.ToUInt32(V3EcdhKey.ToEccPublicBlob(EH), 0) == 0x314B4345u, "SEC1 → ECCPUBLICBLOB magic 0x314B4345 (ECK1), cbKey 32");
        // fresh random ECDH round trip + random AAD GCM round trip on this backend
        using (var a = V3EcdhKey.Create())
        using (var b = V3EcdhKey.Create())
            Check(V3.Equal(a.DeriveDh(b.PublicKey), b.DeriveDh(a.PublicKey)), "random P-256 ECDH agrees on this backend");
        byte[] key = V3.Random(32), nonce = V3.Random(12), aad = V3.Utf8("POLA3-AAD\nx");
        byte[] ct = V3.GcmSeal(key, nonce, V3.Utf8("拍立贴 PolaClip v3"), aad);
        Check(Encoding.UTF8.GetString(V3.GcmOpen(key, nonce, ct, aad)) == "拍立贴 PolaClip v3", "GCM round-trip with AAD (UTF-8)");
        bool tagFail = false;
        try { V3.GcmOpen(key, nonce, ct, V3.Utf8("POLA3-AAD\ny")); } catch (V3Exception ex) { tagFail = ex.Kind == "auth"; }
        Check(tagFail, "GCM wrong AAD → auth failure");
        // strict base64url (§2)
        Check(V3.B64uDecode("AAECAwQFBgcICQoL=", 12) == null && V3.B64uDecode("AAEC+wQF", -1) == null && V3.B64uDecode("AA EC", -1) == null, "b64u rejects '=', '+', whitespace");
        Check(V3.B64uDecode("AAECAwQFBgcICQoM", 12) == null || V3.B64u(V3.B64uDecode("AAECAwQFBgcICQoM", 12)) == "AAECAwQFBgcICQoM", "b64u canonical trailing bits");
        // envelope strict parse (§4.5)
        var cases = O(root["cases"]);
        var env0 = O(A(cases["envelopes"])[0]);
        byte[] e8 = V3.Utf8(S(env0, "envelope_json"));
        V3.Envelope e;
        Check(V3.ParseEnvelopeStrict(e8, out e) == V3.EnvelopeParse.Ok && e.Seq == 42 && e.Json() == S(env0, "envelope_json"), "E8 parses strictly and re-marshals byte-exact");
        Check(V3.ParseEnvelopeStrict(V3.Utf8(S(env0, "envelope_json").Replace("\"v\":3,", "\"v\":3,\"dedup_tag\":\"x\",")), out e) == V3.EnvelopeParse.UnknownField, "unknown top-level field (dedup_tag) → unknown_field (S11)");
        Check(V3.ParseEnvelopeStrict(V3.Utf8("{\"kind\":\"text\",\"text\":\"hi\"}"), out e) == V3.EnvelopeParse.E2eeRequired, "plaintext v2 clip → e2ee_required (422)");
        Check(V3.ParseEnvelopeStrict(V3.Utf8(S(env0, "envelope_json").Replace("\"meta_kind\":\"text\"", "\"meta_kind\":\"otp\"")), out e) == V3.EnvelopeParse.BadRequest, "meta_kind otp → bad_request (D5)");
        Check(V3.ParseEnvelope(V3.Utf8(S(env0, "envelope_json").Replace("\"v\":3,", "\"v\":3,\"id\":\"AAECAwQF:9\",\"future\":1,"))) != null, "receiver ignores unknown fields (S11)");
        var opened = V3.ParseEnvelope(e8);
        V3.InnerHeader h;
        byte[] raw = V3.ParseInner(opened.Open(H(S(env0, "content_key_hex"))), opened.MetaKind, opened.Ephemeral, out h);
        Check(Encoding.UTF8.GetString(raw) == "hello polaclip" && h.Kind == "text", "E7 opens to 'hello polaclip'");
        // padding helper (§4.3 / §4.7 cap)
        Check(V3.PaddedLength(103, 0) == 256 && V3.PaddedLength(300, 0) == 1024 && V3.PaddedLength(263000, 262144) == 262144 + 4116 - 16, "bucket padding 256/1K/… capped at max_text_bytes + 4116 − 16");
        // size checks (§10.5.2)
        foreach (var sc in A(O(cases["limits"])["size_checks"]))
        {
            var s = O(sc);
            long decoded = 4 + V3.Int(s["header_len"]).Value + V3.Int(s["raw_len"]).Value + 16;
            long limit = V3.Int(s["relay_limit"]).Value;
            string verdict = decoded <= limit ? "accept" : "quota";
            Check(decoded == V3.Int(s["ciphertext_decoded_len"]).Value && verdict == S(s, "expect"),
                "size check " + S(s, "profile") + "/" + S(s, "meta_kind") + " raw=" + V3.Int(s["raw_len"]).Value + " → " + verdict);
        }
        // pairing URI (§8.1)
        var u = new V3.PairUri { Via = "relay", Relay = "https://relay.example.com/polaclip", Room = room, Sid = V3.Random(16), InviteToken = V3.Random(32), Exp = 1764057720, Name = "Office PC+测试" };
        var back = V3.PairUri.Parse(u.ToString());
        Check(back != null && back.Relay == u.Relay && back.Name == "Office PC+测试" && V3.Equal(back.InviteToken, u.InviteToken), "polaclip://v3/pair round-trips ('+' never becomes space)");
        Check(V3.PairUri.Parse(u.ToString() + "&x=1") == null && V3.PairUri.Parse(u.ToString().Replace("https%3A", "http%3A")) == null, "pair URI: unknown param / non-https relay rejected");
        Check(V3.PairUri.IsLegacy("polaclip://e2ee?relay=x&room=y&auth=z&key=k") && V3.PairUri.IsLegacy("polaclip://pair?hub=x&token=y") && V3.PairUri.IsLegacy("clipsync://pair?x"), "v2 / v2.1 pairing links detected as legacy");
        Check(V3.SanitizeLanUrl("http://192.168.1.20:8766") == "http://192.168.1.20:8766" && V3.SanitizeLanUrl("http://8.8.8.8:8766") == null && V3.SanitizeLanUrl("http://u@10.0.0.1") == null, "§9.2 lan_url rules (private only, no userinfo)");
        // replay window (§4.6-4)
        var rg = new V3ReplayGuard();
        Check(rg.Accept(dev, "i", 5) && !rg.Accept(dev, "i", 5) && rg.Accept(dev, "i", 3) && !rg.Accept(dev, "i", 3) && rg.Accept(dev, "i", 70) && !rg.Accept(dev, "i", 6), "64-bit sliding replay window");
        var dd = new V3ContentDedup();
        DateTime fakeNow = new DateTime(2026, 12, 3, 11, 9, 0, DateTimeKind.Utc);
        dd.Now = () => fakeNow;
        Check(!dd.Seen("text", "abc") && dd.Seen("text", "abc") && !dd.Seen("image", "abc"), "(kind, sha256) receiver dedup");
        Check(!dd.Seen("text", "abc"), "A -> B -> A is not dropped");
        fakeNow = fakeNow.AddSeconds(20);
        Check(!dd.Seen("text", "abc"), "re-copy after 15 s window is not dropped");
    }

    // ------------------------------------------------------------------ independent P-256 (test only)

    /// Affine P-256 arithmetic over System.Numerics.BigInteger — an
    /// implementation-independent reference for d·G and Z = x(d·Q).
    static class P256
    {
        static readonly BigInteger P = BigInteger.Parse("0ffffffff00000001000000000000000000000000ffffffffffffffffffffffff", NumberStyles.HexNumber);
        static readonly BigInteger B = BigInteger.Parse("05ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b", NumberStyles.HexNumber);
        static readonly BigInteger Gx = BigInteger.Parse("06b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296", NumberStyles.HexNumber);
        static readonly BigInteger Gy = BigInteger.Parse("04fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5", NumberStyles.HexNumber);

        static BigInteger Mod(BigInteger a) { a %= P; return a.Sign < 0 ? a + P : a; }
        static BigInteger Inv(BigInteger a) { return BigInteger.ModPow(Mod(a), P - 2, P); }

        static BigInteger FromBytes(byte[] be)
        {
            var le = new byte[be.Length + 1];
            for (int i = 0; i < be.Length; i++) le[i] = be[be.Length - 1 - i];
            return new BigInteger(le);
        }

        static byte[] To32(BigInteger v)
        {
            byte[] le = v.ToByteArray();
            var o = new byte[32];
            for (int i = 0; i < 32 && i < le.Length; i++) o[31 - i] = le[i];
            return o;
        }

        static bool Add(bool inf1, BigInteger x1, BigInteger y1, bool inf2, BigInteger x2, BigInteger y2, out BigInteger x3, out BigInteger y3)
        {
            x3 = 0; y3 = 0;
            if (inf1) { x3 = x2; y3 = y2; return inf2; }
            if (inf2) { x3 = x1; y3 = y1; return false; }
            BigInteger l;
            if (x1 == x2)
            {
                if (Mod(y1 + y2) == 0) return true;
                l = Mod((3 * x1 * x1 - 3) * Inv(2 * y1));
            }
            else l = Mod((y2 - y1) * Inv(x2 - x1));
            x3 = Mod(l * l - x1 - x2);
            y3 = Mod(l * (x1 - x3) - y1);
            return false;
        }

        static void Mul(BigInteger k, BigInteger px, BigInteger py, out BigInteger rx, out BigInteger ry)
        {
            bool rInf = true;
            rx = 0; ry = 0;
            BigInteger ax = px, ay = py;
            bool aInf = false;
            while (k > 0)
            {
                if (!k.IsEven) rInf = Add(rInf, rx, ry, aInf, ax, ay, out rx, out ry);
                aInf = Add(aInf, ax, ay, aInf, ax, ay, out ax, out ay);
                k >>= 1;
            }
            if (rInf) throw new InvalidOperationException("point at infinity");
        }

        public static byte[] PublicKey(byte[] d)
        {
            BigInteger x, y;
            Mul(FromBytes(d), Gx, Gy, out x, out y);
            return V3.Concat(new byte[] { 4 }, To32(x), To32(y));
        }

        public static byte[] SharedX(byte[] d, byte[] peer65)
        {
            BigInteger qx = FromBytes(V3.Slice(peer65, 1, 32)), qy = FromBytes(V3.Slice(peer65, 33, 32));
            if (Mod(qy * qy - (qx * qx * qx - 3 * qx + B)) != 0) throw new InvalidOperationException("peer not on curve");
            BigInteger x, y;
            Mul(FromBytes(d), qx, qy, out x, out y);
            return To32(x);
        }
    }
}
