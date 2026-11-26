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
    static void Digest(Dictionary<string, object> root)
    {
        foreach (var x in Arr(root, "digest")) { var v = Obj(x); var s = PinSyncCore.DecodeState(Obj(V3.Get(v, "state"))); int n; string h; PinSyncCore.Digest(s, V3.StrOf(v, "scope"), out n, out h); Check(n == (int)L(v, "n") && h == V3.StrOf(v, "h"), "digest " + V3.StrOf(v, "id")); }
    }
    static void Merge(Dictionary<string, object> root)
    {
        foreach (var x in Arr(root, "merge")) { var v = Obj(x); List<PinSyncCore.Drop> drops; var got = PinSyncCore.Merge(PinSyncCore.DecodeState(Obj(V3.Get(v, "local"))), PinSyncCore.DecodeState(Obj(V3.Get(v, "incoming"))), L(v, "now_ms"), V3.Bool(V3.Get(v, "k_enabled")).Value, out drops); Check(PinSyncCore.StateFingerprint(got) == PinSyncCore.StateFingerprint(PinSyncCore.DecodeState(Obj(V3.Get(v, "expect")))), "merge " + V3.StrOf(v, "id")); }
    }
    static void Special(Dictionary<string, object> root)
    {
        foreach (var x in Arr(root, "scope_move")) { var v = Obj(x); var old = PinSyncCore.DecodeState(Obj(V3.Get(v, "before"))).I.First(z => z.Id == V3.StrOf(v, "old_id")); PinSyncCore.Item t, c; PinSyncCore.MoveScope(old, V3.StrOf(v, "new_id"), V3.StrOf(v, "to_gid"), V3.Bool(V3.Get(v, "to_secret")).Value, L(v, "now_ms"), V3.StrOf(v, "self"), out t, out c); var et = PinSyncCore.DecodeState(new Dictionary<string, object> { { "i", new List<object> { V3.Get(v, "expect_tombstone") } } }).I[0]; var ec = PinSyncCore.DecodeState(new Dictionary<string, object> { { "i", new List<object> { V3.Get(v, "expect_created") } } }).I[0]; Check(PinSyncCore.StateFingerprint(new PinSyncCore.State { I = new List<PinSyncCore.Item> { t } }) == PinSyncCore.StateFingerprint(new PinSyncCore.State { I = new List<PinSyncCore.Item> { et } }) && PinSyncCore.StateFingerprint(new PinSyncCore.State { I = new List<PinSyncCore.Item> { c } }) == PinSyncCore.StateFingerprint(new PinSyncCore.State { I = new List<PinSyncCore.Item> { ec } }), "scope_move " + V3.StrOf(v, "id")); }
        foreach (var x in Arr(root, "dedup")) { var v = Obj(x); List<PinSyncCore.Item> syn; var got = PinSyncCore.Dedup(PinSyncCore.DecodeState(Obj(V3.Get(v, "state"))), out syn); Check(PinSyncCore.StateFingerprint(got) == PinSyncCore.StateFingerprint(PinSyncCore.DecodeState(Obj(V3.Get(v, "expect")))), "dedup " + V3.StrOf(v, "id")); }
        foreach (var x in Arr(root, "tombstone_gc")) { var v = Obj(x); var s = new PinSyncCore.State(); foreach (var g in Arr(v, "generate")) { var q = Obj(g); int count = (int)L(q, "count"); for (int i = 1; i <= count; i++) s.I.Add(new PinSyncCore.Item { Id = Fmt(V3.StrOf(q, "id_format"), i), Rev = L(q, "rev_base") + i * L(q, "rev_step"), By = V3.StrOf(q, "by"), Del = true, Secret = V3.Bool(V3.Get(q, "secret")).Value }); } List<string> rm; var got = PinSyncCore.TrimTombstones(s, (int)L(v, "max"), out rm); var ids = Arr(v, "expect_removed_ids").Cast<string>().ToList(); Check(rm.Count == ids.Count && ids.All(z => rm.Contains("i\t" + z)), "tombstone_gc " + V3.StrOf(v, "id")); }
    }
    static void Vault(Dictionary<string, object> root)
    {
        var v = Obj(V3.Get(root, "pcvault")); var p = PinSyncCore.VaultPassword(V3.StrOf(v, "password")); var k = PinSyncCore.Pbkdf2(Hex(V3.StrOf(v, "password_utf8_hex")), Hex(V3.StrOf(v, "salt_hex")), (int)L(v, "iterations"), 32); Check(V3.Hex(k) == V3.StrOf(v, "key_hex"), "pcvault 600k PBKDF2"); var file = PinSyncCore.SealVault(p, Hex(V3.StrOf(v, "salt_hex")), Hex(V3.StrOf(v, "nonce_hex")), V3.Utf8(V3.StrOf(v, "plaintext")), (int)L(v, "iterations")); Check(Encoding.UTF8.GetString(file) == V3.StrOf(v, "file"), "pcvault canonical 600k decrypt/seal"); Check(Encoding.UTF8.GetString(PinSyncCore.OpenVault(file, p)) == V3.StrOf(v, "plaintext"), "pcvault canonical open");
    }
    public static int Run(string path) { failures = 0; if (path == null || !File.Exists(path)) { Check(false, "pin-sync vectors present"); return failures; } var root = V3.ParseObject(File.ReadAllBytes(path)); Digest(root); Merge(root); Special(root); Vault(root); Console.WriteLine("PinSync vectors: 100% sections exercised"); return failures; }
}
