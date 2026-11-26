using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
    /// PinSync v2 (PROTOCOL_V3.md §18): pinned pinboard records synchronized
    /// through ordinary v3 E2EE envelopes (inner kind "pin", meta_kind "text",
    /// ephemeral ttl 60). This file is a 1:1 port of the Go reference
    /// relay/internal/pinsync — every digest line, canonical byte string, JSON
    /// message body and .pcvault file is byte-exact with the other platforms.
    static class PinSyncCore
    {
        // §18.11 constants.
        public const int Version = 2;
        public const int MaxItems = 400;
        public const int MaxGroups = 12;
        public const int MaxTombstones = 500;
        public const int MaxBatchMessages = 64;
        public const int MaxItemTextBytes = 65536;
        public const int MaxTitleBytes = 256;
        public const int MaxGroupNameBytes = 64;
        public const int MaxSrcBytes = 128;
        public const int MaxMsgBytes = 180000;
        public const long FutureSkewMs = 600000;
        public const long BulkGateWindowMs = 600000;
        public const long MaxRev = (1L << 53) - 1;
        public const string GroupCommon = "common";
        public const string GroupSecret = "secret";
        public const string SystemBy = "00000000000000000000000000000000";
        public const string ScopeCommon = "c";
        public const string ScopeSecret = "k";
        public const int GateMinDeletes = 5;
        public const int GatePercent = 25;
        public const int RateMaxPerMin = 12;
        public const int QuotaBackoffSeconds = 120;
        public const int TtlSeconds = 60;
        public static readonly int[] TextBuckets = { 256, 1024, 4096, 16384, 65536, 262144 };

        // .pcvault v1 (§18.13).
        public const string VaultFormat = "pcvault";
        public const string VaultKDF = "PBKDF2-SHA256";
        public const string VaultAAD = "PCVAULT1";
        public const int VaultIter = 600000;
        public const int VaultMinPassphraseLen = 8;
        public const int VaultMaxIter = 2000000;
        public const long VaultMaxFileBytes = 64L * 1024 * 1024;

        // Drop reasons (§18.5).
        public const string DropInvalid = "invalid";
        public const string DropScopeOff = "scope_disabled";
        public const string DropFuture = "future_rev";
        public const string DropSecret = "secret_changed";

        public sealed class PinSyncException : Exception
        {
            public readonly string Kind;
            public PinSyncException(string kind) : base("pinsync: " + kind) { Kind = kind; }
        }

        public static readonly string VaultFormatError = "format_reject";
        public static readonly string VaultAuthError = "auth_fail";

        // ------------------------------------------------------------------ records

        public sealed class Group
        {
            public string Id = "", By = "", Name = "", Color = "";
            public long Rev, Ord;
            public bool Del;

            public Group Clone()
            {
                return new Group { Id = Id, By = By, Name = Name, Color = Color, Rev = Rev, Ord = Ord, Del = Del };
            }

            /// §18.3 record rules.
            public bool Valid()
            {
                if (!HeadOk(Id, Rev, By)) return false;
                if (Del) return Name == "" && Color == "" && Ord == 0;
                return TextOk(Name, 1, MaxGroupNameBytes) && ColorOk(Color) && Ord >= 0 && Ord <= MaxRev;
            }

            public bool PayloadEquals(Group o)
            {
                return o != null && Del == o.Del && (Del || (Name == o.Name && Color == o.Color && Ord == o.Ord));
            }
        }

        public sealed class Item
        {
            public string Id = "", By = "", Gid = "", Title = "", Text = "", Src = "";
            public long Rev, Cat, Ord;
            public bool Del, Secret;

            public Item Clone()
            {
                return new Item { Id = Id, By = By, Gid = Gid, Title = Title, Text = Text, Src = Src, Rev = Rev, Cat = Cat, Ord = Ord, Del = Del, Secret = Secret };
            }

            /// §18.3 record rules.
            public bool Valid()
            {
                if (!HeadOk(Id, Rev, By)) return false;
                if (Del) return Gid == "" && Title == "" && Text == "" && Src == "" && Cat == 0 && Ord == 0;
                if (Gid != GroupCommon && Gid != GroupSecret && !IsUuid(Gid)) return false;
                if (Gid == GroupSecret && !Secret) return false;
                return TextOk(Title, 0, MaxTitleBytes) && TextOk(Text, 1, MaxItemTextBytes) &&
                       TextOk(Src, 0, MaxSrcBytes) && Cat >= 0 && Cat <= MaxRev && Ord >= 0 && Ord <= MaxRev;
            }

            /// Full payload compare for pull-from-store; Cat is compared in whole
            /// seconds because the pinboard store keeps Unix seconds.
            public bool PayloadEquals(Item o)
            {
                if (o == null || Del != o.Del || Secret != o.Secret) return false;
                if (Del) return true;
                return Gid == o.Gid && Title == o.Title && Text == o.Text && Src == o.Src && Ord == o.Ord && Cat / 1000 == o.Cat / 1000;
            }
        }

        /// A replica: every record keyed by id; G and I are kept sorted by id.
        public sealed class State
        {
            public List<Group> G = new List<Group>();
            public List<Item> I = new List<Item>();
            public long Fc, Fk;

            public State Clone()
            {
                var s = new State();
                s.G.AddRange(G.Select(g => g.Clone()));
                s.I.AddRange(I.Select(i => i.Clone()));
                s.Fc = Fc; s.Fk = Fk;
                return s;
            }

            public Group FindGroup(string id) { return G.FirstOrDefault(g => g.Id == id); }
            public Item FindItem(string id) { return I.FirstOrDefault(i => i.Id == id); }
        }

        public sealed class Drop
        {
            public string Type, Id, Reason;
            public Drop() { }
            public Drop(string t, string id, string r) { Type = t; Id = id; Reason = r; }
        }

        // ------------------------------------------------------------------ field validation

        static bool HexChar(char c) { return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'); }

        public static bool IsUuid(string s)
        {
            if (s == null || s.Length != 36) return false;
            for (int i = 0; i < 36; i++)
            {
                char c = s[i];
                if (i == 8 || i == 13 || i == 18 || i == 23) { if (c != '-') return false; }
                else if (!HexChar(c)) return false;
            }
            return true;
        }

        public static bool IsBy(string s)
        {
            if (s == null || s.Length != 32) return false;
            for (int i = 0; i < 32; i++) if (!HexChar(s[i])) return false;
            return true;
        }

        static bool ColorOk(string s)
        {
            if (s == null || s.Length != 7 || s[0] != '#') return false;
            for (int i = 1; i < 7; i++)
            {
                char c = s[i];
                if (!(c >= '0' && c <= '9') && !(c >= 'A' && c <= 'F')) return false;
            }
            return true;
        }

        /// UTF-8 byte length in [min, max]; unpaired surrogates are not valid UTF-8.
        static bool TextOk(string s, int min, int max)
        {
            if (s == null) return false;
            for (int i = 0; i < s.Length; i++)
            {
                if (char.IsHighSurrogate(s[i]))
                {
                    if (i + 1 >= s.Length || !char.IsLowSurrogate(s[i + 1])) return false;
                    i++;
                }
                else if (char.IsLowSurrogate(s[i])) return false;
            }
            int n = Encoding.UTF8.GetByteCount(s);
            return n >= min && n <= max;
        }

        static bool HeadOk(string id, long rev, string by) { return IsUuid(id) && rev >= 1 && rev <= MaxRev && IsBy(by); }

        // ------------------------------------------------------------------ LWW

        /// (revA, byA) beats (revB, byB): higher rev, then bytewise-larger by (§18.5).
        public static bool Newer(long revA, string byA, long revB, string byB)
        {
            if (revA != revB) return revA > revB;
            return string.CompareOrdinal(byA, byB) > 0;
        }

        public static bool Newer(long revA, string byA, string chA, long revB, string byB, string chB)
        {
            if (revA != revB) return revA > revB;
            int c = string.CompareOrdinal(byA ?? "", byB ?? "");
            return c != 0 ? c > 0 : string.CompareOrdinal(chA ?? "", chB ?? "") > 0;
        }

        static string Ns(string s) { s = s ?? ""; return V3.Dec(Encoding.UTF8.GetByteCount(s)) + ":" + s; }
        public static string ContentHash(Group g)
        {
            string p = "g\n" + (g.Del ? "1" : "0") + "\n" + Ns(g.Name) + "\n" + Ns(g.Color) + "\n" + V3.Dec(g.Ord) + "\n";
            return V3.B64u(V3.Sha256(V3.Utf8(p)));
        }
        public static string ContentHash(Item i)
        {
            string p = "i\n" + (i.Del ? "1" : "0") + "\n" + (i.Secret ? "1" : "0") + "\n" + Ns(i.Gid) + "\n" + Ns(i.Title) + "\n" + Ns(i.Text) + "\n" + Ns(i.Src) + "\n" + V3.Dec(i.Cat) + "\n" + V3.Dec(i.Ord) + "\n";
            return V3.B64u(V3.Sha256(V3.Utf8(p)));
        }

        /// The rev a device assigns to its own write (§18.3).
        public static long LocalRev(long nowMs, long oldRev) { return oldRev + 1 > nowMs ? oldRev + 1 : nowMs; }

        public static State Sorted(State s)
        {
            var o = new State { Fc = s.Fc, Fk = s.Fk };
            o.G.AddRange(s.G.OrderBy(g => g.Id, StringComparer.Ordinal));
            o.I.AddRange(s.I.OrderBy(i => i.Id, StringComparer.Ordinal));
            return o;
        }

        // ------------------------------------------------------------------ digest (§18.7)

        public static List<string> DigestLines(State s, string scope)
        {
            var outL = new List<string>();
            long floor = scope == ScopeSecret ? s.Fk : s.Fc;
            if (floor > 0) outL.Add("f\t" + V3.Dec(floor));
            if (scope == ScopeCommon)
                foreach (var g in s.G) outL.Add("g\t" + g.Id + "\t" + V3.Dec(g.Rev) + "\t" + g.By + "\t" + (g.Del ? "1" : "0") + "\t" + (ContentHash(g)));
            bool want = scope == ScopeSecret;
            foreach (var it in s.I)
                if (it.Secret == want) outL.Add("i\t" + it.Id + "\t" + V3.Dec(it.Rev) + "\t" + it.By + "\t" + (it.Del ? "1" : "0") + "\t" + (ContentHash(it)));
            outL.Sort(StringComparer.Ordinal);
            return outL;
        }

        /// The exact byte string that is hashed: every line + "\n".
        public static string Canonical(List<string> lines)
        {
            var b = new StringBuilder();
            foreach (var l in lines) { b.Append(l); b.Append('\n'); }
            return b.ToString();
        }

        public static void Digest(State s, string scope, out int n, out string h)
        {
            var lines = DigestLines(s, scope);
            n = lines.Count;
            h = V3.B64u(V3.Sha256(V3.Utf8(Canonical(lines))));
        }

        // ------------------------------------------------------------------ merge (§18.5)

        static bool Newer(Group a, Group b)
        {
            return Newer(a.Rev, a.By, ContentHash(a), b.Rev, b.By, ContentHash(b));
        }

        static bool Newer(Item a, Item b)
        {
            return Newer(a.Rev, a.By, ContentHash(a), b.Rev, b.By, ContentHash(b));
        }

        static void KeepWinner<T>(Dictionary<string, T> records, string id, T record, Func<T, T, bool> newer)
        {
            T previous;
            if (!records.TryGetValue(id, out previous) || newer(record, previous)) records[id] = record;
        }

        static List<T> CapRecords<T>(Dictionary<string, T> records, HashSet<string> incoming,
            Func<T, bool> deleted, Func<T, long> rev, Func<T, string> by, Func<T, string> hash,
            int cap, string type, List<Drop> drops, HashSet<string> protectedIds = null)
        {
            var live = records.Where(x => !deleted(x.Value)).ToList();
            if (live.Count > cap)
            {
                var excess = live.OrderByDescending(x => protectedIds != null && protectedIds.Contains(x.Key))
                    .ThenByDescending(x => rev(x.Value))
                    .ThenByDescending(x => by(x.Value), StringComparer.Ordinal)
                    .ThenByDescending(x => hash(x.Value), StringComparer.Ordinal)
                    .ThenByDescending(x => x.Key, StringComparer.Ordinal).Skip(cap).OrderBy(x => x.Key, StringComparer.Ordinal);
                foreach (var pair in excess)
                {
                    records.Remove(pair.Key);
                    if (incoming.Contains(pair.Key)) drops.Add(new Drop(type, pair.Key, "limit_exceeded"));
                }
            }
            return records.OrderBy(x => x.Key, StringComparer.Ordinal).Select(x => x.Value).ToList();
        }

        // The cap limits admission of incoming live records.  It is never an
        // eviction policy for records already live on this replica.
        static List<T> AdmitRecords<T>(Dictionary<string, T> local, Dictionary<string, T> winners,
            Func<T, bool> deleted, Func<T, long> rev, Func<T, string> by, Func<T, string> hash,
            int cap, string type, List<Drop> drops)
        {
            var result = new Dictionary<string, T>(local, StringComparer.Ordinal);
            int live = result.Values.Count(x => !deleted(x));
            foreach (var pair in winners.OrderByDescending(x => deleted(x.Value) ? 0 : 1)
                .ThenByDescending(x => rev(x.Value)).ThenByDescending(x => by(x.Value), StringComparer.Ordinal)
                .ThenByDescending(x => hash(x.Value), StringComparer.Ordinal).ThenByDescending(x => x.Key, StringComparer.Ordinal))
            {
                T old;
                if (result.TryGetValue(pair.Key, out old))
                {
                    if (rev(pair.Value) > rev(old) || (rev(pair.Value) == rev(old) &&
                        (string.CompareOrdinal(by(pair.Value), by(old)) > 0 ||
                         (string.Equals(by(pair.Value), by(old), StringComparison.Ordinal) &&
                          string.CompareOrdinal(hash(pair.Value), hash(old)) > 0)))) result[pair.Key] = pair.Value;
                    continue;
                }
                if (deleted(pair.Value) || live < cap)
                {
                    result[pair.Key] = pair.Value;
                    if (!deleted(pair.Value)) live++;
                }
                else drops.Add(new Drop(type, pair.Key, "limit_exceeded"));
            }
            return result.OrderBy(x => x.Key, StringComparer.Ordinal).Select(x => x.Value).ToList();
        }

        public static bool ValidFloor(long floor, long nowMs)
        {
            return floor >= 0 && floor <= MaxRev && floor <= nowMs + FutureSkewMs;
        }

        static long MergeFloor(long local, long incoming, long nowMs, string scope, bool enabled, List<Drop> drops)
        {
            if (incoming != 0 && !enabled) drops.Add(new Drop("f", scope, DropScopeOff));
            else if (incoming > nowMs + FutureSkewMs) drops.Add(new Drop("f", scope, DropFuture));
            else if (!ValidFloor(incoming, nowMs)) drops.Add(new Drop("f", scope, DropInvalid));
            else return Math.Max(local, incoming);
            return local;
        }

        public static State Merge(State local, State inp, long nowMs, bool kEnabled, out List<Drop> drops)
        {
            return Merge(local, inp, nowMs, kEnabled, out drops, null);
        }

        static State Merge(State local, State inp, long nowMs, bool kEnabled, out List<Drop> drops, HashSet<string> protectedItems)
        {
            drops = new List<Drop>();
            long future = nowMs + FutureSkewMs;
            long fc = MergeFloor(local.Fc, inp.Fc, nowMs, ScopeCommon, true, drops);
            long fk = MergeFloor(local.Fk, inp.Fk, nowMs, ScopeSecret, kEnabled, drops);
            var localGroups = local.G.ToDictionary(g => g.Id, StringComparer.Ordinal);
            var localItems = local.I.ToDictionary(it => it.Id, StringComparer.Ordinal);
            var groups = new Dictionary<string, Group>(StringComparer.Ordinal);
            var items = new Dictionary<string, Item>(StringComparer.Ordinal);
            var incomingGroups = new HashSet<string>(StringComparer.Ordinal);
            var incomingItems = new HashSet<string>(StringComparer.Ordinal);
            foreach (var g in inp.G)
            {
                if (!g.Valid()) { drops.Add(new Drop("g", g.Id, DropInvalid)); continue; }
                if (g.Rev > future) { drops.Add(new Drop("g", g.Id, DropFuture)); continue; }
                if (g.Rev <= fc) { drops.Add(new Drop("g", g.Id, "stale_floor")); continue; }
                incomingGroups.Add(g.Id);
                KeepWinner(groups, g.Id, g, Newer);
            }
            foreach (var it in inp.I)
            {
                if (!it.Valid()) { drops.Add(new Drop("i", it.Id, DropInvalid)); continue; }
                if (it.Secret && !kEnabled) { drops.Add(new Drop("i", it.Id, DropScopeOff)); continue; }
                if (it.Rev > future) { drops.Add(new Drop("i", it.Id, DropFuture)); continue; }
                Item existing;
                if (localItems.TryGetValue(it.Id, out existing) && existing.Secret != it.Secret)
                { drops.Add(new Drop("i", it.Id, DropSecret)); continue; }
                if (it.Rev <= (it.Secret ? fk : fc)) { drops.Add(new Drop("i", it.Id, "stale_floor")); continue; }
                incomingItems.Add(it.Id);
                KeepWinner(items, it.Id, it, Newer);
            }
            foreach (var g in localGroups.Values.Where(g => g.Rev <= fc).ToList()) localGroups.Remove(g.Id);
            foreach (var it in localItems.Values.Where(it => it.Rev <= (it.Secret ? fk : fc)).ToList()) localItems.Remove(it.Id);
            groups = groups.Where(x => x.Value.Rev > fc).ToDictionary(x => x.Key, x => x.Value, StringComparer.Ordinal);
            items = items.Where(x => x.Value.Rev > (x.Value.Secret ? fk : fc)).ToDictionary(x => x.Key, x => x.Value, StringComparer.Ordinal);
            var acceptedGroups = AdmitRecords(localGroups, groups, g => g.Del, g => g.Rev, g => g.By, ContentHash, MaxGroups, "g", drops);
            var acceptedItems = AdmitRecords(localItems, items, it => it.Del, it => it.Rev, it => it.By, ContentHash, MaxItems, "i", drops);
            return new State
            {
                Fc = fc, Fk = fk,
                G = acceptedGroups,
                I = acceptedItems
            };
        }

        // ------------------------------------------------------------------ normalization (§18.6)

        /// Clears an item to its tombstone form, keeping id and secret.
        public static Item Tombstone(Item it, long rev, string by)
        {
            return new Item { Id = it.Id, Rev = rev, By = by, Del = true, Secret = it.Secret };
        }

        /// §18.6 N1: among live items with identical (secret, gid, text) the
        /// smallest id survives; every other one becomes a tombstone
        /// {rev = max(winner.rev, loser.rev) + 1, by = PIN_SYSTEM_BY}.
        public static State Dedup(State s, out List<Item> synthesized)
        {
            s = Sorted(s);
            var winner = new Dictionary<string, int>(StringComparer.Ordinal);
            synthesized = new List<Item>();
            for (int i = 0; i < s.I.Count; i++)
            {
                var it = s.I[i];
                if (it.Del) continue;
                // (secret, gid, text) — text compares by UTF-8 bytes == ordinal for BMP-free data;
                // ordinal string compare differs from byte compare only above ASCII, and the
                // key is equality (not ordering), so ordinal equality is exactly byte equality.
                string key = (it.Secret ? "1" : "0") + "\t" + it.Gid + "\t" + it.Text;
                int w;
                if (!winner.TryGetValue(key, out w)) { winner[key] = i; continue; }
                long rev = Math.Max(s.I[w].Rev, it.Rev);
                var t = Tombstone(it, rev + 1, SystemBy);
                s.I[i] = t;
                synthesized.Add(t);
            }
            return s;
        }

        public static State TrimTombstones(State s, int max, out List<string> removedKeys)
        {
            s = Sorted(s.Clone());
            var c = s.G.Where(g => g.Del).Select(g => g.Rev)
                .Concat(s.I.Where(it => it.Del && !it.Secret).Select(it => it.Rev));
            var k = s.I.Where(it => it.Del && it.Secret).Select(it => it.Rev);
            s.Fc = Math.Max(s.Fc, c.OrderByDescending(r => r).Skip(max).FirstOrDefault());
            s.Fk = Math.Max(s.Fk, k.OrderByDescending(r => r).Skip(max).FirstOrDefault());
            removedKeys = s.G.Where(g => g.Del && g.Rev <= s.Fc).Select(g => "g\t" + g.Id)
                .Concat(s.I.Where(it => it.Del && it.Rev <= (it.Secret ? s.Fk : s.Fc)).Select(it => "i\t" + it.Id))
                .OrderBy(id => id, StringComparer.Ordinal).ToList();
            s.G.RemoveAll(g => g.Del && g.Rev <= s.Fc);
            s.I.RemoveAll(it => it.Del && it.Rev <= (it.Secret ? s.Fk : s.Fc));
            foreach (var g in s.G)
                if (g.Rev <= s.Fc && s.Fc < MaxRev) { g.Rev = s.Fc + 1; g.By = SystemBy; }
            foreach (var it in s.I)
            {
                long floor = it.Secret ? s.Fk : s.Fc;
                if (it.Rev <= floor && floor < MaxRev) { it.Rev = floor + 1; it.By = SystemBy; }
            }
            return s;
        }

        /// N1 then N2.
        public static State Normalize(State s)
        {
            List<Item> syn; List<string> rm;
            s = Dedup(s, out syn);
            s = TrimTombstones(s, MaxTombstones, out rm);
            return s;
        }

        /// §18.6 N3 read-time view: a live item whose gid is not a built-in and
        /// does not name a live group is shown in "common". Never written back.
        public static string EffectiveGid(State s, Item it)
        {
            if (it.Gid == GroupCommon || it.Gid == GroupSecret) return it.Gid;
            var g = s.FindGroup(it.Gid);
            return g != null && !g.Del ? it.Gid : GroupCommon;
        }

        /// §18.4: changing `secret` re-IDs the item. Returns (tombstone of the
        /// old id in the old scope, new record in the new scope), both at
        /// rev = LocalRev(now, old.rev) written by self.
        public static void MoveScope(Item old, string newId, string toGid, bool toSecret, long nowMs, string self, out Item tomb, out Item created)
        {
            long rev = LocalRev(nowMs, old.Rev);
            created = old.Clone();
            created.Id = newId; created.Rev = rev; created.By = self; created.Gid = toGid; created.Secret = toSecret;
            tomb = Tombstone(old, rev, self);
        }

        // ------------------------------------------------------------------ bulk-delete gate (§18.9)

        /// D > max(5, 25% of L), in integers.
        public static bool GateTriggered(int live, int deletions)
        {
            return deletions > GateMinDeletes && deletions * 100 > live * GatePercent;
        }

        public sealed class BatchResult
        {
            public State State;
            public List<Drop> Drops = new List<Drop>();
            public int Live, Deletions;
            public bool Triggered;
            public List<Item> Quarantined = new List<Item>();
            public State Deferred = new State();
        }

        public sealed class DeletionEvent
        {
            public long AtMs;
            public string Id;
        }

        public static BatchResult ApplyBatch(State local, State inp, long nowMs, bool kEnabled)
        {
            var window = new List<DeletionEvent>();
            return ApplyBatchWindowed(local, inp, nowMs, kEnabled, window);
        }

        /// Applies an incoming batch and updates the accepted deletion window.
        public static BatchResult ApplyBatchWindowed(State local, State inp, long nowMs, bool kEnabled, List<DeletionEvent> window)
        {
            window.RemoveAll(ev => ev.AtMs < nowMs - BulkGateWindowMs || ev.AtMs > nowMs + FutureSkewMs);
            List<Drop> drops;
            var merged = Merge(local, inp, nowMs, kEnabled, out drops);
            var res = new BatchResult { Drops = drops };
            var after = merged.I.ToDictionary(it => it.Id, StringComparer.Ordinal);
            var live = new HashSet<string>(StringComparer.Ordinal);
            var deleted = new HashSet<string>(StringComparer.Ordinal);
            bool holdC = false, holdK = false;
            foreach (var it in local.I)
            {
                if (it.Del) continue;
                live.Add(it.Id);
                Item next;
                if (after.TryGetValue(it.Id, out next) && !next.Del) continue;
                deleted.Add(it.Id);
                long floor = it.Secret ? merged.Fk : merged.Fc;
                bool covered = it.Rev <= floor && floor > (it.Secret ? local.Fk : local.Fc);
                if (next != null) res.Quarantined.Add(next);
                else if (covered) res.Quarantined.Add(Tombstone(it, floor, SystemBy));
                if (covered && it.Secret) holdK = true;
                if (covered && !it.Secret) holdC = true;
            }
            int recent = window.Select(ev => ev.Id).Where(id => !live.Contains(id)).Distinct(StringComparer.Ordinal).Count();
            res.Live = live.Count;
            res.Deletions = deleted.Count;
            res.Triggered = res.Deletions > 0 && GateTriggered(res.Live + recent, res.Deletions + recent);
            if (res.Triggered)
            {
                var kept = new State { Fc = holdC ? local.Fc : inp.Fc, Fk = holdK ? local.Fk : inp.Fk, G = inp.G };
                kept.I.AddRange(inp.I.Where(it => !it.Del || !deleted.Contains(it.Id)));
                List<Drop> retryDrops;
                merged = Merge(local, kept, nowMs, kEnabled, out retryDrops, live);
                var deferredLive = new HashSet<string>(retryDrops.Where(d => d.Type == "i" && d.Reason == "limit_exceeded")
                    .Select(d => d.Id), StringComparer.Ordinal);
                res.Deferred.Fc = holdC ? inp.Fc : 0;
                res.Deferred.Fk = holdK ? inp.Fk : 0;
                res.Deferred.I.AddRange(inp.I.Where(it => it.Del ? deleted.Contains(it.Id) : deferredLive.Contains(it.Id)));
                res.Quarantined.Sort((a, b) => string.CompareOrdinal(a.Id, b.Id));
            }
            else
            {
                res.Quarantined.Clear();
                foreach (string id in deleted.OrderBy(id => id, StringComparer.Ordinal))
                    window.Add(new DeletionEvent { AtMs = nowMs, Id = id });
            }
            res.State = Normalize(merged);
            return res;
        }

        // ------------------------------------------------------------------ messages (§18.8)

        public static string GroupJson(Group g)
        {
            return "{\"id\":" + V3.JsonString(g.Id) + ",\"rev\":" + V3.Dec(g.Rev) + ",\"by\":" + V3.JsonString(g.By) +
                   ",\"del\":" + (g.Del ? "true" : "false") + ",\"name\":" + V3.JsonString(g.Name) +
                   ",\"color\":" + V3.JsonString(g.Color) + ",\"ord\":" + V3.Dec(g.Ord) + "}";
        }

        public static string ItemJson(Item it)
        {
            return "{\"id\":" + V3.JsonString(it.Id) + ",\"rev\":" + V3.Dec(it.Rev) + ",\"by\":" + V3.JsonString(it.By) +
                   ",\"del\":" + (it.Del ? "true" : "false") + ",\"gid\":" + V3.JsonString(it.Gid) +
                   ",\"title\":" + V3.JsonString(it.Title) + ",\"text\":" + V3.JsonString(it.Text) +
                   ",\"secret\":" + (it.Secret ? "true" : "false") + ",\"src\":" + V3.JsonString(it.Src) +
                   ",\"cat\":" + V3.Dec(it.Cat) + ",\"ord\":" + V3.Dec(it.Ord) + "}";
        }

        /// `t:"digest"`: sc.c always; sc.k iff the sender enabled scope k.
        public static string DigestMessage(State s, bool kEnabled)
        {
            int n; string h;
            Digest(s, ScopeCommon, out n, out h);
            var b = new StringBuilder("{\"v\":" + V3.Dec(Version) + ",\"t\":\"digest\",\"sc\":{\"c\":{\"n\":");
            b.Append(V3.Dec(n)).Append(",\"h\":").Append(V3.JsonString(h)).Append('}');
            if (kEnabled)
            {
                Digest(s, ScopeSecret, out n, out h);
                b.Append(",\"k\":{\"n\":").Append(V3.Dec(n)).Append(",\"h\":").Append(V3.JsonString(h)).Append('}');
            }
            return b.Append("}}").ToString();
        }

        /// `t:"index"`: one scope's [id, rev, by, del] tuples sorted by id; g is [] for s:"k".
        public static string IndexMessage(State s, string scope)
        {
            var b = new StringBuilder("{\"v\":" + V3.Dec(Version) + ",\"t\":\"index\",\"s\":").Append(V3.JsonString(scope)).Append(",\"g\":[");
            var st = Sorted(s);
            bool first = true;
            if (scope == ScopeCommon)
                foreach (var g in st.G)
                {
                    if (!first) b.Append(','); first = false;
                    b.Append('[').Append(V3.JsonString(g.Id)).Append(',').Append(V3.Dec(g.Rev)).Append(',')
                     .Append(V3.JsonString(g.By)).Append(',').Append(g.Del ? '1' : '0').Append(',').Append(V3.JsonString(ContentHash(g))).Append(']');
                }
            b.Append("],\"i\":[");
            first = true;
            bool want = scope == ScopeSecret;
            foreach (var it in st.I)
            {
                if (it.Secret != want) continue;
                if (!first) b.Append(','); first = false;
                b.Append('[').Append(V3.JsonString(it.Id)).Append(',').Append(V3.Dec(it.Rev)).Append(',')
                 .Append(V3.JsonString(it.By)).Append(',').Append(it.Del ? '1' : '0').Append(',').Append(V3.JsonString(ContentHash(it))).Append(']');
            }
            long floor = scope == ScopeSecret ? s.Fk : s.Fc;
            return b.Append("],\"f\":").Append(V3.Dec(floor)).Append("}").ToString();
        }

        /// `t:"delta"`: want.g and want.i always present; nil slices become [].
        public static string DeltaMessage(List<Group> g, List<Item> i, List<string> wantG, List<string> wantI, bool more, long fc = 0, long fk = 0)
        {
            var b = new StringBuilder("{\"v\":" + V3.Dec(Version) + ",\"t\":\"delta\",\"g\":[");
            bool first = true;
            foreach (var x in g ?? new List<Group>()) { if (!first) b.Append(','); first = false; b.Append(GroupJson(x)); }
            b.Append("],\"i\":[");
            first = true;
            foreach (var x in i ?? new List<Item>()) { if (!first) b.Append(','); first = false; b.Append(ItemJson(x)); }
            b.Append("],\"want\":{\"g\":[");
            first = true;
            foreach (var x in wantG ?? new List<string>()) { if (!first) b.Append(','); first = false; b.Append(V3.JsonString(x)); }
            b.Append("],\"i\":[");
            first = true;
            foreach (var x in wantI ?? new List<string>()) { if (!first) b.Append(','); first = false; b.Append(V3.JsonString(x)); }
            b.Append("]},\"more\":").Append(more ? "true" : "false");
            if (fc > 0) b.Append(",\"fc\":").Append(V3.Dec(fc));
            if (fk > 0) b.Append(",\"fk\":").Append(V3.Dec(fk));
            return b.Append('}').ToString();
        }

        /// The padded inner-frame size for an unpadded inner of n bytes (§18.2), or 0.
        public static int Bucket(int n)
        {
            foreach (var b in TextBuckets) if (n <= b) return b;
            return 0;
        }

        // ------------------------------------------------------------------ strict parsing of incoming bodies

        public sealed class Msg
        {
            public string T, Scope;
            public int Nc; public string Hc;             // digest sc.c
            public bool HasK; public int Nk; public string Hk;
            public List<string[]> IndexG = new List<string[]>();  // [id, rev, by, del, ch] as raw strings
            public List<string[]> IndexI = new List<string[]>();
            public List<Group> G = new List<Group>();
            public List<Item> I = new List<Item>();
            public List<string> WantG = new List<string>(), WantI = new List<string>();
            public bool More;
            public long Floor, Fc, Fk;
        }

        static string[] IndexTuple(object v)
        {
            var a = v as List<object>;
            if (a == null || a.Count != 5) return null;
            string id = a[0] as string, by = a[2] as string;
            long? rev = V3.Int(a[1]), del = V3.Int(a[3]);
            if (!IsUuid(id) || !IsBy(by) || rev == null || rev < 1 || rev > MaxRev || (del != 0 && del != 1)) return null;
            string ch = a[4] as string;
            if (V3.B64uDecode(ch, 32) == null) return null;
            return new[] { id, V3.Dec(rev.Value), by, V3.Dec(del.Value), ch };
        }

        static bool StrList(object v, List<string> into)
        {
            var a = v as List<object>;
            if (a == null) return false;
            foreach (var x in a)
            {
                string s = x as string;
                if (s == null) return false;
                into.Add(s);
            }
            return true;
        }

        /// Parses one PinSync message body. Returns null on any malformed shape
        /// (the caller silently drops it — §18.8 messages never error back).
        public static Msg ParseBody(byte[] raw)
        {
            if (raw == null || raw.Length > MaxMsgBytes) return null;
            var o = V3.ParseObject(raw);
            if (o == null) return null;
            if (V3.Int(V3.Get(o, "v")) != Version) return null;
            string t = V3.StrOf(o, "t");
            var m = new Msg { T = t };
            switch (t)
            {
                case "digest":
                    {
                        var sc = V3.Get(o, "sc") as Dictionary<string, object>;
                        var c = sc == null ? null : V3.Get(sc, "c") as Dictionary<string, object>;
                        if (c == null) return null;
                        long? n = V3.Int(V3.Get(c, "n")); string h = V3.StrOf(c, "h");
                        if (n == null || h == null) return null;
                        m.Nc = (int)n.Value; m.Hc = h;
                        var k = V3.Get(sc, "k") as Dictionary<string, object>;
                        if (k != null)
                        {
                            n = V3.Int(V3.Get(k, "n")); h = V3.StrOf(k, "h");
                            if (n == null || h == null) return null;
                            m.HasK = true; m.Nk = (int)n.Value; m.Hk = h;
                        }
                        return m;
                    }
                case "index":
                    {
                        string s = V3.StrOf(o, "s");
                        if (s != ScopeCommon && s != ScopeSecret) return null;
                        m.Scope = s;
                        var g = V3.Get(o, "g") as List<object>;
                        var i = V3.Get(o, "i") as List<object>;
                        if (g == null || i == null) return null;
                        long? floor = V3.Int(V3.Get(o, "f"));
                        if (floor == null || (s == ScopeSecret && g.Count != 0)) return null;
                        m.Floor = floor.Value;
                        foreach (var x in g) { var t4 = IndexTuple(x); if (t4 == null) return null; m.IndexG.Add(t4); }
                        foreach (var x in i) { var t4 = IndexTuple(x); if (t4 == null) return null; m.IndexI.Add(t4); }
                        return m;
                    }
                case "delta":
                    {
                        var g = V3.Get(o, "g") as List<object>;
                        var i = V3.Get(o, "i") as List<object>;
                        var want = V3.Get(o, "want") as Dictionary<string, object>;
                        bool? more = V3.Bool(V3.Get(o, "more"));
                        if (g == null || i == null || want == null || more == null) return null;
                        foreach (var x in g)
                        {
                            var record = x as Dictionary<string, object>;
                            m.G.Add(GroupFromJson(record) ?? new Group { Id = V3.StrOf(record, "id") ?? "" });
                        }
                        foreach (var x in i)
                        {
                            var record = x as Dictionary<string, object>;
                            m.I.Add(ItemFromJson(record) ?? new Item { Id = V3.StrOf(record, "id") ?? "" });
                        }
                        if (!StrList(V3.Get(want, "g"), m.WantG) || !StrList(V3.Get(want, "i"), m.WantI)) return null;
                        long? fc = V3.Int(V3.Get(o, "fc")), fk = V3.Int(V3.Get(o, "fk"));
                        if ((o.ContainsKey("fc") && fc == null) || (o.ContainsKey("fk") && fk == null) ||
                            fc < 0 || fk < 0 || fc > MaxRev || fk > MaxRev) return null;
                        m.Fc = fc ?? 0; m.Fk = fk ?? 0;
                        m.More = more.Value;
                        return m;
                    }
            }
            return null;
        }

        static bool RecHead(Dictionary<string, object> o, out string id, out long rev, out string by, out bool del)
        {
            id = V3.StrOf(o, "id"); by = V3.StrOf(o, "by");
            long? r = V3.Int(V3.Get(o, "rev"));
            bool? d = V3.Bool(V3.Get(o, "del"));
            rev = r ?? -1; del = d ?? false;
            return id != null && by != null && r != null && d != null;
        }

        public static Group GroupFromJson(Dictionary<string, object> o)
        {
            if (o == null) return null;
            string id, by; long rev; bool del;
            if (!RecHead(o, out id, out rev, out by, out del)) return null;
            string name = V3.StrOf(o, "name"), color = V3.StrOf(o, "color");
            long? ord = V3.Int(V3.Get(o, "ord"));
            if (name == null || color == null || ord == null) return null;
            return new Group { Id = id, Rev = rev, By = by, Del = del, Name = name, Color = color, Ord = ord.Value };
        }

        public static Item ItemFromJson(Dictionary<string, object> o)
        {
            if (o == null) return null;
            string id, by; long rev; bool del;
            if (!RecHead(o, out id, out rev, out by, out del)) return null;
            string gid = V3.StrOf(o, "gid"), title = V3.StrOf(o, "title"), text = V3.StrOf(o, "text"), src = V3.StrOf(o, "src");
            bool? secret = V3.Bool(V3.Get(o, "secret"));
            long? cat = V3.Int(V3.Get(o, "cat")), ord = V3.Int(V3.Get(o, "ord"));
            if (gid == null || title == null || text == null || src == null || secret == null || cat == null || ord == null) return null;
            return new Item { Id = id, Rev = rev, By = by, Del = del, Gid = gid, Title = title, Text = text, Secret = secret.Value, Src = src, Cat = cat.Value, Ord = ord.Value };
        }

        /// A whole {g, i} record set (vector `state` / delta `want` replies).
        public static State DecodeState(Dictionary<string, object> o)
        {
            var s = new State { Fc = V3.Int(V3.Get(o, "fc")) ?? 0, Fk = V3.Int(V3.Get(o, "fk")) ?? 0 };
            var g = o == null ? null : V3.Get(o, "g") as List<object>;
            var i = o == null ? null : V3.Get(o, "i") as List<object>;
            if (g != null) foreach (var x in g) { var r = GroupFromJson(x as Dictionary<string, object>); if (r != null) s.G.Add(r); }
            if (i != null) foreach (var x in i) { var r = ItemFromJson(x as Dictionary<string, object>); if (r != null) s.I.Add(r); }
            return Sorted(s);
        }

        /// Fingerprint used by tests / diagnostics: canonical record JSON of the whole state.
        public static string StateFingerprint(State s)
        {
            var st = Sorted(s);
            var b = new StringBuilder("{\"g\":[");
            for (int i = 0; i < st.G.Count; i++) { if (i > 0) b.Append(','); b.Append(GroupJson(st.G[i])); }
            b.Append("],\"i\":[");
            for (int i = 0; i < st.I.Count; i++) { if (i > 0) b.Append(','); b.Append(ItemJson(st.I[i])); }
            return b.Append("],\"fc\":").Append(V3.Dec(st.Fc)).Append(",\"fk\":").Append(V3.Dec(st.Fk)).Append('}').ToString();
        }

        // ------------------------------------------------------------------ §18.8.5 chunking

        /// Greedy "groups first, then items" slicing so every message body is
        /// ≤ maxBytes. want goes only on the first message; all but the last
        /// carry more:true. A single record that alone exceeds the limit is
        /// skipped (§18.8.5 "过大，未同步") and counted in `oversize`.
        public static List<string> ChunkDelta(List<Group> g, List<Item> i, List<string> wantG, List<string> wantI, int maxBytes, out int oversize, long fc = 0, long fk = 0)
        {
            var msgs = new List<string>();
            oversize = 0;
            var gg = g ?? new List<Group>();
            var ii = i ?? new List<Item>();
            int total = gg.Count + ii.Count;
            int idx = 0;
            bool firstMsg = true;
            var curG = new List<Group>();
            var curI = new List<Item>();
            while (idx < total || firstMsg)
            {
                // reserve room for this message's own JSON skeleton
                while (idx < total)
                {
                    int size = Encoding.UTF8.GetByteCount(DeltaMessage(curG, curI, firstMsg ? wantG : null, firstMsg ? wantI : null, true, firstMsg ? fc : 0, firstMsg ? fk : 0));
                    string cand = idx < gg.Count ? GroupJson(gg[idx]) : ItemJson(ii[idx - gg.Count]);
                    int sep = (idx < gg.Count ? curG.Count : curI.Count) > 0 ? 1 : 0;
                    if (size + Encoding.UTF8.GetByteCount(cand) + sep > maxBytes)
                    {
                        if (curG.Count + curI.Count == 0)
                        {
                            // this record alone overflows → drop it per §18.8.5
                            oversize++; idx++; continue;
                        }
                        break;
                    }
                    if (idx < gg.Count) curG.Add(gg[idx]); else curI.Add(ii[idx - gg.Count]);
                    idx++;
                }
                bool last = idx >= total;
                msgs.Add(DeltaMessage(curG, curI, firstMsg ? wantG : null, firstMsg ? wantI : null, !last && (msgs.Count + 1) % MaxBatchMessages != 0, firstMsg ? fc : 0, firstMsg ? fk : 0));
                firstMsg = false;
                curG = new List<Group>();
                curI = new List<Item>();
                if (last) break;
            }
            return msgs;
        }

        // ------------------------------------------------------------------ .pcvault v1 (§18.13)

        public static bool ValidVaultPassphrase(string value)
        {
            if (value == null || !TextOk(value, 1, int.MaxValue)) return false;
            int length = 0;
            foreach (char c in value) if (!char.IsLowSurrogate(c)) length++;
            return length >= VaultMinPassphraseLen;
        }

        /// UTF-8(NFC(passphrase)) — never trimmed, never case-folded.
        public static byte[] VaultPassword(string passphrase)
        {
            return V3.Utf8((passphrase ?? "").Normalize(NormalizationForm.FormC));
        }

        /// RFC 8018 PBKDF2-HMAC-SHA256 (4.7.2+; identical bytes on .NET 8).
        public static byte[] Pbkdf2(byte[] password, byte[] salt, int iterations, int dkLen)
        {
            using (var kdf = new Rfc2898DeriveBytes(password, salt, iterations, HashAlgorithmName.SHA256))
                return kdf.GetBytes(dkLen);
        }

        static readonly string[] VaultFields = { "format", "v", "kdf", "iterations", "salt", "nonce", "payload" };

        static byte[] DecB64u(string s, int n)
        {
            if (s == null || s.IndexOfAny(new[] { '=', '+', '/', ' ', '\t', '\r', '\n' }) >= 0) return null;
            byte[] b = V3.B64uDecode(s);
            if (b == null || (n >= 0 && b.Length != n)) return null;
            return b;
        }

        /// Serializes the exact seven-member .pcvault v1 file (member order is
        /// the reference order so re-sealing is byte-identical).
        public static byte[] SealVault(byte[] password, byte[] salt, byte[] nonce, byte[] plaintext, int iterations)
        {
            byte[] key = Pbkdf2(password, salt, iterations, 32);
            byte[] ct = V3.GcmSeal(key, nonce, plaintext, V3.Utf8(VaultAAD));
            string file = "{\"format\":\"pcvault\",\"v\":1,\"kdf\":\"PBKDF2-SHA256\",\"iterations\":" + V3.Dec(iterations) +
                          ",\"salt\":" + V3.JsonString(V3.B64u(salt)) + ",\"nonce\":" + V3.JsonString(V3.B64u(nonce)) +
                          ",\"payload\":" + V3.JsonString(V3.B64u(ct)) + "}";
            return V3.Utf8(file);
        }

        /// Builds the vault plaintext JSON: live records only; sc lists covered scopes.
        public static byte[] VaultPlaintext(State s, long exportedAtMs, bool includeSecret)
        {
            var st = Sorted(s);
            var b = new StringBuilder("{\"v\":1,\"exported_at\":").Append(V3.Dec(exportedAtMs)).Append(",\"sc\":[\"c\"");
            if (includeSecret) b.Append(",\"k\"");
            b.Append("],\"g\":[");
            bool first = true;
            foreach (var g in st.G) { if (g.Del) continue; if (!first) b.Append(','); first = false; b.Append(GroupJson(g)); }
            b.Append("],\"i\":[");
            first = true;
            foreach (var it in st.I)
            {
                if (it.Del || (it.Secret && !includeSecret)) continue;
                if (!first) b.Append(','); first = false; b.Append(ItemJson(it));
            }
            return V3.Utf8(b.Append("]}").ToString());
        }

        /// Parses + decrypts a .pcvault file with the §18.13 reader rules, in
        /// order: size → exactly 7 members → format/v/kdf/iterations → strict
        /// b64u sizes → derive → GCM open. Throws PinSyncException with
        /// Kind = format_reject | auth_fail.
        public static byte[] OpenVault(byte[] file, byte[] password)
        {
            if (file == null || file.Length > VaultMaxFileBytes) throw new PinSyncException(VaultFormatError);
            var top = V3.ParseObject(file);
            if (top == null || top.Count != VaultFields.Length) throw new PinSyncException(VaultFormatError);
            foreach (var k in VaultFields) if (!top.ContainsKey(k)) throw new PinSyncException(VaultFormatError);
            if (V3.StrOf(top, "format") != VaultFormat) throw new PinSyncException(VaultFormatError);
            long? v = V3.Int(V3.Get(top, "v")), it = V3.Int(V3.Get(top, "iterations"));
            if (v != 1 || V3.StrOf(top, "kdf") != VaultKDF || it == null || it.Value < VaultIter || it.Value > VaultMaxIter)
                throw new PinSyncException(VaultFormatError);
            byte[] salt = DecB64u(V3.StrOf(top, "salt"), 16);
            byte[] nonce = DecB64u(V3.StrOf(top, "nonce"), 12);
            byte[] ct = DecB64u(V3.StrOf(top, "payload"), -1);
            if (salt == null || nonce == null || ct == null || ct.Length < 16) throw new PinSyncException(VaultFormatError);
            byte[] key = Pbkdf2(password, salt, (int)it.Value, 32);
            try { return V3.GcmOpen(key, nonce, ct, V3.Utf8(VaultAAD)); }
            catch (V3Exception) { throw new PinSyncException(VaultAuthError); }
        }
    }

    // ====================================================================== runtime engine (§18.8.4, §18.9, §18.10)

    /// The result of one engine→transport send, mapped from the relay/hub answer.
    sealed class PinSendOutcome
    {
        public enum Kind { Sent, Failed, Quota, Stale }
        public Kind Code = Kind.Sent;
        public long RetryAfterSec;
    }

    /// Capacity drops are remembered per peer and digest so a full replica does
    /// not ask for the same record on every index exchange.
    sealed class LimitRejectTable
    {
        readonly object gate = new object();
        readonly HashSet<string> rows = new HashSet<string>(StringComparer.Ordinal);
        static string Key(string peer, string digest, string typ, string id, long rev, string by, string ch)
        { return (peer ?? "") + "|" + (digest ?? "") + "|" + (typ ?? "") + "|" + (id ?? "") + "|" + rev.ToString(System.Globalization.CultureInfo.InvariantCulture) + "|" + (by ?? "") + "|" + (ch ?? ""); }
        public void Record(string peer, string digest, string typ, string id, long rev, string by, string ch)
        { lock (gate) rows.Add(Key(peer, digest, typ, id, rev, by, ch)); }
        public bool IsSuppressed(string peer, string digest, string typ, string id, long rev, string by, string ch, int localLive, int maxCap)
        { if (localLive < maxCap) return false; lock (gate) return rows.Contains(Key(peer, digest, typ, id, rev, by, ch)); }
        public void ClearPeer(string peer) { lock (gate) rows.RemoveWhere(x => x.StartsWith((peer ?? "") + "|", StringComparison.Ordinal)); }
        public void ClearAll() { lock (gate) rows.Clear(); }
    }

    /// PinSync protocol flow for one replica: digests, index/delta exchanges,
    /// batching, the §18.9 quarantine, §18.10 rate limiting and §18.12 state
    /// wipes. All transport/UI effects go through delegates; the engine itself
    /// is platform- and UI-free (unit-testable like the core).
    sealed class PinSyncEngine
    {
        readonly object gate = new object();

        /// Authoritative replica: every record incl. tombstones (§18.3).
        public PinSyncCore.State State = new PinSyncCore.State();
        /// peer_k[P] — peer enabled scope k, learned from its digest/index.
        readonly Dictionary<string, uint> peerK = new Dictionary<string, uint>(StringComparer.Ordinal);
        /// §18.9 quarantine: tombstones held back until the user decides.
        readonly List<PinSyncCore.Item> quarantined = new List<PinSyncCore.Item>();
        readonly List<PinSyncCore.State> deferredBatches = new List<PinSyncCore.State>();
        readonly List<PinSyncCore.DeletionEvent> deletionWindow = new List<PinSyncCore.DeletionEvent>();
        int heldDeletions;

        sealed class WantRequest
        {
            public string Peer, By, Hash;
            public long Rev, ExpiresAt;
        }

        const long WantInflightMs = 30000;
        const long WantSuppressionMs = 600000;
        readonly Dictionary<string, WantRequest> inflight = new Dictionary<string, WantRequest>(StringComparer.Ordinal);
        readonly Dictionary<string, WantRequest> requested = new Dictionary<string, WantRequest>(StringComparer.Ordinal);
        readonly Dictionary<string, long> suppressed = new Dictionary<string, long>(StringComparer.Ordinal);
        /// Open delta batches: "sender|instance" → accumulated records.
        readonly Dictionary<string, BatchBuf> batches = new Dictionary<string, BatchBuf>(StringComparer.Ordinal);
        /// (sender|scope) → when we last answered its digest with an index (30 s cap).
        readonly Dictionary<string, DateTime> indexAnswered = new Dictionary<string, DateTime>(StringComparer.Ordinal);
        /// §18.10 rolling 60 s send window (relay + LAN count once: engine-level).
        readonly List<DateTime> sendLog = new List<DateTime>();
        /// §18.10 relay 429: no PinSync over the relay until then (LAN unaffected).
        DateTime relayBackoff = DateTime.MinValue;

        sealed class OutMsg { public string Target, Body; public DateTime Due; public bool Queueable; public uint Epoch; }
        readonly List<OutMsg> pending = new List<OutMsg>();

        sealed class BatchBuf
        {
            public List<PinSyncCore.Group> G = new List<PinSyncCore.Group>();
            public List<PinSyncCore.Item> I = new List<PinSyncCore.Item>();
            public List<string> WantG = new List<string>(), WantI = new List<string>();
            public DateTime Last;
            public bool Ended;
            public long Fc, Fk;
            public int Count;
        }

        /// Local-write debounce (§18.8.4): 1 s quiet, at most 5 s merge.
        readonly List<PinSyncCore.Group> dirtyG = new List<PinSyncCore.Group>();
        readonly List<PinSyncCore.Item> dirtyI = new List<PinSyncCore.Item>();
        DateTime dirtyFirst = DateTime.MinValue, dirtyLast = DateTime.MinValue;
        /// Scheduled digest broadcast (T1/T3/T4/T5), or MinValue.
        DateTime digestDue = DateTime.MinValue;
        /// T2 heartbeat: next periodic digest, or MinValue (§18.12).
        DateTime heartbeatDue = DateTime.MinValue;
        readonly Random rng = new Random();

        // —— wiring (all required before use) ——
        public Func<long> NowMs = () => (long)(DateTime.UtcNow - new DateTime(1970, 1, 1)).TotalMilliseconds;
        /// This device's `by`: group device_id when paired, else the stable local id.
        public Func<string> SelfBy = () => "00000000000000000000000000000000";
        public Func<bool> KEnabled = () => false;
        public Func<bool> OutboundEnabled = () => true;
        public bool RetentionPaused;
        /// Online roster device_ids (peers only) — used to address scope-k deltas.
        public Func<HashSet<string>> OnlinePeerIds = () => new HashSet<string>();
        public Func<uint> CurrentEpoch = () => 0;
        public Func<string, bool> IsActivePeer = id => true;
        public Func<string, string> PeerName = id => "设备";
        /// Sends one body (target "" = broadcast). The third arg suppresses the
        /// relay leg during a §18.10 429 backoff (LAN direct stays unaffected).
        /// The engine applies §18.10 budgeting before calling it.
        public Func<byte[], string, bool, PinSendOutcome> SendRaw = (b, t, l) => new PinSendOutcome { Code = PinSendOutcome.Kind.Failed };
        /// Pushes the merged replica into the pinboard store (engine → store).
        public Action<PinSyncCore.State> ApplyStore = s => { };
        /// §18.9 non-blocking ask: (peer display name, deletion count).
        public Action<string, int> BulkGateAsk = (n, d) => { };
        /// Records changed by a remote batch → pinboard store got new bytes.
        public Action RemoteApplied = () => { };

        // ------------------------------------------------------------------ §18.10 budgeting

        bool BudgetOk(DateTime now)
        {
            sendLog.RemoveAll(d => (now - d).TotalSeconds >= 60);
            return sendLog.Count < PinSyncCore.RateMaxPerMin;
        }

        void Enqueue(string target, string body, double delaySec, bool queueable)
        {
            if (!OutboundEnabled()) return;
            pending.Add(new OutMsg { Target = target, Body = body, Due = DateTime.UtcNow.AddSeconds(delaySec),
                Queueable = queueable, Epoch = CurrentEpoch() });
        }

        /// Flushes due sends within the §18.10 budget. Over-budget digest/index
        /// messages are dropped; delta slices are deferred (MAY queue, §18.10).
        void Drain(DateTime now)
        {
            if (!OutboundEnabled()) { pending.Clear(); return; }
            for (int i = 0; i < pending.Count; i++)
            {
                var m = pending[i];
                if (m.Epoch != CurrentEpoch()) { pending.RemoveAt(i--); continue; }
                var message = PinSyncCore.ParseBody(V3.Utf8(m.Body));
                bool allowK = KEnabled() && PeerHasK(m.Target);
                if (message == null || ((message.Scope == "k" || message.Fk > 0 || message.I.Any(it => it.Secret)) && !allowK))
                { pending.RemoveAt(i--); continue; }
                if (message.HasK && !KEnabled()) { pending.RemoveAt(i--); continue; }
                if (m.Due > now) continue;
                if (!BudgetOk(now))
                {
                    if (m.Queueable) { m.Due = now.AddSeconds(6); continue; }
                    pending.RemoveAt(i--); continue;
                }
                pending.RemoveAt(i--);
                sendLog.Add(now);
                var r = SendRaw(V3.Utf8(m.Body), m.Target, now < relayBackoff);
                if (r.Code == PinSendOutcome.Kind.Quota)
                    relayBackoff = now.AddSeconds(Math.Max(PinSyncCore.QuotaBackoffSeconds, r.RetryAfterSec));
                else if (r.Code == PinSendOutcome.Kind.Stale)
                    ScheduleDigest(0);   // §18.10: after a stale_epoch + mailbox, one digest (not a resend)
            }
        }

        /// Schedules the next broadcast digest (T1/T2/T3/T4/T5).
        public void ScheduleDigest(double delaySec)
        {
            lock (gate)
            {
                var due = DateTime.UtcNow.AddSeconds(delaySec);
                if (digestDue == DateTime.MinValue || due < digestDue) digestDue = due;
            }
        }

        /// Periodic driver (call ~1 s while paired): delayed index replies,
        /// batch timeouts, debounced local pushes, scheduled digests, T4 resume.
        public void Tick()
        {
            List<PinSyncCore.Group> pushG = null;
            List<PinSyncCore.Item> pushI = null;
            bool wantDigest = false;
            DateTime now = DateTime.UtcNow;
            lock (gate)
            {
                ExpireWants(NowMs());
                PruneRoster();
                // batch timeout: last message > 30 s ago → the batch is finished (§18.8.4);
                // closed batches are dropped after 5 min so the map cannot grow forever
                foreach (var kv in batches.ToList())
                {
                    double age = (now - kv.Value.Last).TotalSeconds;
                    if (!kv.Value.Ended && age > 30) FinishBatchLocked(kv.Key);
                    else if (kv.Value.Ended && age > 300) batches.Remove(kv.Key);
                }
                // local-write debounce: 1 s after the last change, ≤ 5 s after the first
                if (dirtyFirst != DateTime.MinValue &&
                    ((now - dirtyLast).TotalSeconds >= 1 || (now - dirtyFirst).TotalSeconds >= 5))
                {
                    pushG = dirtyG.Select(g => State.FindGroup(g.Id)).Where(g => g != null).ToList(); dirtyG.Clear();
                    pushI = dirtyI.Select(it => State.FindItem(it.Id)).Where(it => it != null).ToList(); dirtyI.Clear();
                    dirtyFirst = dirtyLast = DateTime.MinValue;
                }
                if (digestDue != DateTime.MinValue && digestDue <= now) { digestDue = DateTime.MinValue; wantDigest = true; }
                if (heartbeatDue != DateTime.MinValue && heartbeatDue <= now) { heartbeatDue = DateTime.MinValue; wantDigest = true; }
                if (wantDigest)
                {
                    // T2 re-arms on every digest firing (fired or dropped).
                    heartbeatDue = now.AddMinutes(30).AddSeconds(rng.Next(-300, 300));
                    if (OutboundEnabled() && BudgetOk(now))
                    {
                        string body = PinSyncCore.DigestMessage(State, KEnabled());
                        pending.Add(new OutMsg { Target = "", Body = body, Due = now, Queueable = false, Epoch = CurrentEpoch() });
                    }
                    // over budget: a digest is simply dropped (§18.10)
                }
                if (pushG != null) EnqueueLocalDeltaLocked(pushG, pushI);
                Drain(now);
            }
        }

        /// Periodic T2 heartbeat scheduling — call when the sync link is up;
        /// re-armed automatically after each digest fires (§18.12 T2).
        public void ScheduleHeartbeat()
        {
            lock (gate)
            {
                if (heartbeatDue == DateTime.MinValue)
                    heartbeatDue = DateTime.UtcNow.AddMinutes(30).AddSeconds(rng.Next(-300, 300));
            }
        }

        // ------------------------------------------------------------------ local writes (store → engine)

        public void LoadReplica(PinSyncCore.State state)
        {
            lock (gate)
            {
                State = state.Clone();
                pending.Clear(); dirtyG.Clear(); dirtyI.Clear(); batches.Clear(); quarantined.Clear();
                deferredBatches.Clear(); deletionWindow.Clear(); heldDeletions = 0;
                inflight.Clear(); requested.Clear();
                dirtyFirst = dirtyLast = DateTime.MinValue;
            }
        }

        /// Adopts store edits as §18.3 local writes (rev = LocalRev, by = self)
        /// and buffers them for the debounced push. `storeState` carries live
        /// records + the store's tombstone records (same record shapes).
        /// Engine tombstones never resurrect from a lagging store snapshot.
        public void PullFromStore(PinSyncCore.State storeState)
        {
            long now = NowMs();
            string self = SelfBy();
            lock (gate)
            {
                var changed = new PinSyncCore.State();
                foreach (var g in storeState.G)
                {
                    var rec = State.FindGroup(g.Id);
                    if (g.Del || (rec != null && rec.Del)) continue;
                    if (!g.Valid() || (rec != null && rec.PayloadEquals(g) && rec.By == g.By && rec.Rev == g.Rev)) continue;
                    g.Rev = PinSyncCore.LocalRev(now, Math.Max(State.Fc, rec == null ? 0 : rec.Rev));
                    g.By = self;
                    changed.G.Add(g);
                }
                foreach (var it in storeState.I)
                {
                    var rec = State.FindItem(it.Id);
                    if (it.Del || (rec != null && rec.Del)) continue;
                    if (!it.Valid() || (rec != null && rec.PayloadEquals(it) && rec.By == it.By && rec.Rev == it.Rev)) continue;
                    it.Rev = PinSyncCore.LocalRev(now, Math.Max(it.Secret ? State.Fk : State.Fc, rec == null ? 0 : rec.Rev));
                    it.By = self;
                    changed.I.Add(it);
                }
                // a live engine record missing in the store = locally deleted → tombstone
                var liveIds = new HashSet<string>(storeState.I.Where(i => !i.Del).Select(i => i.Id), StringComparer.Ordinal);
                var liveG = new HashSet<string>(storeState.G.Where(g => !g.Del).Select(g => g.Id), StringComparer.Ordinal);
                foreach (var g in State.G)
                    if (!g.Del && !liveG.Contains(g.Id))
                        changed.G.Add(new PinSyncCore.Group { Id = g.Id, Rev = PinSyncCore.LocalRev(now, g.Rev), By = self, Del = true });
                foreach (var it in State.I)
                    if (!it.Del && !liveIds.Contains(it.Id))
                        changed.I.Add(PinSyncCore.Tombstone(it, PinSyncCore.LocalRev(now, it.Rev), self));
                if (changed.G.Count == 0 && changed.I.Count == 0) return;
                // local writes merge straight in (no gate: the user confirmed locally, §18.9)
                List<PinSyncCore.Drop> drops;
                State = PinSyncCore.Merge(State, changed, now, true, out drops);
                State = PinSyncCore.Normalize(State);
                foreach (var g in changed.G)
                {
                    var current = State.FindGroup(g.Id);
                    if (current == null) continue;
                    dirtyG.RemoveAll(x => x.Id == g.Id); dirtyG.Add(current);
                }
                foreach (var it in changed.I)
                {
                    var current = State.FindItem(it.Id);
                    if (current == null) continue;
                    dirtyI.RemoveAll(x => x.Id == it.Id); dirtyI.Add(current);
                }
                if (dirtyFirst == DateTime.MinValue) dirtyFirst = DateTime.UtcNow;
                dirtyLast = DateTime.UtcNow;
                ApplyStore(State.Clone());
            }
        }

        /// scope-c records broadcast; scope-k records go as a directed delta to
        /// every online peer with peer_k = true (§18.8.4 local push).
        void EnqueueLocalDeltaLocked(List<PinSyncCore.Group> g, List<PinSyncCore.Item> i)
        {
            var cItems = i.Where(x => !x.Secret).ToList();
            var kItems = i.Where(x => x.Secret).ToList();
            if (g.Count > 0 || cItems.Count > 0)
            {
                int over;
                foreach (var body in PinSyncCore.ChunkDelta(g, cItems, null, null, PinSyncCore.MaxMsgBytes, out over, State.Fc))
                    Enqueue("", body, 0, true);
            }
            if (kItems.Count > 0 && KEnabled())
            {
                var online = OnlinePeerIds();
                var targets = online.Where(PeerHasK).ToList();
                foreach (var t in targets)
                {
                    int over;
                    foreach (var body in PinSyncCore.ChunkDelta(null, kItems, null, null, PinSyncCore.MaxMsgBytes, out over, 0, State.Fk))
                        Enqueue(t, body, 0, true);
                }
            }
        }

        // ------------------------------------------------------------------ incoming (§18.8.4)

        /// Routes one decrypted `kind:"pin"` body. sender/instance come from the
        /// outer envelope (already authenticated by §4.6 before this call).
        public void HandleMessage(string senderId, string instanceId, byte[] raw, uint? authenticatedEpoch = null)
        {
            if (RetentionPaused) return;
            var m = PinSyncCore.ParseBody(raw);
            if (m == null) return;
            long now = NowMs();
            DateTime nowD = DateTime.UtcNow;
            lock (gate)
            {
                uint epoch = authenticatedEpoch ?? CurrentEpoch();
                if (epoch != CurrentEpoch() || !IsActivePeer(senderId)) return;
                switch (m.T)
                {
                    case "digest": OnDigestLocked(senderId, m, nowD, epoch); break;
                    case "index": OnIndexLocked(senderId, m, now, nowD, epoch); break;
                    case "delta": OnDeltaLocked(senderId, instanceId, m, now, nowD); break;
                }
            }
        }

        bool PeerHasK(string peer)
        {
            uint epoch;
            return !string.IsNullOrEmpty(peer) && IsActivePeer(peer) && peerK.TryGetValue(peer, out epoch) && epoch == CurrentEpoch();
        }

        public void PruneRoster()
        {
            lock (gate)
            {
                foreach (var peer in peerK.Keys.Where(id => !IsActivePeer(id)).ToList()) peerK.Remove(peer);
            }
        }

        public void PeersDisconnected(IEnumerable<string> peers)
        {
            var disconnected = new HashSet<string>(peers, StringComparer.Ordinal);
            if (disconnected.Count == 0) return;
            lock (gate)
            {
                foreach (var key in inflight.Where(pair => disconnected.Contains(pair.Value.Peer)).Select(pair => pair.Key).ToList())
                    inflight.Remove(key);
            }
        }

        void ExpireWants(long now)
        {
            foreach (var key in inflight.Where(pair => pair.Value.ExpiresAt <= now || !IsActivePeer(pair.Value.Peer))
                .Select(pair => pair.Key).ToList()) inflight.Remove(key);
            foreach (var key in requested.Where(pair => pair.Value.ExpiresAt + WantSuppressionMs <= now || !IsActivePeer(pair.Value.Peer))
                .Select(pair => pair.Key).ToList()) requested.Remove(key);
            foreach (var key in suppressed.Where(pair => pair.Value <= now).Select(pair => pair.Key).ToList())
                suppressed.Remove(key);
        }

        bool TrackWant(string peer, string type, string[] tuple, long rev, long now)
        {
            string key = type + "|" + tuple[0];
            if (suppressed.ContainsKey(peer + "|" + key + "|" + tuple[4])) return false;
            WantRequest current;
            if (inflight.TryGetValue(key, out current) &&
                (current.Peer != peer || (current.Rev == rev && current.By == tuple[2] && current.Hash == tuple[4]))) return false;
            var request = new WantRequest { Peer = peer, Rev = rev, By = tuple[2], Hash = tuple[4], ExpiresAt = now + WantInflightMs };
            inflight[key] = request;
            requested[peer + "|" + key] = request;
            return true;
        }

        void RecordArrived(string peer, string type, string id, string hash, long now)
        {
            string key = type + "|" + id;
            inflight.Remove(key);
            string requestKey = peer + "|" + key;
            WantRequest request;
            if (!requested.TryGetValue(requestKey, out request)) return;
            if (request.Hash != hash)
                suppressed[requestKey + "|" + request.Hash] = now + WantSuppressionMs;
            requested.Remove(requestKey);
        }

        void OnDigestLocked(string sender, PinSyncCore.Msg m, DateTime nowD, uint epoch)
        {
            if (m.HasK) peerK[sender] = epoch;
            else peerK.Remove(sender);
            int n; string h;
            if (!OutboundEnabled()) return;
            bool kBoth = m.HasK && KEnabled();
            foreach (var scope in kBoth ? new[] { "c", "k" } : new[] { "c" })
            {
                PinSyncCore.Digest(State, scope, out n, out h);
                string peerH = scope == "c" ? m.Hc : m.Hk;
                int peerN = scope == "c" ? m.Nc : m.Nk;
                if (n == peerN && h == peerH) continue;
                string key = sender + "|" + scope;
                DateTime last;
                if (indexAnswered.TryGetValue(key, out last) && (nowD - last).TotalSeconds < 30) continue;
                indexAnswered[key] = nowD;
                Enqueue(sender, PinSyncCore.IndexMessage(State, scope), 0.5 + rng.NextDouble() * 2.5, false);
            }
        }

        void OnIndexLocked(string sender, PinSyncCore.Msg m, long nowMs, DateTime nowD, uint epoch)
        {
            ExpireWants(nowMs);
            string scope = m.Scope;
            if (scope == PinSyncCore.ScopeSecret)
            {
                if (!KEnabled()) return;                       // §18.8.4: k index while k off → drop
                peerK[sender] = epoch;
            }
            if (!OutboundEnabled()) return;
            var idx = new Dictionary<string, string[]>(StringComparer.Ordinal);
            foreach (var t in m.IndexG) idx["g\t" + t[0]] = t;
            foreach (var t in m.IndexI) idx["i\t" + t[0]] = t;
            var pushG = new List<PinSyncCore.Group>();
            var pushI = new List<PinSyncCore.Item>();
            var wantG = new List<string>();
            var wantI = new List<string>();
            long localFloor = scope == "k" ? State.Fk : State.Fc;
            long peerFloor = PinSyncCore.ValidFloor(m.Floor, nowMs) ? m.Floor : 0;
            // push: our scope-s records missing from the index or strictly newer
            if (scope == PinSyncCore.ScopeCommon)
                foreach (var g in State.G)
                {
                    string[] e;
                    if (g.Rev > peerFloor && (!idx.TryGetValue("g\t" + g.Id, out e) ||
                        PinSyncCore.Newer(g.Rev, g.By, PinSyncCore.ContentHash(g), long.Parse(e[1], CultureInfo.InvariantCulture), e[2], e[4])))
                        pushG.Add(g);
                }
            bool wantSecret = scope == PinSyncCore.ScopeSecret;
            foreach (var it in State.I)
            {
                if (it.Secret != wantSecret) continue;
                string[] e;
                if (it.Rev > peerFloor && (!idx.TryGetValue("i\t" + it.Id, out e) ||
                    PinSyncCore.Newer(it.Rev, it.By, PinSyncCore.ContentHash(it), long.Parse(e[1], CultureInfo.InvariantCulture), e[2], e[4])))
                    pushI.Add(it);
            }
            // want: index ids we lack or where the index is strictly newer —
            // minus future-clock entries and quarantined same-version tombs.
            var qua = new HashSet<string>(quarantined.Select(q => q.Id + "\t" + q.Rev), StringComparer.Ordinal);
            foreach (var t in m.IndexG)
            {
                long rev = long.Parse(t[1], CultureInfo.InvariantCulture);
                if (rev <= localFloor || rev > nowMs + PinSyncCore.FutureSkewMs) continue;
                var g = State.FindGroup(t[0]);
                if ((g == null || PinSyncCore.Newer(rev, t[2], t[4], g.Rev, g.By, PinSyncCore.ContentHash(g))) &&
                    TrackWant(sender, "g", t, rev, nowMs)) wantG.Add(t[0]);
            }
            foreach (var t in m.IndexI)
            {
                long rev = long.Parse(t[1], CultureInfo.InvariantCulture);
                if (rev <= localFloor || rev > nowMs + PinSyncCore.FutureSkewMs) continue;
                if (qua.Contains(t[0] + "\t" + rev)) continue;
                var it = State.FindItem(t[0]);
                if ((it == null || PinSyncCore.Newer(rev, t[2], t[4], it.Rev, it.By, PinSyncCore.ContentHash(it))) &&
                    TrackWant(sender, "i", t, rev, nowMs)) wantI.Add(t[0]);
            }
            long sendFloor = localFloor > peerFloor ? localFloor : 0;
            if (peerFloor > localFloor)
                Enqueue(sender, PinSyncCore.IndexMessage(State, scope), 0, false);
            if (pushG.Count == 0 && pushI.Count == 0 && wantG.Count == 0 && wantI.Count == 0 && sendFloor == 0) return;
            int over;
            foreach (var body in PinSyncCore.ChunkDelta(pushG, pushI, wantG, wantI, PinSyncCore.MaxMsgBytes, out over,
                wantSecret ? 0 : sendFloor, wantSecret ? sendFloor : 0))
                Enqueue(sender, body, 0, true);
        }

        void OnDeltaLocked(string sender, string instanceId, PinSyncCore.Msg m, long nowMs, DateTime nowD)
        {
            ExpireWants(nowMs);
            foreach (var g in m.G) RecordArrived(sender, "g", g.Id, g.Valid() ? PinSyncCore.ContentHash(g) : null, nowMs);
            foreach (var it in m.I) RecordArrived(sender, "i", it.Id, it.Valid() ? PinSyncCore.ContentHash(it) : null, nowMs);
            string key = sender + "|" + instanceId;
            BatchBuf b;
            if (!batches.TryGetValue(key, out b) || b.Ended) { b = new BatchBuf(); batches[key] = b; }
            if (b.G.Count == 0 && b.I.Count == 0) { b.WantG.AddRange(m.WantG); b.WantI.AddRange(m.WantI); }
            b.G.AddRange(m.G); b.I.AddRange(m.I); b.Last = nowD;
            if (PinSyncCore.ValidFloor(m.Fc, nowMs)) b.Fc = Math.Max(b.Fc, m.Fc);
            if (PinSyncCore.ValidFloor(m.Fk, nowMs)) b.Fk = Math.Max(b.Fk, m.Fk);
            if (!m.More || ++b.Count >= PinSyncCore.MaxBatchMessages) FinishBatchLocked(key);
            if (!OutboundEnabled()) return;
            // want reply: the records we hold (secret only when peer_k[sender]);
            // the answering delta's own want MUST be empty (§18.8.4).
            bool peerHasK = PeerHasK(sender);
            var rg = new List<PinSyncCore.Group>();
            var ri = new List<PinSyncCore.Item>();
            foreach (var id in m.WantG) { var g = State.FindGroup(id); if (g != null) rg.Add(g); }
            foreach (var id in m.WantI) { var it = State.FindItem(id); if (it != null && (!it.Secret || (KEnabled() && peerHasK))) ri.Add(it); }
            if (rg.Count > 0 || ri.Count > 0)
            {
                int over;
                foreach (var body in PinSyncCore.ChunkDelta(rg, ri, null, null, PinSyncCore.MaxMsgBytes, out over))
                    Enqueue(sender, body, 0, true);
            }
        }

        void FinishBatchLocked(string key)
        {
            BatchBuf b;
            if (!batches.TryGetValue(key, out b) || b.Ended) return;
            b.Ended = true;
            // strip tombstones already quarantined at the same version — a
            // re-delivered held tombstone never re-counts toward the gate (§18.9)
            var qua = new HashSet<string>(quarantined.Select(q => q.Id + "\t" + q.Rev), StringComparer.Ordinal);
            var inp = new PinSyncCore.State { Fc = b.Fc, Fk = b.Fk };
            inp.G.AddRange(b.G);
            foreach (var it in b.I) if (!(it.Del && qua.Contains(it.Id + "\t" + it.Rev))) inp.I.Add(it);
            var res = PinSyncCore.ApplyBatchWindowed(State, inp, NowMs(), KEnabled(), deletionWindow);
            bool changed = PinSyncCore.StateFingerprint(res.State) != PinSyncCore.StateFingerprint(State);
            State = res.State;
            if (res.Triggered)
            {
                quarantined.AddRange(res.Quarantined);
                deferredBatches.Add(res.Deferred);
                heldDeletions += res.Deletions;
                string peer = key.Split('|')[0];
                var ask = BulkGateAsk;
                var name = PeerName(peer);
                int d = res.Deletions;
                System.Threading.ThreadPool.QueueUserWorkItem(_ => ask(name, d));
            }
            if (changed)
            {
                var apply = ApplyStore; var st = State.Clone();
                var done = RemoteApplied;
                apply(st);
                done();                                     // T5: debounced digest after a directed batch
                ScheduleDigest(5);
            }
        }

        // ------------------------------------------------------------------ §18.9 resolution

        public bool BulkGatePending { get { lock (gate) return deferredBatches.Count > 0; } }
        public int BulkGateCount { get { lock (gate) return heldDeletions; } }

        /// ［应用］merge the held tombstones; ［忽略并恢复］re-write each still-
        /// winning tombstone's item at rev = max(now, T.rev+1), by = self
        /// (pushed as a normal local edit — the deletion is undone group-wide).
        public void ResolveBulkGate(bool apply)
        {
            long now = NowMs();
            string self = SelfBy();
            lock (gate)
            {
                if (deferredBatches.Count == 0) return;
                if (apply)
                {
                    foreach (var batch in deferredBatches)
                    {
                        List<PinSyncCore.Drop> drops;
                        State = PinSyncCore.Merge(State, batch, now, KEnabled(), out drops);
                    }
                }
                else
                {
                    var inp = new PinSyncCore.State();
                    foreach (var t in quarantined)
                    {
                        var cur = State.FindItem(t.Id);
                        if (cur == null || cur.Del) continue;
                        if (!PinSyncCore.Newer(t.Rev, t.By, cur.Rev, cur.By)) continue;
                        var revive = cur.Clone();
                        revive.Rev = Math.Max(now, t.Rev + 1);
                        revive.By = self;
                        inp.I.Add(revive);
                        dirtyI.RemoveAll(x => x.Id == revive.Id); dirtyI.Add(revive);
                        if (dirtyFirst == DateTime.MinValue) dirtyFirst = DateTime.UtcNow;
                        dirtyLast = DateTime.UtcNow;
                    }
                    if (inp.I.Count > 0)
                    {
                        List<PinSyncCore.Drop> drops;
                        State = PinSyncCore.Merge(State, inp, now, KEnabled(), out drops);
                    }
                }
                quarantined.Clear();
                deferredBatches.Clear();
                heldDeletions = 0;
                State = PinSyncCore.Normalize(State);
                ApplyStore(State.Clone());
                ScheduleDigest(0);
            }
        }

        // ------------------------------------------------------------------ §18.12 state wipes

        /// Kicked (§18.12): with k enabled, delete every secret:true record
        /// (live + tombstones) locally — no tombstones are written, nothing is
        /// pushed. Scope-c records keep rev/by for a later re-pair merge.
        public void OnKicked()
        {
            bool wiped = false;
            lock (gate)
            {
                if (!KEnabled()) return;
                var kept = State.I.Where(i => !i.Secret).ToList();
                if (kept.Count != State.I.Count || State.Fk != 0) { State.I = kept; State.Fk = 0; wiped = true; }
                quarantined.Clear(); deferredBatches.Clear(); heldDeletions = 0;
                peerK.Clear(); pending.Clear(); batches.Clear();
                dirtyI.RemoveAll(x => x.Secret); if (dirtyI.Count == 0 && dirtyG.Count == 0) dirtyFirst = dirtyLast = DateTime.MinValue;
            }
            if (wiped) ApplyStore(State.Clone());
        }

        /// Epoch change / restart: peer_k and the delta queue are reset (§18.12).
        public void OnEpochChange()
        {
            lock (gate)
            {
                peerK.Clear(); pending.Clear(); batches.Clear();
                indexAnswered.Clear(); inflight.Clear(); requested.Clear(); suppressed.Clear();
                dirtyG.Clear(); dirtyI.Clear(); dirtyFirst = dirtyLast = DateTime.MinValue;
            }
        }
    }
}
