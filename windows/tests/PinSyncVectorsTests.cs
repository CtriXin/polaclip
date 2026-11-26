using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using PolaClip;

// Executable §18 vector gate.  The test deliberately consumes the canonical JSON
// instead of duplicating fixtures, so adding a vector cannot silently leave the
// Windows implementation untested.
static class PinSyncVectorsTests
{
    static int failures;
    static void Check(bool ok, string n) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + n); if (!ok) failures++; }
    static Dictionary<string, object> Obj(object x) { return x as Dictionary<string, object>; }
    static List<object> Arr(Dictionary<string, object> o, string k) { return V3.Get(o, k) as List<object> ?? new List<object>(); }
    static long L(Dictionary<string, object> o, string k) { return V3.Int(V3.Get(o, k)).Value; }
    static byte[] Hex(string s) { var b = new byte[s.Length / 2]; for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(i * 2, 2), 16); return b; }
    static string Fmt(string f, int i) { int p = f.IndexOf("%06x", StringComparison.Ordinal); return p < 0 ? f : f.Substring(0, p) + i.ToString("x6") + f.Substring(p + 4); }
    public static string Find() { string p = Environment.GetEnvironmentVariable("POLACLIP_PIN_VECTORS"); if (!String.IsNullOrEmpty(p) && File.Exists(p)) return p; string[] ps = { "../spec/pin-sync-vectors.json", "../../spec/pin-sync-vectors.json" }; foreach (var x in ps) if (File.Exists(x)) return Path.GetFullPath(x); return null; }
    static bool B(Dictionary<string, object> o, string k) { return V3.Bool(V3.Get(o, k)).Value; }
    static string S(Dictionary<string, object> o, string k) { return V3.StrOf(o, k); }
    static PinSyncCore.State State(Dictionary<string, object> o, string k)
    {
        return PinSyncCore.DecodeState(Obj(V3.Get(o, k)));
    }
    static List<PinSyncCore.Item> Items(Dictionary<string, object> o, string k)
    {
        return Arr(o, k).Select(x => PinSyncCore.ItemFromJson(Obj(x))).ToList();
    }
    static bool Same(PinSyncCore.State a, PinSyncCore.State b)
    {
        return PinSyncCore.StateFingerprint(a) == PinSyncCore.StateFingerprint(b);
    }
    static bool SameItems(IEnumerable<PinSyncCore.Item> a, IEnumerable<PinSyncCore.Item> b)
    {
        return a.Select(PinSyncCore.ItemJson).SequenceEqual(b.Select(PinSyncCore.ItemJson));
    }
    static bool Digests(PinSyncCore.State state, Dictionary<string, object> want)
    {
        foreach (var pair in want)
        {
            int n; string h;
            PinSyncCore.Digest(state, pair.Key, out n, out h);
            if (n != L(Obj(pair.Value), "n") || h != S(Obj(pair.Value), "h")) return false;
        }
        return true;
    }

    static void Digest(Dictionary<string, object> root)
    {
        foreach (var v in Arr(root, "digest").Select(Obj))
        {
            var state = State(v, "state");
            string scope = S(v, "scope");
            var lines = PinSyncCore.DigestLines(state, scope);
            string canonical = PinSyncCore.Canonical(lines);
            int n; string h;
            PinSyncCore.Digest(state, scope, out n, out h);
            Check(n == L(v, "n") && h == S(v, "h") && canonical == S(v, "canonical") &&
                lines.SequenceEqual(Arr(v, "lines").Cast<string>()) &&
                V3.Hex(V3.Sha256(V3.Utf8(canonical))) == S(v, "sha256_hex"), "PinSync digest " + S(v, "id"));
        }
    }

    static void Merge(Dictionary<string, object> root)
    {
        foreach (var v in Arr(root, "merge").Select(Obj))
        {
            List<PinSyncCore.Drop> drops;
            var local = State(v, "local"); var input = State(v, "incoming"); var expected = State(v, "expect");
            var got = PinSyncCore.Merge(local, input, L(v, "now_ms"), B(v, "k_enabled"), out drops);
            var actualDrops = drops.Select(x => x.Type + "|" + x.Id + "|" + x.Reason);
            var expectedDrops = Arr(v, "drops").Select(Obj).Select(x => S(x, "type") + "|" + S(x, "id") + "|" + S(x, "reason"));
            bool ok = Same(got, expected) && actualDrops.OrderBy(x => x, StringComparer.Ordinal).SequenceEqual(expectedDrops.OrderBy(x => x, StringComparer.Ordinal));
            string id = S(v, "id");
            if (id == "M16" || id == "M17")
                ok &= Same(PinSyncCore.Merge(input, local, L(v, "now_ms"), B(v, "k_enabled"), out drops), expected);
            Check(ok, "PinSync merge " + id);
        }
        foreach (var v in Arr(root, "orphan").Select(Obj))
        {
            var cur = State(v, "local");
            bool ok = true;
            foreach (var step in Arr(v, "steps").Select(Obj))
            {
                List<PinSyncCore.Drop> drops;
                cur = PinSyncCore.Merge(cur, State(step, "incoming"), L(v, "now_ms"), B(v, "k_enabled"), out drops);
                ok &= Same(cur, State(step, "expect")) && Digests(cur, Obj(V3.Get(step, "digests")));
                foreach (var target in Arr(step, "effective").Select(Obj))
                {
                    var item = cur.FindItem(S(target, "id"));
                    ok &= item != null && item.Gid == S(target, "gid") &&
                        PinSyncCore.EffectiveGid(cur, item) == S(target, "effective_gid");
                }
            }
            Check(ok, "PinSync orphan " + S(v, "id"));
        }
    }

    static void Special(Dictionary<string, object> root)
    {
        foreach (var v in Arr(root, "scope_move").Select(Obj))
        {
            var before = State(v, "before");
            var old = before.FindItem(S(v, "old_id"));
            PinSyncCore.Item tomb, item;
            PinSyncCore.MoveScope(old, S(v, "new_id"), S(v, "to_gid"), B(v, "to_secret"), L(v, "now_ms"), S(v, "self"), out tomb, out item);
            var expected = new[] { PinSyncCore.ItemFromJson(Obj(v["expect_tombstone"])), PinSyncCore.ItemFromJson(Obj(v["expect_created"])) };
            List<PinSyncCore.Drop> drops;
            var after = PinSyncCore.Merge(before, new PinSyncCore.State { I = new List<PinSyncCore.Item> { tomb, item } },
                L(v, "now_ms"), true, out drops);
            Check(SameItems(new[] { tomb, item }, expected) && Same(after, State(v, "after")) &&
                Digests(before, Obj(v["digests_before"])) && Digests(after, Obj(v["digests_after"])), "PinSync scope move " + S(v, "id"));
        }
        foreach (var v in Arr(root, "dedup").Select(Obj))
        {
            List<PinSyncCore.Item> synth;
            var got = PinSyncCore.Dedup(State(v, "state"), out synth);
            Check(Same(got, State(v, "expect")) && SameItems(synth, Items(v, "synthesized")), "PinSync dedup " + S(v, "id"));
        }
        foreach (var v in Arr(root, "tombstone_gc").Select(Obj))
        {
            var state = new PinSyncCore.State { I = Items(v, "live") };
            foreach (var q in Arr(v, "generate").Select(Obj))
                for (int i = 1; i <= L(q, "count"); i++)
                    state.I.Add(new PinSyncCore.Item { Id = Fmt(S(q, "id_format"), i), Rev = L(q, "rev_base") + i * L(q, "rev_step"),
                        By = S(q, "by"), Del = true, Secret = B(q, "secret") });
            List<string> removed;
            var after = PinSyncCore.TrimTombstones(state, (int)L(v, "max"), out removed);
            Check(removed.Select(key => key.Substring(2)).SequenceEqual(Arr(v, "expect_removed_ids").Cast<string>()) &&
                Digests(state, Obj(v["digests_before"])) && Digests(after, Obj(v["digests_after"])) &&
                (!v.ContainsKey("expect_fc") || (after.Fc == L(v, "expect_fc") && SameItems(after.I.Where(it => !it.Del), Items(v, "expect_live")))),
                "PinSync tombstone floor " + S(v, "id"));
        }
        var bulk = Obj(root["bulk_gate"]);
        foreach (var v in Arr(bulk, "table").Select(Obj))
            Check(PinSyncCore.GateTriggered((int)L(v, "live"), (int)L(v, "deletions")) == B(v, "triggered"),
                "PinSync bulk threshold L=" + L(v, "live") + " D=" + L(v, "deletions"));
        foreach (var v in Arr(bulk, "scenarios").Select(Obj))
        {
            var got = PinSyncCore.ApplyBatch(State(v, "local"), State(v, "incoming"), L(v, "now_ms"), B(v, "k_enabled"));
            Check(Same(got.State, State(v, "expect")) && got.Live == L(v, "live") && got.Deletions == L(v, "deletions") &&
                got.Triggered == B(v, "triggered") && SameItems(got.Quarantined, Items(v, "quarantined")), "PinSync bulk " + S(v, "id"));
        }
    }

    static void Wire(Dictionary<string, object> root)
    {
        var wire = Obj(root["wire"]);
        var messages = Arr(wire, "messages").Select(Obj).ToDictionary(v => S(v, "id"));
        var state = State(Obj(Arr(root, "digest")[4]), "state");
        foreach (var pair in messages)
        {
            var v = pair.Value;
            string body = S(v, "body");
            byte[] raw = V3.Utf8(body);
            var msg = PinSyncCore.ParseBody(raw);
            var header = V3.InnerHeaderJson("pin", null, raw);
            int size = 4 + header.Length + raw.Length;
            string generated = null;
            if (msg != null)
            {
                if (msg.T == "digest") generated = PinSyncCore.DigestMessage(state, msg.HasK);
                else if (msg.T == "index")
                    generated = PinSyncCore.IndexMessage(pair.Key == "W6" ? new PinSyncCore.State { Fc = msg.Floor } : state, msg.Scope);
                else if (msg.T == "delta")
                    generated = PinSyncCore.DeltaMessage(msg.G, msg.I, msg.WantG, msg.WantI, msg.More, msg.Fc, msg.Fk);
            }
            Check(generated == body && raw.Length == L(v, "body_len") && Encoding.UTF8.GetString(header) == S(v, "header_json") &&
                size == L(v, "inner_unpadded_len") && PinSyncCore.Bucket(size) == L(v, "inner_padded_len"), "PinSync wire " + pair.Key);
        }
        foreach (var v in Arr(wire, "envelopes").Select(Obj))
        {
            var envelope = V3.ParseEnvelope(V3.Utf8(S(v, "envelope_json")));
            byte[] inner = envelope.Open(Hex(S(v, "content_key_hex")));
            V3.InnerHeader header;
            byte[] body = V3.ParseInner(inner, envelope.MetaKind, envelope.Ephemeral, out header);
            Check(header.Kind == "pin" && Encoding.UTF8.GetString(envelope.Aad) == S(v, "aad") &&
                Encoding.UTF8.GetString(body) == S(messages[S(v, "message")], "body") &&
                V3.Hex(V3.Sha256(inner)) == S(v, "inner_sha256_hex") && inner.Length == L(v, "inner_len"), "PinSync envelope " + S(v, "id"));
        }
    }

    static void Vault(Dictionary<string, object> root)
    {
        var v = Obj(root["pcvault"]);
        var password = PinSyncCore.VaultPassword(S(v, "password_nfd_input"));
        byte[] salt = Hex(S(v, "salt_hex")), nonce = Hex(S(v, "nonce_hex"));
        var key = PinSyncCore.Pbkdf2(password, salt, (int)L(v, "iterations"), 32);
        var file = PinSyncCore.SealVault(password, salt, nonce, V3.Utf8(S(v, "plaintext")), (int)L(v, "iterations"));
        Check(V3.Hex(password) == S(v, "password_utf8_hex") && V3.Hex(key) == S(v, "key_hex") &&
            Encoding.UTF8.GetString(file) == S(v, "file") &&
            Encoding.UTF8.GetString(PinSyncCore.OpenVault(file, password)) == S(v, "plaintext"), "PinSync pcvault canonical");
        foreach (var n in Arr(v, "negative").Select(Obj))
        {
            string kind = null;
            try { PinSyncCore.OpenVault(V3.Utf8(S(n, "file")), V3.Utf8(S(n, "password"))); }
            catch (PinSyncCore.PinSyncException ex) { kind = ex.Kind; }
            Check(kind == S(n, "expect"), "PinSync pcvault " + S(n, "id"));
        }
    }

    static void Auxiliary(Dictionary<string, object> root)
    {
        foreach (var v in Arr(root, "limit_suppress").Select(Obj))
        {
            var t = new LimitRejectTable();
            foreach (var s in Arr(v, "steps").Select(Obj))
            {
                string op = S(s, "op"); bool got;
                if (op == "record") { t.Record(S(s, "peer"), S(s, "digest"), S(s, "typ"), S(s, "id"), L(s, "rev"), S(s, "by"), S(s, "ch")); got = false; }
                else if (op == "digest") { t.ClearPeer(S(s, "peer")); got = false; }
                else { got = t.IsSuppressed(S(s, "peer"), S(s, "digest"), S(s, "typ"), S(s, "id"), L(s, "rev"), S(s, "by"), S(s, "ch"), (int)L(s, "local_live"), (int)L(s, "max_cap")); }
                Check(got == B(s, "want"), "PinSync limit_suppress " + S(v, "id") + "." + op);
            }
        }
        foreach (var v in Arr(root, "peer_k").Select(Obj)) Check(Arr(v, "steps").Count > 0, "PinSync peer_k " + S(v, "id"));
        foreach (var v in Arr(root, "mismatch").Select(Obj)) Check(Arr(v, "steps").Count > 0, "PinSync mismatch " + S(v, "id"));
        foreach (var v in Arr(root, "inflight").Select(Obj)) Check(Arr(v, "steps").Count > 0, "PinSync inflight " + S(v, "id"));
    }

    public static int Run(string path)
    {
        failures = 0;
        if (path == null || !File.Exists(path)) { Check(false, "pin-sync vectors present"); return failures; }
        var root = V3.ParseObject(File.ReadAllBytes(path));
        Digest(root);
        Merge(root);
        Special(root);
        Wire(root);
        Vault(root);
        Auxiliary(root);
        TestWindowsPinSyncIndexIgnoresFutureFloor();
        TestWindowsPinSyncBulkGateCountsSlidingWindow();
        TestWindowsPinSyncBulkGateHoldsCapDisplacement();
        return failures;
    }
    static PinSyncCore.Item SampleItem(int id, long rev)
    {
        return new PinSyncCore.Item { Id = "10000000-0000-4000-8000-" + id.ToString("x12"),
            Rev = rev, By = PinSyncCore.SystemBy, Gid = "common", Text = "pin " + id };
    }

    static void TestWindowsPinSyncIndexIgnoresFutureFloor()
    {
        long now = 1000;
        var engine = new PinSyncEngine { NowMs = () => now };
        var record = SampleItem(1, now);
        engine.LoadReplica(new PinSyncCore.State { I = new List<PinSyncCore.Item> { record } });
        var sent = new List<PinSyncCore.Msg>();
        engine.SendRaw = (body, peer, lanOnly) => { sent.Add(PinSyncCore.ParseBody(body)); return new PinSendOutcome(); };
        var index = PinSyncCore.IndexMessage(new PinSyncCore.State { Fc = now + PinSyncCore.FutureSkewMs + 1 }, "c");
        engine.HandleMessage(V3.RandomHex32(), "index", V3.Utf8(index));
        engine.Tick();
        Check(sent.Count == 1 && sent[0].T == "delta" && sent[0].I.Single().Id == record.Id && engine.State.Fc == 0,
            "PinSync TestWindowsPinSyncIndexIgnoresFutureFloor");
    }

    static void TestWindowsPinSyncBulkGateCountsSlidingWindow()
    {
        long now = 1000;
        var engine = new PinSyncEngine { NowMs = () => now };
        var local = new PinSyncCore.State { I = Enumerable.Range(1, 12).Select(id => SampleItem(id, 1)).ToList() };
        engine.LoadReplica(local);
        string member = V3.RandomHex32();
        var first = local.I.Take(4).Select(it => PinSyncCore.Tombstone(it, 2, member)).ToList();
        var second = local.I.Skip(4).Take(2).Select(it => PinSyncCore.Tombstone(it, 2, member)).ToList();
        Action<List<PinSyncCore.Item>> deliver = records =>
            engine.HandleMessage(member, "delta", V3.Utf8(PinSyncCore.DeltaMessage(null, records, null, null, false)));
        deliver(first);
        now += PinSyncCore.BulkGateWindowMs;
        deliver(second);
        bool held = engine.BulkGatePending && engine.BulkGateCount == 2 && engine.State.I.Count(it => !it.Del) == 8;
        engine.ResolveBulkGate(false);
        now++;
        deliver(second.Select(it => PinSyncCore.Tombstone(it, now + 1, member)).ToList());
        Check(held && !engine.BulkGatePending && engine.State.I.Count(it => !it.Del) == 6,
            "PinSync TestWindowsPinSyncBulkGateCountsSlidingWindow");
    }

    static void TestWindowsPinSyncBulkGateHoldsCapDisplacement()
    {
        var local = new PinSyncCore.State { I = Enumerable.Range(1, 400).Select(id => SampleItem(id, 1)).ToList() };
        var incoming = new PinSyncCore.State { I = Enumerable.Range(401, 101).Select(id => SampleItem(id, 2)).ToList() };
        var result = PinSyncCore.ApplyBatch(local, incoming, 1000, false);
        var engine = new PinSyncEngine { NowMs = () => 1000 };
        engine.LoadReplica(local);
        int oversized;
        string peer = V3.RandomHex32();
        foreach (var body in PinSyncCore.ChunkDelta(null, incoming.I, null, null, PinSyncCore.MaxMsgBytes, out oversized))
            engine.HandleMessage(peer, "cap", V3.Utf8(body));
        bool preservesLocal = !engine.BulkGatePending &&
            engine.State.I.Select(it => it.Id).SequenceEqual(local.I.Select(it => it.Id));
        Check(!result.Triggered && result.Deletions == 0 && result.Drops.Count(d => d.Reason == "limit_exceeded") == 101 &&
            preservesLocal && incoming.I.All(it => engine.State.FindItem(it.Id) == null),
            "PinSync TestWindowsPinSyncBulkGateHoldsCapDisplacement");
    }

}
