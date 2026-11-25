using System;
using System.Collections.Generic;
using System.Text;
using PolaClip;

/// Protocol v2.1 logic tests: SSE `revoked` handling, kick / leave state transitions, health feature probe and
/// pairing-code parsing (polaclip:// , clipsync:// , /#pair=... , JSON). Run from ZipperTest.Main (tools/run-tests.sh).
static class SyncProtocolTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    sealed class FakeStore : ISyncGroupStore
    {
        public bool Enabled { get; set; }
        public string HubURL { get; set; }
        public string Token { get; set; }
        public string LastWorkingHub { get; set; }
        public string StickyTargetId { get; set; }
        public string StickyTargetName { get; set; }
        public string Notice { get; set; }
        public List<RemoteDevice> Devices = new List<RemoteDevice>();
        public void ClearOnlineDevices() { Devices = new List<RemoteDevice>(); }

        public static FakeStore Paired()
        {
            var s = new FakeStore { Enabled = true, HubURL = "http://100.64.0.2:8765", Token = "tok123", LastWorkingHub = "http://100.64.0.2:8765", StickyTargetId = "dev-b", StickyTargetName = "Pixel", Notice = "" };
            s.Devices.Add(new RemoteDevice { Id = "self", Name = "win", Platform = "windows" });
            s.Devices.Add(new RemoteDevice { Id = "dev-b", Name = "Pixel", Platform = "android" });
            return s;
        }
    }

    public static int Run()
    {
        failures = 0;
        Revoked();
        KickAndLeave();
        Health();
        Pairing();
        return failures;
    }

    static void Revoked()
    {
        // The engine feeds every line of the SSE stream to this parser and stops on a "revoked" frame.
        var p = new SyncProtocol.SseLineParser();
        Check(p.Feed("event: revoked") == null, "SSE: event line yields no frame yet");
        var f = p.Feed("data: {\"reason\":\"kicked_by_host\",\"device_id\":\"self\"}");
        Check(f != null && f.Type == "revoked", "SSE: 'event: revoked' + data line -> revoked frame");
        Check(SyncProtocol.ParseRevokedReason(f.Data) == "kicked_by_host", "SSE: revoked reason parsed");
        p.Feed("");
        var g = p.Feed("data: {\"id\":1}");
        Check(g != null && g.Type == "", "SSE: blank line resets the event type");
        var r = new SyncProtocol.SseLineParser();
        r.Feed("event:clip");
        Check(r.Feed("data:{}").Type == "clip", "SSE: no space after colon is accepted");
        Check(SyncProtocol.ParseRevokedReason("not json") == "kicked_by_host" && SyncProtocol.ParseRevokedReason("") == "kicked_by_host", "revoked: unreadable payload defaults to kicked_by_host");
        Check(SyncProtocol.ParseRevokedReason("{\"reason\":\"token_reset\"}") == "token_reset", "revoked: token_reset parsed");

        var store = FakeStore.Paired();
        string status = SyncProtocol.ApplyRevoked(store, "kicked_by_host");
        Check(status == "已被主机断开连接" && store.Notice == "已被主机断开连接", "revoked: status text is 已被主机断开连接");
        Check(!store.Enabled, "revoked: sync is switched off (no auto-reconnect)");
        Check(store.Devices.Count == 0, "revoked: online device list cleared");
        Check(store.HubURL == "http://100.64.0.2:8765" && store.Token == "tok123", "revoked: hub + token kept so the user can re-pair deliberately");

        var reset = FakeStore.Paired();
        string s2 = SyncProtocol.ApplyRevoked(reset, "token_reset");
        Check(s2.StartsWith("已被主机断开连接") && s2.Contains("重新配对"), "revoked: token_reset asks to re-pair");
    }

    static void KickAndLeave()
    {
        Check(SyncProtocol.KickBody("dev-b") == "{\"device_id\":\"dev-b\"}", "kick: request body is {\"device_id\":...}");
        Check(SyncProtocol.KickBody("a\"b\\c") == "{\"device_id\":\"a\\\"b\\\\c\"}", "kick: body escapes quotes/backslashes");
        var body = SyncProtocol.ParseFlatJson(SyncProtocol.KickBody("a\"b\\c"));
        Check(body != null && body["device_id"] == "a\"b\\c", "kick: body round-trips through the JSON reader");
        Check(SyncProtocol.ParseKicked("{\"kicked\":1}") == 1 && SyncProtocol.ParseKicked("{\"kicked\":0}") == 0 && SyncProtocol.ParseKicked("oops") == 0, "kick: {\"kicked\":N} parsed, garbage = 0");

        var self = new RemoteDevice { Id = "self", Name = "win" };
        var other = new RemoteDevice { Id = "dev-b", Name = "Pixel" };
        var legacy = new RemoteDevice { Id = "", Name = "OldPhone" };
        Check(!SyncProtocol.CanKick(self, "self", "win"), "kick: this device cannot be kicked (by id)");
        Check(!SyncProtocol.CanKick(new RemoteDevice { Id = "", Name = "WIN" }, "self", "win"), "kick: this device cannot be kicked (by name, case-insensitive)");
        Check(SyncProtocol.CanKick(other, "self", "win") && SyncProtocol.CanKick(legacy, "self", "win"), "kick: remote devices can be kicked");
        Check(!SyncProtocol.CanKick(null, "self", "win"), "kick: null device refused");

        var list = new List<RemoteDevice> { self, other, legacy };
        var after = SyncProtocol.WithoutDevice(list, "dev-b");
        Check(after.Count == 2 && after.TrueForAll(d => d.Key != "dev-b"), "kick: device removed from the online list after success");
        Check(SyncProtocol.WithoutDevice(list, "OldPhone").Count == 2, "kick: id-less device is removed by name");
        Check(list.Count == 3, "kick: original list untouched");

        var store = FakeStore.Paired();
        SyncProtocol.ApplyLeave(store);
        Check(!store.Enabled, "leave: sync stopped");
        Check(store.HubURL == "", "leave: Hub URL cleared");
        Check(store.Token == "" && store.LastWorkingHub == "", "leave: token (DPAPI setting) and last-working hub cleared");
        Check(store.StickyTargetId == "" && store.StickyTargetName == "", "leave: sticky send target cleared");
        Check(store.Devices.Count == 0, "leave: online device list cleared");
        Check(store.Notice == "已退出同步并清除配对", "leave: status text");
    }

    static void Health()
    {
        Check(SyncProtocol.HealthSupportsTargets("{\"ok\":true,\"app\":\"PolaClip\",\"protocol\":3,\"features\":[\"target_device\",\"otp\",\"meta\",\"ephemeral\",\"kick\",\"pair_pin\"]}"), "health: macOS hub features include target_device");
        Check(SyncProtocol.HealthSupportsTargets("{\"ok\":true,\"service\":\"polaclip-relay\",\"features\":[ \"rooms\", \"target_device\" ]}"), "health: spacing tolerated");
        Check(!SyncProtocol.HealthSupportsTargets("{\"ok\":true}"), "health: v1 hub without features -> no targeted send");
        Check(!SyncProtocol.HealthSupportsTargets("{\"features\":[\"target_device_id\"]}"), "health: only the exact feature name matches");
        Check(!SyncProtocol.HealthSupportsTargets(null) && !SyncProtocol.HealthSupportsTargets("<html>"), "health: garbage never throws");
        Check(SyncProtocol.HealthHasFeature(LocalHubHealth(), "kick"), "health: Windows host advertises kick");
    }

    static string LocalHubHealth()
    {
        return "{\"ok\":true,\"app\":\"PolaClip\",\"protocol\":3,\"features\":[\"target_device\",\"otp\",\"meta\",\"ephemeral\",\"kick\"]}";
    }

    static string B64(string json) { return Convert.ToBase64String(Encoding.UTF8.GetBytes(json)); }

    static void Pairing()
    {
        string json = "{\"hub\":\"http://100.64.0.2:8765\",\"token\":\"abc123\"}";

        var a = SyncProtocol.ParsePairing("polaclip://" + B64(json));
        Check(a != null && a.Hub == "http://100.64.0.2:8765" && a.Token == "abc123", "pair: polaclip://<base64>");
        var b = SyncProtocol.ParsePairing("clipsync://" + B64(json));
        Check(b != null && b.Hub == "http://100.64.0.2:8765" && b.Token == "abc123", "pair: clipsync://<base64>");
        var c = SyncProtocol.ParsePairing("polaclip://pair?hub=http%3A%2F%2F192.168.1.5%3A8765&token=t0k%2Fen");
        Check(c != null && c.Hub == "http://192.168.1.5:8765" && c.Token == "t0k/en", "pair: polaclip://pair?hub=..&token=.. (macOS 2.1 format)");
        var d = SyncProtocol.ParsePairing("https://hub.example.com/#pair=secretTok");
        Check(d != null && d.Hub == "https://hub.example.com" && d.Token == "secretTok", "pair: /#pair=<token> web link");
        var d2 = SyncProtocol.ParsePairing("http://192.168.1.5:8765/sub/#pair=a%2Bb&x=1");
        Check(d2 != null && d2.Hub == "http://192.168.1.5:8765/sub" && d2.Token == "a+b", "pair: /#pair= with port, path and escapes");
        var d3 = SyncProtocol.ParsePairing("http://h.example:8765/?pair=qTok");
        Check(d3 != null && d3.Token == "qTok" && d3.Hub == "http://h.example:8765", "pair: ?pair=<token> query");
        var e = SyncProtocol.ParsePairing(json);
        Check(e != null && e.Hub == "http://100.64.0.2:8765" && e.Token == "abc123", "pair: bare JSON");

        // hardening: whitespace, quotes, URL-safe base64, missing padding, trailing slash
        var f = SyncProtocol.ParsePairing("  \r\n\"polaclip://" + B64(json) + "\"  \n");
        Check(f != null && f.Token == "abc123", "pair: surrounding whitespace / quotes ignored");
        string raw = B64("{\"hub\":\"http://x.example/\",\"token\":\"??>>~~\"}");
        string urlSafe = raw.TrimEnd('=').Replace('+', '-').Replace('/', '_');
        var g = SyncProtocol.ParsePairing("clipsync://" + urlSafe);
        Check(g != null && g.Hub == "http://x.example" && g.Token == "??>>~~", "pair: URL-safe base64 without padding, trailing slash trimmed");
        var h = SyncProtocol.ParsePairing("POLACLIP://" + B64(json));
        Check(h != null, "pair: scheme is case-insensitive");

        Check(SyncProtocol.ParsePairing(null) == null && SyncProtocol.ParsePairing("   ") == null, "pair: empty -> null");
        Check(SyncProtocol.ParsePairing("hello world") == null, "pair: plain text -> null");
        Check(SyncProtocol.ParsePairing("polaclip://!!!notbase64!!!") == null, "pair: bad base64 -> null");
        Check(SyncProtocol.ParsePairing("polaclip://" + B64("{\"hub\":\"http://x\"}")) == null, "pair: missing token -> null");
        Check(SyncProtocol.ParsePairing("polaclip://" + B64("{\"token\":\"t\"}")) == null, "pair: missing hub -> null");
        Check(SyncProtocol.ParsePairing("https://hub.example.com/") == null, "pair: hub link without pair token -> null");
        Check(SyncProtocol.ParsePairing("polaclip://pair?hub=http%3A%2F%2Fx") == null, "pair: query form missing token -> null");
        Check(SyncProtocol.ParsePairing("{\"hub\":") == null, "pair: truncated JSON -> null");
    }
}
