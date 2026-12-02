using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading;

namespace PolaClip
{
    enum SyncState
    {
        Disabled,
        Connecting,
        Connected,
        Error
    }

    sealed class RemoteClip
    {
        public string Kind;       // "text" | "image" | "otp"
        public string Text;
        public byte[] Png;
        public string Device = "";
        public string DeviceId = "";
        public string Platform = "";
        public int TtlSeconds;
        public bool Ephemeral;
    }

    /// Cached GET /api/health profile + limits of the group's relay (§4.7, §10.5).
    sealed class RelayLimits
    {
        public string Profile = "private";
        public int MaxText = V3.MaxRawBytes;
        public int MaxImage = V3.MaxRawBytes;
        public int MaxDevices;
        public DateTime FetchedAt = DateTime.MinValue;
    }

    /// Pairing window UI state (§7.1, owner or enrolled member via relay).
    sealed class PairingWindowUI
    {
        public bool Open;
        public DateTime ExpiresAt;
        public string InviteUri = "";
        public string ShortCode = "";
        public string ShareCodeDisplay = "";
        public List<string> Pending = new List<string>();
        public int RemainingAttempts = V3.SasAttempts;
        public string Message;
        public int SecondsLeft { get { return Open ? Math.Max(0, (int)Math.Ceiling((ExpiresAt - DateTime.UtcNow).TotalSeconds)) : 0; } }
    }

    enum SmartJoinKind { V3Uri, ShortCode, LanHost, Legacy, Invalid }

    sealed class SmartJoinTarget
    {
        public SmartJoinKind Kind;
        public string Uri = "";
        public string RelayBase = "";
        public string Code = "";
        public string LanBase = "";
        public string DisplayName = "";
    }

    enum SendResult { Sent, Staged, Quota, TooLarge, Stale, Failed, Skipped }

    enum CreateResult { Ok, NeedsRelay, AdminRequired, Quota, ProtocolMismatch, Unreachable, Failed }

    /// Cross-device clipboard sync, PolaClip Sync Protocol v3 (PROTOCOL_V3.md
    /// v3.0-rc3). Single-owner E2EE groups: every clip is an AES-256-GCM
    /// envelope (CNG), every request is HMAC-signed, the relay (optional) is
    /// blind, the owner PC runs the LAN hub, members run a direct LAN inbox
    /// (CrossDesk-style LAN fast path), and pairing is a 120 s window confirmed
    /// by the 6-digit SAS typed on the owner. UI-free: the app wires callbacks.
    /// No v1/v2 path exists: no ?token=, X-Token, Bearer, plaintext clip,
    /// kick-by-name, PIN, embedded web page, clipsync://, and no relay domain outside RelayConfig.DefaultRelayUrl.
    sealed partial class CrossSync
    {
        const int LanProbeTimeoutMs = 250;
        public const int DefaultHostPort = 8766;
        const string RevokedMessage = "已被移出该组，需要重新配对";

        readonly IKeyValueStore kv;
        readonly string secretDir;
        readonly int preferredPort;
        readonly object gate = new object();
        readonly V3Clock clock = new V3Clock();
        V3ReplayGuard replay = new V3ReplayGuard();
        readonly V3ContentDedup dedup = new V3ContentDedup();
        readonly SyncDedup echo = new SyncDedup();
        readonly V3PairBox pairBox = new V3PairBox();
        readonly string instanceId = V3.B64u(V3.Random(8));
        readonly string localId;
        readonly Random rng = new Random();
        readonly List<string> diagLogs = new List<string>();

        V3GroupState group;
        int runGeneration;
        ulong seq;
        LocalWindowsHub hub;
        HttpWebRequest streamReq;
        string lastStreamId;
        string catchUpBoot;
        long catchUpSeq = -1;
        bool reconnectImmediately;
        int authFailures;
        List<LocalWindowsHub.DeviceView> relayDevices = new List<LocalWindowsHub.DeviceView>();
        List<LocalWindowsHub.DeviceView> hubDevices = new List<LocalWindowsHub.DeviceView>();
        readonly Dictionary<string, ProbeEntry> probeCache = new Dictionary<string, ProbeEntry>();
        readonly Dictionary<string, List<DateTime>> freshnessFailures = new Dictionary<string, List<DateTime>>();
        string clockSkewSenderId;
        readonly Dictionary<string, DateTime> lastQuotaNotice = new Dictionary<string, DateTime>();
        /// Relay pair requests parked until the owner's SAS decision: session → req_id.
        readonly Dictionary<string, string> relayWaits = new Dictionary<string, string>();
        readonly HashSet<string> deliveredGrantSessions = new HashSet<string>();
        readonly HashSet<string> relayReportedLeft = new HashSet<string>(StringComparer.Ordinal);
        readonly HashSet<string> incompatiblePinSyncPeers = new HashSet<string>(StringComparer.Ordinal);
        readonly List<PendingClip> staged = new List<PendingClip>();
        Timer pairTimer, netDebounce;
        Thread joinThread;
        volatile bool joinCancelled;
        bool protocolMismatch;

        sealed class ProbeEntry { public string Url; public bool Ok; public DateTime Until; }

        sealed class PendingClip
        {
            public string Kind, Mime, TargetId, TargetName;
            public byte[] Raw;
            public DateTime At;
        }

        // —— observable state ——
        public SyncState State { get; private set; }
        public string ErrorText { get; private set; }
        public List<RemoteDevice> OnlineDevices { get; private set; }
        public SyncTransportMode LastTransport { get; private set; }
        public bool CrossNetworkUnavailable { get; private set; }
        public RelayLimits Limits { get; private set; }
        public PairingWindowUI PairingWindow { get; private set; }
        public string JoinerSas { get; private set; }
        public string JoinStatus { get; private set; }
        public string LastActionMessage { get; private set; }
        public string UpgradeNotice { get; set; }
        public string ClockSkewNotice { get; private set; }
        public string LanListenUrl { get; private set; }
        /// LAN fast path switch (tests turn it off to isolate the relay path).
        public bool LanDirectEnabled = true;

        public Action<string> OnRevoked = delegate { };
        /// User-visible, non-blocking notices (quota, staged sticky target, …). Never contains clip content.
        public Action<string> OnNotice;
        public event Action Changed;
        public Action<RemoteClip> OnRemote;
        public Func<HashSet<string>> BlockedDeviceIds = () => new HashSet<string>();

        public CrossSync(IKeyValueStore store, string secretDirectory, int hostPort, bool observeSystem)
        {
            kv = store;
            secretDir = secretDirectory;
            preferredPort = hostPort;
            OnlineDevices = new List<RemoteDevice>();
            PairingWindow = new PairingWindowUI();
            State = SyncState.Disabled;
            LastTransport = SyncTransportMode.None;
            ErrorText = "";
            LanListenUrl = "";
            string saved = kv.GetString("sync.deviceId") ?? "";
            if (V3.IsHex32(saved)) localId = saved;
            else { localId = V3.RandomHex32(); kv.SetString("sync.deviceId", localId); }
            if (string.IsNullOrEmpty(kv.GetString("sync.deviceName"))) kv.SetString("sync.deviceName", Environment.MachineName);
            // §15.3 clean upgrade: any v2 token / pairing → wipe + notice; never reuse it.
            if (V3Migration.WipeLegacy(kv))
            {
                UpgradeNotice = V3Migration.Notice;
                kv.SetString("sync.enabled", "0");
            }
            group = V3SecureStore.Load(secretDir);
            pairBox.OnChange = RefreshPairingUI;
            InitPinSync();
            if (!observeSystem) return;
            try
            {
                NetworkChange.NetworkAddressChanged += delegate { ScheduleNetworkReconnect("network changed"); };
#if !NET8_0_OR_GREATER
                Microsoft.Win32.SystemEvents.PowerModeChanged += (s, e) =>
                {
                    if (e.Mode == Microsoft.Win32.PowerModes.Resume) ScheduleNetworkReconnect("system resume");
                };
#endif
            }
            catch (Exception) { }
        }

        // ------------------------------------------------------------------ settings

        public bool OutboundSyncEnabled
        {
            get { return kv.GetString("sync.outboundEnabled") != "0"; }
            set
            {
                bool resumed = value && !OutboundSyncEnabled;
                kv.SetString("sync.outboundEnabled", value ? "1" : "0");
                if (resumed) pinSync.ScheduleDigest(0);
                Notify();
            }
        }

        public bool Enabled
        {
            get { return kv.GetString("sync.enabled") == "1"; }
            set
            {
                kv.SetString("sync.enabled", value ? "1" : "0");
                if (value) Restart(); else Stop();
            }
        }

        public string DeviceName
        {
            get
            {
                string d = kv.GetString("sync.deviceName");
                return string.IsNullOrWhiteSpace(d) ? Environment.MachineName : d;
            }
            set { kv.SetString("sync.deviceName", (value ?? "").Trim()); }
        }

        public bool SyncImages
        {
            get { return kv.GetString("sync.syncImages") != "0"; }
            set { kv.SetString("sync.syncImages", value ? "1" : "0"); }
        }

        /// The user's relay base (Settings). Empty by default (§16.1).
        public string RelayUrl
        {
            get { return kv.GetString("sync.v3.relayURL") ?? ""; }
            set { kv.SetString("sync.v3.relayURL", (value ?? "").Trim()); Notify(); }
        }

        public V3GroupState Group { get { lock (gate) return group == null ? null : group.Clone(); } }
        public bool IsPaired { get { lock (gate) return group != null; } }
        public bool IsOwner { get { lock (gate) return group != null && group.IsOwner; } }
        /// This device's group id when paired, else a stable local id.
        public string DeviceId { get { lock (gate) return group != null ? group.DeviceId : localId; } }

        /// The relay this group uses (grant / room), else the user's / default (§11.1).
        public string EffectiveRelay
        {
            get
            {
                lock (gate) if (group != null) return group.Relay;
                return RelayConfig.EffectiveRelay(null, RelayUrl);
            }
        }

        public string RelayStatusLine
        {
            get
            {
                var g = Group;
                if (EffectiveRelay.Length == 0) return RelayConfig.MissingRelayNotice;
                if (g != null && g.RelayClosed) return "中继已关闭此组，跨网络同步不可用";
                return CrossNetworkUnavailable ? "跨网络暂不可用" : "☁️ E2EE 加密中继";
            }
        }

        /// §4.7/§10.5 live relay info for the Sync tab badge, e.g.
        /// "polaclip.evilsngx.ccwu.cc · public · 文本 ≤ 256 KB · 图片 ≤ 5.0 MB".
        /// Equal to RelayStatusLine whenever no finer-grained info exists.
        public string RelayInfoLine
        {
            get
            {
                string rel = EffectiveRelay;
                if (rel.Length == 0) return RelayConfig.MissingRelayNotice;
                var g = Group;
                if (g != null && g.RelayClosed) return "中继已关闭此组，跨网络同步不可用";
                string host = rel;
                try
                {
                    var u = new Uri(rel);
                    if (!string.IsNullOrEmpty(u.Host)) host = u.Host;
                }
                catch (Exception) { }
                var l = Limits;
                if (l == null) return host + (CrossNetworkUnavailable ? " · 暂不可用" : " · 探测中…");
                return host + " · " + l.Profile + " · 文本 ≤ " + FormatSize(l.MaxText) + " · 图片 ≤ " + FormatSize(l.MaxImage);
            }
        }

        public string TransportLabel
        {
            get
            {
                if (!Enabled || !IsPaired) return "";
                switch (LastTransport)
                {
                    case SyncTransportMode.LanDirect: return "⚡ 局域网直连";
                    case SyncTransportMode.LocalHost: return "⚡ 局域网主机";
                    case SyncTransportMode.CloudRelay: return "☁️ E2EE 加密中继";
                    default:
                        var g = Group;
                        if (g != null && g.Relay.Length > 0) return CrossNetworkUnavailable ? "⚡ 局域网 · 跨网络暂不可用" : "⚡ 局域网优先 · ☁️ 中继兜底";
                        return "⚡ 局域网同步组";
                }
            }
        }

        public string StatusSummary
        {
            get
            {
                if (!Enabled) return "未开启";
                if (!IsPaired) return "尚未加入同步组";
                switch (State)
                {
                    case SyncState.Connected:
                        int n = OnlineDevices.Count(d => d.Id != DeviceId);
                        string s = n > 0 ? "已连接 · " + n + " 台设备在线" : "已连接";
                        if (CrossNetworkUnavailable && EffectiveRelay.Length > 0) s += " · 跨网络暂不可用";
                        return s;
                    case SyncState.Connecting: return "连接中…";
                    case SyncState.Error: return string.IsNullOrEmpty(ErrorText) ? "连接失败" : ErrorText;
                    default: return "未开启";
                }
            }
        }

        // ------------------------------------------------------------------ sticky target (never silently broadcast, Falbe #4)

        public string StickyTargetId { get { return kv.GetString("sync.targetId") ?? ""; } set { kv.SetString("sync.targetId", value ?? ""); } }
        public string StickyTargetName { get { return kv.GetString("sync.targetName") ?? ""; } set { kv.SetString("sync.targetName", value ?? ""); } }
        public bool HasStickyTarget { get { return StickyTargetId.Length > 0; } }

        public void SetStickyTarget(RemoteDevice d)
        {
            StickyTargetId = d == null ? "" : d.Id;
            StickyTargetName = d == null ? "" : d.Name;
            Notify();
        }

        public void ClearStickyTarget() { SetStickyTarget(null); }

        // ------------------------------------------------------------------ diagnostics

        void LogDiag(string m)
        {
            lock (diagLogs)
            {
                diagLogs.Add("[" + DateTime.Now.ToString("HH:mm:ss", CultureInfo.InvariantCulture) + "] " + m);
                if (diagLogs.Count > 60) diagLogs.RemoveAt(0);
            }
        }

        public string DiagnosticReport()
        {
            var g = Group;
            var lines = new List<string>
            {
                "PolaClip Windows · Protocol v3 (" + V3.CryptoBackend + ")",
                "device=" + DeviceName + " id=" + DeviceId.Substring(0, 8) + " owner=" + IsOwner,
                "enabled=" + Enabled + " state=" + State + " route=" + LastTransport,
                "room=" + (g == null ? "-" : g.RoomId.Substring(0, 6) + "…") + " epoch=" + (g == null ? 0 : g.Epoch) + " roster_rev=" + (g == null ? 0 : g.RosterRev) + " members=" + (g == null ? 0 : g.Roster.Count),
                "relay=" + (EffectiveRelay.Length == 0 ? "-" : EffectiveRelay) + " profile=" + (Limits == null ? "-" : Limits.Profile) + " crossNetworkUnavailable=" + CrossNetworkUnavailable,
                "lan=" + (LanListenUrl.Length == 0 ? "-" : LanListenUrl) + " clockOffset=" + clock.Offset + "s",
                "--- recent logs ---"
            };
            lock (diagLogs) lines.AddRange(diagLogs);
            return string.Join(Environment.NewLine, lines.ToArray());
        }

        void Notify()
        {
            var h = Changed;
            if (h != null) try { h(); } catch (Exception) { }
        }

        void Message(string m)
        {
            LastActionMessage = m;
            Notify();
        }

        void Toast(string m)
        {
            var h = OnNotice;
            if (h != null && !string.IsNullOrEmpty(m)) try { h(m); } catch (Exception) { }
        }

        // ------------------------------------------------------------------ persistence

        bool Persist()
        {
            V3GroupState g;
            lock (gate) g = group;
            return PersistState(g);
        }

        /// Writes one group state durably. Success MUST be checked before any
        /// kick / rotate / enroll result is reported (Fable #8).
        bool PersistState(V3GroupState g)
        {
            return g != null && V3SecureStore.Save(g, secretDir);
        }

        /// §6.4: wipe every group secret (kicked / left / dissolved). `kicked`
        /// additionally erases scope-k pinboard records when secret sync is on (§18.12).
        public void WipeGroup(string message) { WipeGroup(message, false); }

        public void WipeGroup(string message, bool kicked)
        {
            if (kicked) pinSync.OnKicked();                    // §18.12: secret records wiped when k was enabled
            kv.SetString("pinsync.scopeK", "0");               // kicked / left / closed: k opt-in resets (§18.12)
            pinSync.OnEpochChange();
            Stop();
            lock (gate)
            {
                group = null;
                relayReportedLeft.Clear();
                replay = new V3ReplayGuard();
                lastStreamId = null;
                catchUpBoot = null;
                catchUpSeq = -1;
                freshnessFailures.Clear();
                clockSkewSenderId = null;
                ClockSkewNotice = null;
                staged.Clear();
            }
            V3SecureStore.Wipe(secretDir);
            kv.SetString("sync.enabled", "0");
            State = SyncState.Disabled;
            OnlineDevices = new List<RemoteDevice>();
            if (message != null)
            {
                LastActionMessage = message;
                var h = OnRevoked;
                if (h != null) try { h(message); } catch (Exception) { }
            }
            Notify();
        }

        // ------------------------------------------------------------------ lifecycle

        public void StartIfEnabled()
        {
            if (!Enabled) { State = SyncState.Disabled; Notify(); return; }
            Restart();
        }

        void ScheduleNetworkReconnect(string reason)
        {
            if (!Enabled) return;
            lock (gate)
            {
                if (netDebounce != null) netDebounce.Dispose();
                netDebounce = new Timer(_ =>
                {
                    if (!Enabled) return;
                    lock (gate) probeCache.Clear();   // §9.3: network change → re-probe
                    var h = hub;
                    if (IsOwner && h != null && h.IsRunning && EffectiveRelay.Length == 0)
                    {
                        LogDiag(reason + " -> owner hub stays up");   // Falbe #6: no teardown of a running LAN hub
                        Notify();
                        return;
                    }
                    LogDiag(reason + " -> reconnect");
                    Restart();
                }, null, 900, Timeout.Infinite);
            }
        }

        public void Restart()
        {
            Stop();
            if (!Enabled) { State = SyncState.Disabled; Notify(); return; }
            V3GroupState g = Group;
            if (g == null) { State = SyncState.Error; ErrorText = "尚未加入同步组"; Notify(); return; }
            int gen;
            lock (gate) gen = ++runGeneration;
            State = SyncState.Connecting;
            protocolMismatch = false;
            StartHub(g, gen);
            if ((g.Relay.Length > 0 && !g.RelayClosed) || (!g.IsOwner && g.Hub.Length > 0)) StartStream(gen);
            else if (g.IsOwner) State = SyncState.Connected;   // LAN-only owner: the hub is the group
            Notify();
        }

        public void Stop()
        {
            LocalWindowsHub h;
            HttpWebRequest r;
            lock (gate)
            {
                runGeneration++;
                h = hub; hub = null;
                r = streamReq; streamReq = null;
                catchUpBoot = null;
                catchUpSeq = -1;
                clockSkewSenderId = null;
                ClockSkewNotice = null;
                relayDevices = new List<LocalWindowsHub.DeviceView>();
                hubDevices = new List<LocalWindowsHub.DeviceView>();
            }
            if (r != null) try { r.Abort(); } catch (Exception) { }
            if (h != null) h.Stop();
            LanListenUrl = "";
            var disconnected = OnlineDevices;
            OnlineDevices = new List<RemoteDevice>();
            pinSync.PeersDisconnected(disconnected.Select(d => d.Id));
            if (!Enabled) State = SyncState.Disabled;
        }

        bool Current(int gen) { lock (gate) return gen == runGeneration; }

        LocalWindowsHub.Context HubContext(V3GroupState g)
        {
            var k = g.GroupKeys();
            var c = new LocalWindowsHub.Context
            {
                RoomId = g.RoomId, SelfDeviceId = g.DeviceId, OwnerDeviceId = g.OwnerDeviceId, Epoch = g.Epoch, RosterRev = g.RosterRev,
                GroupMac = k.GroupMac, RosterIds = new HashSet<string>(g.Roster.Select(r => r.DeviceId))
            };
            if (g.IsOwner)
            {
                foreach (var m in g.ActiveMembers) c.LanKeys[m.DeviceId] = V3.DeriveDeviceKeys(g.RoomId, m.DeviceId, m.DeviceSecret).LanAuth;
                c.OwnerAuthLan = g.OwnerKeys().AuthLan;
                c.Revoked = new HashSet<string>(g.Revoked);
                c.Rekey = new Dictionary<string, string>(g.HubRekey);
                c.Roster = new Dictionary<string, string>(g.HubRoster);
            }
            return c;
        }

        void StartHub(V3GroupState g, int gen)
        {
            var h = new LocalWindowsHub(g.IsOwner ? LocalWindowsHub.Mode.OwnerHub : LocalWindowsHub.Mode.Inbox, preferredPort, HubContext(g), g.IsOwner ? pairBox : null);
            h.OnClip = (body, grp) =>
            {
                if (grp)
                {
                    if (!ValidatesDirect(body)) return false;
                    ThreadPool.QueueUserWorkItem(_ => Receive(body, SyncTransportMode.LanDirect));
                    return true;
                }
                ThreadPool.QueueUserWorkItem(_ => Receive(body, SyncTransportMode.LocalHost));
                return true;
            };
            h.OnLeave = dev => ThreadPool.QueueUserWorkItem(_ => MemberLeft(dev));
            h.OnDevicesChanged = list =>
            {
                lock (gate)
                {
                    hubDevices = list;
                    relayReportedLeft.ExceptWith(list.Where(d => d.Online).Select(d => d.DeviceId));
                }
                RebuildOnline();
            };
            if (!h.Start())
            {
                LogDiag("LAN " + (g.IsOwner ? "hub" : "inbox") + " failed to bind");
                return;
            }
            lock (gate)
            {
                if (gen != runGeneration) { h.Stop(); return; }
                hub = h;
            }
            string ip = DetectLanIp() ?? DetectTailscaleIp();
            if (ip != null && LanListenUrl.Length == 0) LanListenUrl = "http://" + ip + ":" + h.BoundPort.ToString(CultureInfo.InvariantCulture);
            LogDiag("LAN " + (g.IsOwner ? "hub" : "inbox") + " ready on " + h.BoundPort);
        }

        /// §4.6-1/2/3/7 crypto checks without consuming replay state (direct inbox 200 / 400).
        bool ValidatesDirect(byte[] body)
        {
            var g = Group;
            if (g == null) return false;
            var e = V3.ParseEnvelope(body);
            if (e == null || e.RoomId != g.RoomId || e.KeyEpoch != g.Epoch || !g.InRoster(e.SenderDeviceId) || e.SenderDeviceId == g.DeviceId) return false;
            if (e.TargetDeviceId.Length != 0 && e.TargetDeviceId != g.DeviceId) return false;
            try
            {
                V3.InnerHeader ih;
                V3.ParseInner(e.Open(g.GroupKeys().Content), e.MetaKind, e.Ephemeral, out ih);
                return true;
            }
            catch (V3Exception) { return false; }
        }

        // ------------------------------------------------------------------ endpoints

        V3Endpoint RelayEndpoint(V3GroupState g)
        {
            if (g.Relay.Length == 0) return null;
            var ok = g.OwnerKeys();
            return new V3Endpoint { Base = g.Relay, Prefix = "/r/" + g.RoomId, DeviceId = g.DeviceId, DevKey = g.DeviceKeys().RelayAuth, OwnerKey = ok == null ? null : ok.AuthRelay, Clock = clock };
        }

        V3Endpoint HubEndpoint(V3GroupState g)
        {
            if (g.Hub.Length == 0) return null;
            return new V3Endpoint { Base = g.Hub, Prefix = "", DeviceId = g.DeviceId, DevKey = g.DeviceKeys().LanAuth, Clock = clock };
        }

        /// The control endpoint: relay when configured, else the owner hub.
        V3Endpoint ControlEndpoint(V3GroupState g)
        {
            return g.Relay.Length > 0 && !g.RelayClosed ? RelayEndpoint(g) : HubEndpoint(g);
        }

        // ------------------------------------------------------------------ relay health / limits (§4.7, §10.5, §15.3)

        /// Fetches /api/health; rejects anything but protocol 3.
        public bool RefreshRelayHealth(string baseUrl)
        {
            try
            {
                var o = V3Http.Health(baseUrl, clock, 6000);
                if (V3.Int(V3.Get(o, "protocol")) != 3)
                {
                    protocolMismatch = true;
                    State = SyncState.Error;
                    ErrorText = "中继版本过旧（需要 Protocol v3），请升级 polaclip-relay";
                    Notify();
                    return false;
                }
                var l = new RelayLimits { Profile = V3.StrOf(o, "profile") ?? "private", FetchedAt = DateTime.UtcNow };
                var lim = V3.Get(o, "limits") as Dictionary<string, object>;
                if (lim != null)
                {
                    long t = V3.Int(V3.Get(lim, "max_text_bytes")) ?? 0, i = V3.Int(V3.Get(lim, "max_image_bytes")) ?? 0;
                    l.MaxText = t > 0 ? (int)Math.Min(t, V3.MaxRawBytes) : V3.MaxRawBytes;
                    l.MaxImage = i > 0 ? (int)Math.Min(i, V3.MaxRawBytes) : V3.MaxRawBytes;
                    l.MaxDevices = (int)(V3.Int(V3.Get(lim, "max_devices_per_room")) ?? 0);
                }
                Limits = l;
                CrossNetworkUnavailable = false;
                Notify();
                return true;
            }
            catch (Exception e)
            {
                if (e is V3Exception) { protocolMismatch = true; ErrorText = "中继版本过旧（需要 Protocol v3），请升级 polaclip-relay"; }
                else CrossNetworkUnavailable = true;
                Notify();
                return false;
            }
        }

        // ------------------------------------------------------------------ event stream (relay or owner hub)

        void StartStream(int gen)
        {
            new Thread(() => RunStream(gen)) { IsBackground = true, Name = "PolaClipV3Stream" }.Start();
        }

        void SleepGen(double seconds, int gen)
        {
            DateTime until = DateTime.UtcNow.AddSeconds(seconds);
            while (DateTime.UtcNow < until && Current(gen)) Thread.Sleep(200);
        }

        void RunStream(int gen)
        {
            double backoff = 5;
            while (Current(gen))
            {
                var g = Group;
                if (g == null) return;
                bool useRelay = g.Relay.Length > 0 && !g.RelayClosed;
                var ep = useRelay ? RelayEndpoint(g) : HubEndpoint(g);
                if (ep == null) return;
                var lim = Limits;
                if (useRelay && (lim == null || (DateTime.UtcNow - lim.FetchedAt).TotalHours > 1))
                {
                    if (!RefreshRelayHealth(g.Relay) && protocolMismatch) return;   // §15.3: refuse non-v3 relays
                }
                string hint = "";
                if (LanListenUrl.Length > 0)
                    try { hint = V3.SealLanHint(g.GroupKeys().Content, g.RoomId, g.Epoch, g.DeviceId, LanListenUrl, V3.Random(12)); }
                    catch (V3Exception) { hint = ""; }
                string since;
                lock (gate) since = lastStreamId ?? "0:0";
                string query = "since=" + since;
                var headers = ep.Headers("GET", "events", query, null, false, false);
                headers["Accept"] = "text/event-stream";
                if (hint.Length > 0) headers["X-Pola-Lan-Hint"] = hint;
                HttpWebRequest req = null;
                try
                {
                    req = V3Http.Make("GET", ep.Url("events", query), headers, 15000);
                    req.ReadWriteTimeout = 70000;
                    lock (gate)
                    {
                        if (gen != runGeneration) return;
                        streamReq = req;
                    }
                    HttpWebResponse resp;
                    try { resp = (HttpWebResponse)req.GetResponse(); }
                    catch (WebException we)
                    {
                        resp = we.Response as HttpWebResponse;
                        if (resp == null) throw;
                    }
                    using (resp)
                    {
                        int code = (int)resp.StatusCode;
                        if (code != 200)
                        {
                            var r = V3Http.Read(resp, 4096);
                            string err = r.Error;
                            if (code == 403 && err == "revoked")
                            {
                                // A member may only react to a revocation addressed to this device (Fable #1).
                                string revokedDevice = r.Header("X-Pola-Device-Id");
                                if (g == null || g.IsOwner || revokedDevice == g.DeviceId)
                                { if (g == null || !g.IsOwner) WipeGroup(RevokedMessage, true); return; }
                            }
                            long st;
                            if (code == 401 && err == "stale_ts" && long.TryParse(r.Header("X-Pola-Server-Ts"), NumberStyles.None, CultureInfo.InvariantCulture, out st))
                            {
                                clock.Update(st, DateTime.UtcNow, DateTime.UtcNow);
                                authFailures++;
                                if (authFailures <= 1) continue;
                                lock (gate)
                                {
                                    clockSkewSenderId = null;
                                    ClockSkewNotice = "本机时间与同步服务器相差约 " + Math.Max(1, Math.Abs(clock.Offset) / 60) + " 分钟，同步已暂停；请开启自动对时";
                                }
                            }
                            if (code == 401)
                            {
                                authFailures++;
                                State = SyncState.Error;
                                ErrorText = "凭据无效";
                                Notify();
                                if (authFailures >= 5) { Message("凭据无效，请重新配对"); return; }
                                SleepGen(Math.Min(30 * Math.Pow(2, authFailures - 1), 1800), gen);
                                continue;
                            }
                            LogDiag("stream HTTP " + code + " " + err);
                            if (useRelay) CrossNetworkUnavailable = true;
                            State = useRelay && LanListenUrl.Length > 0 ? SyncState.Connected : SyncState.Error;
                            if (State == SyncState.Error) ErrorText = "HTTP " + code;
                            Notify();
                            SleepGen(backoff, gen);
                            backoff = Math.Min(backoff * 2, 300);
                            continue;
                        }
                        authFailures = 0;
                        backoff = 5;
                        if (useRelay) CrossNetworkUnavailable = false;
                        State = SyncState.Connected;
                        LogDiag("stream connected " + (useRelay ? "relay" : "hub"));
                        Notify();
                        using (var s = resp.GetResponseStream())
                            V3Sse.ReadEvents(s, ev => Current(gen) && HandleStreamEvent(ev, ep, useRelay));
                    }
                    bool again;
                    lock (gate) { again = reconnectImmediately; reconnectImmediately = false; }
                    if (again) continue;
                }
                catch (Exception e)
                {
                    if (!Current(gen)) return;
                    LogDiag("stream error: " + e.Message);
                    if (useRelay)
                    {
                        CrossNetworkUnavailable = true;   // §11.1: keep LAN-direct going
                        State = SyncState.Connected;
                    }
                    else State = SyncState.Connecting;
                    Notify();
                }
                finally
                {
                    lock (gate) if (streamReq == req) streamReq = null;
                }
                if (!Current(gen)) return;
                SleepGen(backoff, gen);
                backoff = Math.Min(backoff * 2, 300);
            }
        }

        /// Returns false to end this stream (reconnect / stop decided by the loop).
        bool HandleStreamEvent(V3SseEvent ev, V3Endpoint ep, bool viaRelay)
        {
            var g = Group;
            if (g == null) return false;
            var o = V3.ParseObject(ev.Data);
            switch (ev.Type)
            {
                case "ready":
                    {
                        long? ts = V3.Int(V3.Get(o, "server_ts"));
                        if (ts != null)
                        {
                            clock.Update(ts.Value, DateTime.UtcNow, DateTime.UtcNow);
                            bool clearedServerSkew = false;
                            lock (gate)
                            {
                                if (Math.Abs(clock.Offset) <= 300 && clockSkewSenderId == null && ClockSkewNotice != null)
                                {
                                    ClockSkewNotice = null;
                                    clearedServerSkew = true;
                                }
                            }
                            if (clearedServerSkew) Notify();
                        }
                        SetCatchUpCursor(V3.StrOf(o, "latest_id"));
                        pinSync.ScheduleHeartbeat();                    // §18.12 T2
                        pinSync.ScheduleDigest(2 + rng.Next(0, 4));     // §18.12 T1
                        UpdateDevices(V3.Get(o, "devices"), viaRelay);
                        long ep2 = V3.Int(V3.Get(o, "epoch")) ?? g.Epoch, rev = V3.Int(V3.Get(o, "roster_rev")) ?? (long)g.RosterRev;
                        // §4.6-2: mailbox before any clip / history.  The owner
                        // is included: its mailbox carries the post-rotate rekey
                        // so the new epoch is recovered there (Fable #8).
                        if (ep2 > g.Epoch || rev > (long)g.RosterRev)
                            pinSync.ScheduleDigest(0);         // §18.12 T1: resync digest when behind
                        if (ep2 > g.Epoch || rev > (long)g.RosterRev)
                        {
                            uint before = g.Epoch;
                            FetchMailbox(ep);
                            var g2 = Group;
                            if (g2 == null) return false;
                            if (g2.Epoch != before) { lock (gate) reconnectImmediately = true; return false; }
                        }
                        FlushStaged();
                        break;
                    }
                case "clip":
                    {
                        string id = V3.StrOf(o, "id");
                        if (id != null) lock (gate) lastStreamId = id;
                        bool isCatchUp = ConsumeCatchUpCheck(id);
                        byte[] body = V3.Utf8(ev.Data);
                        var e = V3.ParseEnvelope(body);
                        if (e != null && e.KeyEpoch > g.Epoch) FetchMailbox(ep);
                        Receive(body, viaRelay ? SyncTransportMode.CloudRelay : SyncTransportMode.LocalHost, isCatchUp);
                        break;
                    }
                case "devices":
                    {
                        UpdateDevices(V3.Get(o, "devices"), viaRelay, V3.StrOf(o, "left"));
                        break;
                    }
                case "mailbox":
                    {
                        // Owner included: its own mailbox carries the post-rotate
                        // rekey so the epoch is recovered after a rekey (Fable #8).
                        uint before = g.Epoch;
                        FetchMailbox(ep);
                        var g2 = Group;
                        if (g2 == null) return false;
                        if (g2.Epoch != before) { lock (gate) reconnectImmediately = true; return false; }
                        break;
                    }
                case "revoked":
                    {
                        string reason = V3.StrOf(o, "reason");
                        string revokedDeviceId = V3.StrOf(o, "device_id");
                        if (reason == "closed")
                        {
                            lock (gate) if (group != null) group.RelayClosed = true;
                            Persist();
                            CrossNetworkUnavailable = true;
                            Message("中继已关闭此组，跨网络同步不可用");
                            return false;
                        }
                        // An owner is never revoked by a member kick/leave frame.  Only
                        // the relay's explicit closed signal tears down the owner's group (Fable #1).
                        if (g.IsOwner || revokedDeviceId != g.DeviceId) return true;
                        WipeGroup(reason == "left" ? "已退出同步组" : RevokedMessage, reason == "kicked");
                        return false;
                    }
                case "pair":
                    if (o != null) HandleRelayPair(o, ep);
                    break;
            }
            return true;
        }


        public HashSet<string> RelayReportedLeft
        {
            get { lock (gate) return new HashSet<string>(relayReportedLeft, StringComparer.Ordinal); }
        }
        public HashSet<string> IncompatiblePinSyncPeers
        {
            get { lock (gate) return new HashSet<string>(incompatiblePinSyncPeers, StringComparer.Ordinal); }
        }

        void UpdateDevices(object raw, bool viaRelay, string left = null)
        {
            var arr = raw as List<object>;
            var list = new List<LocalWindowsHub.DeviceView>();
            foreach (var x in arr ?? new List<object>())
            {
                var d = x as Dictionary<string, object>;
                string id = V3.StrOf(d, "device_id");
                if (d == null || id == null) continue;
                list.Add(new LocalWindowsHub.DeviceView
                {
                    DeviceId = id, Role = V3.StrOf(d, "role") ?? "member", Online = V3.Bool(V3.Get(d, "online")) == true,
                    ConnectedAt = V3.StrOf(d, "connected_at") ?? "", LanHint = V3.StrOf(d, "lan_hint") ?? ""
                });
            }
            lock (gate)
            {
                if (arr != null)
                {
                    if (viaRelay) relayDevices = list; else hubDevices = list;
                    relayReportedLeft.ExceptWith(list.Where(d => d.Online).Select(d => d.DeviceId));
                    if (viaRelay && group != null && group.IsOwner)
                    {
                        var present = new HashSet<string>(list.Select(d => d.DeviceId), StringComparer.Ordinal);
                        foreach (var member in group.ActiveMembers)
                            if (member.DeviceId != group.OwnerDeviceId && !present.Contains(member.DeviceId)) relayReportedLeft.Add(member.DeviceId);
                    }
                }
                if (viaRelay && left != null && group != null && group.IsOwner &&
                    group.ActiveMembers.Any(m => m.DeviceId == left))
                    relayReportedLeft.Add(left);
            }
            RebuildOnline();
        }

        /// Names come only from the owner-signed roster (S4); role from the relay is untrusted.
        void RebuildOnline()
        {
            var g = Group;
            if (g == null) { OnlineDevices = new List<RemoteDevice>(); Notify(); return; }
            var k = g.GroupKeys();
            var online = new Dictionary<string, LocalWindowsHub.DeviceView>();
            List<LocalWindowsHub.DeviceView> all;
            HashSet<string> hubOnlineIds;
            bool hubUp;
            lock (gate)
            {
                all = hubDevices.Concat(relayDevices).ToList();
                hubOnlineIds = new HashSet<string>(hubDevices.Where(x => x.Online).Select(x => x.DeviceId));
                hubUp = hub != null;
            }
            foreach (var d in all)
            {
                if (!d.Online) continue;
                LocalWindowsHub.DeviceView cur;
                if (!online.TryGetValue(d.DeviceId, out cur) || cur.LanHint.Length == 0) online[d.DeviceId] = d;
            }
            if (g.IsOwner && hubUp) online[g.DeviceId] = new LocalWindowsHub.DeviceView { DeviceId = g.DeviceId, Role = "owner", Online = true };
            if (!g.IsOwner && g.Hub.Length > 0 && hubOnlineIds.Count > 0 && !online.ContainsKey(g.OwnerDeviceId))
                online[g.OwnerDeviceId] = new LocalWindowsHub.DeviceView { DeviceId = g.OwnerDeviceId, Role = "owner", Online = true };
            var list = new List<RemoteDevice>();
            foreach (var r in g.Roster)
            {
                LocalWindowsHub.DeviceView d;
                if (!online.TryGetValue(r.DeviceId, out d)) continue;
                string url = "";
                if (d.LanHint.Length > 0)
                    try { url = V3.SanitizeLanUrl(V3.OpenLanHint(k.Content, g.RoomId, g.Epoch, r.DeviceId, d.LanHint)) ?? ""; }
                    catch (V3Exception) { url = ""; }
                if (r.DeviceId == g.OwnerDeviceId && url.Length == 0 && g.Hub.Length > 0) url = g.Hub;
                bool lanDirect = url.Length > 0 || hubOnlineIds.Contains(r.DeviceId) || (!g.IsOwner && r.DeviceId == g.OwnerDeviceId && g.Hub.Length > 0 && hubOnlineIds.Count > 0);
                list.Add(new RemoteDevice { Id = r.DeviceId, Name = r.Name, Platform = r.Platform, LanUrl = url, IsLanDirect = lanDirect, Role = r.Role });
            }
            var previous = OnlineDevices;
            OnlineDevices = list;
            pinSync.PeersDisconnected(previous.Select(d => d.Id).Where(id => !online.ContainsKey(id)));
            Notify();
            FlushStaged();
        }

        // ------------------------------------------------------------------ mailbox (§6.5)

        public void FetchMailbox(V3Endpoint ep)
        {
            var g = Group;
            if (g == null) return;
            if (ep == null) ep = ControlEndpoint(g);
            if (ep == null) return;
            try
            {
                var r = ep.Call("GET", "mailbox", null, false);
                if (r.Status == 410) { State = SyncState.Error; ErrorText = "离线过久，需要重新配对"; Message("离线过久，需要重新配对"); return; }
                if (r.Status == 403 && r.Error == "revoked")
                {
                    // Only a revocation addressed to this device may wipe us (Fable #1);
                    // an owner mailbox fetch is ignored rather than destroying the group.
                    string rd = r.Header("X-Pola-Device-Id");
                    if (g.IsOwner) return;
                    if (rd == g.DeviceId) WipeGroup(RevokedMessage, true);
                    return;
                }
                var arr = V3.Get(r.Json, "messages") as List<object>;
                if (r.Status != 200 || arr == null) return;
                ApplyMailbox(arr.Select(V3.MailboxMsg.From).Where(m => m != null).ToList(), g.DeviceKeys().Wrap);
            }
            catch (Exception e) { LogDiag("mailbox fetch failed: " + e.Message); }
        }

        /// Applies the newest rekey, then a newer roster for the resulting epoch.
        /// The recovered state is persisted BEFORE it becomes live, so a crash
        /// between apply and save can never strand the device on a dead epoch
        /// (Fable #8).  Returns false when nothing changed or persisting failed.
        public bool ApplyMailbox(List<V3.MailboxMsg> msgs, byte[] wrapKey)
        {
            V3GroupState next = null;
            bool epochChanged = false;
            lock (gate)
            {
                var g = group;
                if (g == null) return false;
                var opened = new List<V3.MailboxPlain>();
                foreach (var m in msgs)
                {
                    if (m.RoomId != g.RoomId || m.DeviceId != g.DeviceId) continue;
                    try
                    {
                        var p = V3.CheckMailboxPlain(m, m.Open(wrapKey), g.OwnerDeviceId, g.DeviceId);
                        if (p != null) opened.Add(p);
                    }
                    catch (V3Exception) { }
                }
                next = g.Clone();
                if (next == null) return false;
                var rk = opened.Where(p => p.Kind == "rekey" && p.KeyEpoch > next.Epoch).OrderByDescending(p => p.KeyEpoch).FirstOrDefault();
                if (rk != null && rk.GroupSecret != null)
                {
                    next.GroupSecret = rk.GroupSecret;   // the previous epoch's secret is dropped here (§3.3)
                    next.Epoch = rk.KeyEpoch;
                    next.RosterRev = rk.RosterRev;
                    next.Roster = rk.Roster;
                    epochChanged = true;
                    LogDiag("rekey applied → epoch " + next.Epoch);
                }
                var rs = opened.Where(p => p.Kind == "roster" && p.KeyEpoch == next.Epoch && p.RosterRev > next.RosterRev).OrderByDescending(p => p.RosterRev).FirstOrDefault();
                if (rs != null)
                {
                    next.RosterRev = rs.RosterRev;
                    next.Roster = rs.Roster;
                }
                if (ReferenceEquals(next.Roster, g.Roster) && next.Epoch == g.Epoch && next.RosterRev == g.RosterRev) return false;
                // Persist the new group secret/epoch before it goes live.
                if (!PersistState(next)) { LogDiag("mailbox state persist failed — keeping old epoch"); return false; }
                group = next;
                probeCache.Clear();
            }
            if (epochChanged) PinEpochChanged();               // §18.12 T3
            else pinSync.PruneRoster();
            var h = hub;
            var gs = Group;
            if (h != null && gs != null) h.Update(HubContext(gs));
            RebuildOnline();
            return true;
        }

        // ------------------------------------------------------------------ receive (§4.6)

        void SetCatchUpCursor(string latestId)
        {
            lock (gate)
            {
                catchUpBoot = null;
                catchUpSeq = -1;
                if (string.IsNullOrEmpty(latestId)) return;
                int colon = latestId.IndexOf(':');
                if (colon <= 0 || colon == latestId.Length - 1) return;
                long seq;
                if (long.TryParse(latestId.Substring(colon + 1), NumberStyles.Integer, CultureInfo.InvariantCulture, out seq) && seq >= 0)
                {
                    catchUpBoot = latestId.Substring(0, colon);
                    catchUpSeq = seq;
                }
            }
        }

        bool ConsumeCatchUpCheck(string clipId)
        {
            if (string.IsNullOrEmpty(clipId)) return false;
            int colon = clipId.IndexOf(':');
            if (colon <= 0 || colon == clipId.Length - 1) return false;
            long seq;
            if (!long.TryParse(clipId.Substring(colon + 1), NumberStyles.Integer, CultureInfo.InvariantCulture, out seq) || seq < 0) return false;
            string boot = clipId.Substring(0, colon);
            lock (gate)
            {
                if (catchUpBoot == null || catchUpSeq < 0) return false;
                if (!string.Equals(catchUpBoot, boot, StringComparison.Ordinal))
                {
                    catchUpBoot = null;
                    catchUpSeq = -1;
                    return false;
                }
                if (seq <= catchUpSeq)
                {
                    if (seq == catchUpSeq) { catchUpBoot = null; catchUpSeq = -1; }
                    return true;
                }
                catchUpBoot = null;
                catchUpSeq = -1;
                return false;
            }
        }

        public void Receive(byte[] body, SyncTransportMode via) { Receive(body, via, false); }

        public void Receive(byte[] body, SyncTransportMode via, bool isCatchUp)
        {
            var g = Group;
            if (g == null) return;
            var e = V3.ParseEnvelope(body);
            if (e == null || e.RoomId != g.RoomId) return;
            if (e.KeyEpoch != g.Epoch) return;                                    // only the current epoch (S3)
            if (e.SenderDeviceId == g.DeviceId) return;                           // §4.6-6
            var sender = g.Entry(e.SenderDeviceId);
            if (sender == null) return;                                           // §4.6-3
            bool forward = g.IsOwner && via == SyncTransportMode.CloudRelay;
            bool forSelf = e.TargetDeviceId.Length == 0 || e.TargetDeviceId == g.DeviceId;
            if (!forSelf && (!forward || g.Entry(e.TargetDeviceId) == null)) return;
            long now = clock.Now();
            bool live = via != SyncTransportMode.None;
            byte[] raw;
            V3.InnerHeader h;
            try { raw = V3.ParseInner(e.Open(g.GroupKeys().Content), e.MetaKind, e.Ephemeral, out h); }
            catch (V3Exception) { return; }                                       // silent drop (counted)
            // §4.6-5 freshness & clock-skew notice run only AFTER AES-GCM
            // authentication: an unauthenticated envelope must never record a
            // freshness failure or trigger the skew notice (Fable #7).
            if (live)
            {
                long skew = e.Ts - now;
                bool isPastHistoryCatchUp = isCatchUp && !e.Ephemeral && (h.Kind == "text" || h.Kind == "image");
                if (skew > 300) { NoteFreshnessFailure(e.SenderDeviceId, skew); return; }
                if (skew < -300)
                {
                    if (isPastHistoryCatchUp)
                    {
                        if (skew < -86400L) return;
                    }
                    else
                    {
                        NoteFreshnessFailure(e.SenderDeviceId, skew);
                        return;
                    }
                }
                else
                {
                    ClearFreshnessFailure(e.SenderDeviceId);
                }
            }
            if (!replay.Accept(e.SenderDeviceId, e.InstanceId, e.Seq)) return;   // §4.6-4 (LAN + relay double delivery)
            if (BlockedDeviceIds().Contains(e.SenderDeviceId)) return;
            if (h.Kind == "leave")
            {
                if (g.IsOwner && e.TargetDeviceId == g.DeviceId && e.TtlSeconds == 60)
                    HandleLeave(g, e, raw);
                return;
            }
            if (h.Kind == "member_added")
            {
                HandleMemberAdded(raw);
                return;
            }
            bool clearedLeft;
            lock (gate) clearedLeft = relayReportedLeft.Remove(e.SenderDeviceId);
            if (clearedLeft) Notify();
            if (h.Kind == "pin" && PinSyncCore.ParseBody(raw) == null) return;
            if (forward)
            {
                lock (gate)
                {
                    if (group == null || group.RoomId != e.RoomId || group.Epoch != e.KeyEpoch ||
                        group.RosterRev != g.RosterRev) return;
                    if (hub != null) hub.Publish(e, e.SenderDeviceId);
                }
            }
            if (!forSelf) return;
            if (h.Kind == "pin")
            {
                // §18.2 PinSync control traffic: never clipboard, history, dedup
                // or echo state — straight to the replica engine.
                HandlePin(e.SenderDeviceId, e.InstanceId, raw, e.KeyEpoch);
                return;
            }
            if (dedup.Seen(h.Kind, h.Sha256)) return;                            // §4.4
            echo.TryAcceptInbound(h.Kind + ":" + h.Sha256);
            if (via == SyncTransportMode.LanDirect) LastTransport = SyncTransportMode.LanDirect;
            else if (LastTransport != SyncTransportMode.LanDirect) LastTransport = via;
            var clip = new RemoteClip { Device = sender.Name, DeviceId = sender.DeviceId, Platform = sender.Platform, TtlSeconds = e.TtlSeconds, Ephemeral = e.Ephemeral };
            switch (h.Kind)
            {
                case "otp":
                    clip.Kind = "otp";
                    clip.Text = Encoding.UTF8.GetString(raw);
                    clip.TtlSeconds = Math.Max(1, e.TtlSeconds);
                    break;
                case "text":
                    string text = Encoding.UTF8.GetString(raw);
                    if (text.Length == 0) return;
                    clip.Kind = e.Ephemeral ? "otp" : "text";   // ephemeral text: burn after ttl, never stored
                    clip.Text = text;
                    break;
                case "image":
                    if (!SyncImages || raw.Length == 0) return;
                    clip.Kind = "image";
                    clip.Png = raw;
                    break;
                default: return;
            }
            Notify();
            var cb = OnRemote;
            if (cb != null) try { cb(clip); } catch (Exception) { }
        }

        void HandleLeave(V3GroupState g, V3.Envelope e, byte[] raw)
        {
            var member = g.ActiveMembers.FirstOrDefault(m => m.DeviceId == e.SenderDeviceId && m.DeviceId != g.OwnerDeviceId);
            if (member == null) return;
            var payload = V3.ParseObject(raw);
            if (payload == null || payload.Count != 4 || V3.Int(V3.Get(payload, "v")) != 3 ||
                V3.StrOf(payload, "device_id") != member.DeviceId || V3.Int(V3.Get(payload, "epoch")) != e.KeyEpoch)
                return;
            var proof = V3.B64uDecode(V3.StrOf(payload, "proof"), 32);
            var key = V3.DeriveDeviceKeys(g.RoomId, member.DeviceId, member.DeviceSecret).Wrap;
            var expected = V3.B64uDecode(V3.LeaveProof(key, g.RoomId, member.DeviceId, e.KeyEpoch), 32);
            if (proof == null || !V3.Equal(proof, expected)) return;
            lock (rotateLock)
            {
                var current = Group;
                if (current != null && current.RoomId == e.RoomId && current.Epoch == e.KeyEpoch)
                    Rotate(member.DeviceId, true);
            }
        }

        void NoteFreshnessFailure(string sender, long skew)
        {
            DateTime now = DateTime.UtcNow;
            int count;
            lock (gate)
            {
                List<DateTime> list;
                if (!freshnessFailures.TryGetValue(sender, out list)) { list = new List<DateTime>(); freshnessFailures[sender] = list; }
                list.RemoveAll(d => (now - d).TotalSeconds >= 600);
                list.Add(now);
                count = list.Count;
            }
            LogDiag("freshness failure from " + sender.Substring(0, 6) + " skew=" + skew + "s");
            if (count >= 2)
            {
                var g = Group;
                string name = (g == null ? null : g.NameOf(sender)) ?? "设备";
                lock (gate)
                {
                    clockSkewSenderId = sender;
                    ClockSkewNotice = "“" + name + "”的时间与本机相差约 " + Math.Max(1, Math.Abs(skew) / 60) + " 分钟，部分内容未同步；请开启两台设备的自动对时";
                }
                Toast(ClockSkewNotice);
                Notify();
            }
        }

        void ClearFreshnessFailure(string sender)
        {
            bool cleared = false;
            lock (gate)
            {
                freshnessFailures.Remove(sender);
                if (ClockSkewNotice != null && string.Equals(clockSkewSenderId, sender, StringComparison.Ordinal))
                {
                    ClockSkewNotice = null;
                    clockSkewSenderId = null;
                    cleared = true;
                }
            }
            if (cleared) Notify();
        }

        // ------------------------------------------------------------------ send (§4, §4.7, §9.4)

        public void PushText(string text) { if (OutboundSyncEnabled) PushText(text, null, null); }
        public void PushImage(byte[] png) { if (OutboundSyncEnabled) PushImage(png, null, null); }

        public void PushText(string text, string targetId, string targetName)
        {
            if (!Enabled || !IsPaired || string.IsNullOrEmpty(text)) return;
            byte[] raw = V3.Utf8(text);
            Dispatch("text", null, raw, targetId, targetName);
        }

        public void PushImage(byte[] png, string targetId, string targetName)
        {
            if (!Enabled || !IsPaired || !SyncImages || png == null || png.Length == 0) return;
            Dispatch("image", "image/png", png, targetId, targetName);
        }

        /// UI entry: resolves the sticky target (never a silent broadcast when it is offline).
        void Dispatch(string kind, string mime, byte[] raw, string targetId, string targetName)
        {
            bool explicitTarget = !string.IsNullOrEmpty(targetId);
            if (!explicitTarget)
            {
                if (!echo.ShouldPushOutbound(kind + ":" + V3.B64u(V3.Sha256(raw)))) return;   // remote echo / duplicate OS event
                if (HasStickyTarget) { targetId = StickyTargetId; targetName = StickyTargetName; }
            }
            string tid = targetId, tname = targetName ?? "";
            ThreadPool.QueueUserWorkItem(_ =>
            {
                if (!string.IsNullOrEmpty(tid) && !OnlineDevices.Any(d => d.Id == tid))
                {
                    var g = Group;
                    if (g != null && g.Relay.Length > 0 && !g.RelayClosed && !CrossNetworkUnavailable)
                    {
                        // the relay keeps a ≤ 10 min catch-up copy for the target only (§4.5-7)
                        var r0 = Send(kind, mime, raw, tid, 0, false);
                        if (r0 == SendResult.Sent) Toast("「" + Display(tname) + "」当前离线：已定向加密发送，10 分钟内上线即可收到");
                        return;
                    }
                    lock (gate)
                    {
                        staged.RemoveAll(p => (DateTime.UtcNow - p.At).TotalMinutes > 10);
                        if (staged.Count >= 16) staged.RemoveAt(0);
                        staged.Add(new PendingClip { Kind = kind, Mime = mime, Raw = raw, TargetId = tid, TargetName = tname, At = DateTime.UtcNow });
                    }
                    Toast("「" + Display(tname) + "」当前离线：已暂存，未广播给其他设备；上线后自动发送");
                    return;
                }
                Send(kind, mime, raw, string.IsNullOrEmpty(tid) ? null : tid, 0, false);
            });
        }

        static string Display(string n) { return string.IsNullOrEmpty(n) ? "目标设备" : n; }

        /// Sends staged sticky-target clips whose target is now online (fresh envelope, new seq/ts).
        void FlushStaged()
        {
            List<PendingClip> ready;
            lock (gate)
            {
                staged.RemoveAll(p => (DateTime.UtcNow - p.At).TotalMinutes > 10);
                var online = new HashSet<string>(OnlineDevices.Select(d => d.Id));
                ready = staged.Where(p => online.Contains(p.TargetId)).ToList();
                foreach (var p in ready) staged.Remove(p);
            }
            foreach (var p in ready)
            {
                var c = p;
                ThreadPool.QueueUserWorkItem(_ => Send(c.Kind, c.Mime, c.Raw, c.TargetId, 0, false));
            }
        }

        public int StagedCount { get { lock (gate) return staged.Count; } }

        /// §11.1 human sizes.
        public static string FormatSize(long n)
        {
            return n >= 1 << 20 ? (n / 1048576.0).ToString("0.0", CultureInfo.InvariantCulture) + " MB" : (n / 1024.0).ToString("0", CultureInfo.InvariantCulture) + " KB";
        }

        public V3.Envelope MakeEnvelope(string kind, string mime, byte[] raw, string target, int ttl)
        {
            var g = Group;
            if (g == null) throw new V3Exception("format");
            var k = g.GroupKeys();
            ulong s;
            lock (gate) s = ++seq;
            bool ephemeral = kind == "otp" || ttl > 0;
            var e = new V3.Envelope
            {
                RoomId = g.RoomId, KeyEpoch = g.Epoch, SenderDeviceId = g.DeviceId, InstanceId = instanceId, Seq = s, Ts = clock.Now(),
                MetaKind = kind == "image" ? "image" : "text", Ephemeral = ephemeral, TtlSeconds = ephemeral ? (ttl > 0 ? ttl : 60) : 0,
                TargetDeviceId = target ?? ""
            };
            byte[] inner = V3.BuildInner(kind, mime, raw, 0);
            if (kind != "image")
            {
                var l = Limits;
                int cap = g.Relay.Length == 0 || l == null ? 0 : l.MaxText;
                inner = V3.BuildInner(kind, mime, raw, V3.PaddedLength(inner.Length, cap));
            }
            e.Seal(k.Content, V3.Random(12), inner);
            return e;
        }

        /// One clip to every device (or one target): LAN-direct in parallel, then
        /// relay / owner hub. Never retried on 429 quota (§11). lanOnly: the user
        /// chose 「仅发送给同一 Wi-Fi 的设备」 (§4.7): LAN direct / owner hub only.
        public SendResult Send(string kind, string mime, byte[] raw, string target, int ttl, bool lanOnly)
        {
            var g = Group;
            if (g == null) return SendResult.Failed;
            if (raw.Length > V3.MaxRawBytes)
            {
                Notice("max_raw", (kind == "image" ? "图片 " : "文本 ") + FormatSize(raw.Length) + "，超过同步上限 12 MB，未发送到其他设备");
                return SendResult.TooLarge;
            }
            bool relayAllowed = !lanOnly && g.Relay.Length > 0 && !g.RelayClosed;
            var l = Limits;
            if (relayAllowed && l != null)
            {
                int cap = kind == "image" ? l.MaxImage : l.MaxText;
                if (raw.Length > cap)
                {
                    // §4.7 pre-check: before encryption, no network, no truncation, no retry
                    string lanTip = LanPeers(target).Count == 0 ? "" : "（同一 Wi-Fi 下可发送更大的图片：可选「仅发送给同一 Wi-Fi 的设备」）";
                    Notice("precheck_" + kind, (kind == "image" ? "图片 " : "文本 ") + FormatSize(raw.Length) + "，超过中继上限 " + FormatSize(cap) +
                        "，未发送到其他设备。请在同一 Wi-Fi 下发送或自建中继" + lanTip);
                    return SendResult.TooLarge;
                }
            }
            V3.Envelope env;
            try { env = MakeEnvelope(kind, mime, raw, target, ttl); }
            catch (V3Exception) { return SendResult.Failed; }
            byte[] body = env.Marshal();
            // 1) LAN direct (grp), in parallel, 250 ms probes
            int lanOk = 0;
            var peers = ProbedPeers(target);
            if (peers.Count > 0)
            {
                var threads = new List<Thread>();
                foreach (var p in peers)
                {
                    var peer = p;
                    var t = new Thread(() => { if (PostDirect(body, peer)) Interlocked.Increment(ref lanOk); }) { IsBackground = true };
                    threads.Add(t);
                    t.Start();
                }
                foreach (var t in threads) t.Join(6000);
            }
            // 2) owner hub fan-out to LAN subscribers
            var h = hub;
            if (g.IsOwner && h != null) h.Publish(env, g.DeviceId);
            if (target != null && lanOk > 0) { LastTransport = SyncTransportMode.LanDirect; Notify(); return SendResult.Sent; }
            // 3) relay (always for broadcasts: off-LAN devices + history)
            if (relayAllowed)
            {
                var ep = RelayEndpoint(g);
                var r = PostClip(env, ep);
                if (r == SendResult.Stale)
                {
                    // §11 409: fetch the mailbox, re-encrypt with the new epoch, resend once
                    FetchMailbox(ep);
                    var g2 = Group;
                    if (g2 != null && g2.Epoch != env.KeyEpoch)
                    {
                        try { r = PostClip(MakeEnvelope(kind, mime, raw, target, ttl), RelayEndpoint(g2)); }
                        catch (V3Exception) { r = SendResult.Failed; }
                    }
                }
                if (r == SendResult.Sent) { LastTransport = lanOk > 0 ? SyncTransportMode.LanDirect : SyncTransportMode.CloudRelay; Notify(); return SendResult.Sent; }
                if (r == SendResult.Quota) return lanOk > 0 ? SendResult.Sent : SendResult.Quota;
                CrossNetworkUnavailable = true;
                Notify();
            }
            else if (!g.IsOwner && !(target != null && lanOk > 0))
            {
                var hep = HubEndpoint(g);
                if (hep != null && PostClip(env, hep) == SendResult.Sent) { LastTransport = SyncTransportMode.LocalHost; Notify(); return SendResult.Sent; }
            }
            if (lanOk > 0 || g.IsOwner) { LastTransport = SyncTransportMode.LanDirect; Notify(); return SendResult.Sent; }
            return SendResult.Failed;
        }

        SendResult PostClip(V3.Envelope env, V3Endpoint ep)
        {
            if (ep == null) return SendResult.Failed;
            try
            {
                var r = ep.Call("POST", "clip", "", env.Marshal(), false, false, 60000);
                if (r.Status == 200) return SendResult.Sent;
                if (r.IsQuota)
                {
                    string limit = r.QuotaLimit ?? "unknown";
                    Notice(limit, QuotaMessage(limit, Limits));
                    var g = Group;
                    if (g != null && g.Relay.Length > 0) ThreadPool.QueueUserWorkItem(_ => RefreshRelayHealth(g.Relay));
                    return SendResult.Quota;   // MUST NOT auto-retry / queue (§11)
                }
                if (r.Status == 409 && r.Error == "stale_epoch") return SendResult.Stale;
                if (r.Status == 403 && r.Error == "revoked")
                {
                    // React only to a revocation addressed to this device (Fable #1).
                    string rd = r.Header("X-Pola-Device-Id");
                    var g = Group;
                    if (g != null && !g.IsOwner && rd == g.DeviceId) WipeGroup(RevokedMessage, true);
                    return SendResult.Failed;
                }
                LogDiag("POST clip → " + r.Status + " " + r.Error);
                return SendResult.Failed;
            }
            catch (Exception e)
            {
                LogDiag("POST clip failed: " + e.Message);
                return SendResult.Failed;
            }
        }

        /// §11.1 user copy per limit.
        public static string QuotaMessage(string limit, RelayLimits l)
        {
            switch (limit)
            {
                case "max_image_bytes": return "图片超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继";
                case "max_text_bytes": return "文本超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继";
                case "max_devices_per_room": return "该中继每个组最多 " + (l == null ? 0 : l.MaxDevices) + " 台设备，无法再添加";
                case "max_clips_per_min": return "发送过于频繁，已暂停同步，请稍后再试";
                case "max_bytes_per_day": return "今天的中继流量已用完，请在同一 Wi-Fi 下发送或自建中继；明天自动恢复";
                case "rooms_per_ip_hour": return "此网络创建组过于频繁，请稍后再试";
                default: return "中继拒绝了本次发送（超出使用限制）";
            }
        }

        /// Non-blocking, at most once per key per 60 s, never contains clip content (§11.1).
        void Notice(string key, string message)
        {
            DateTime now = DateTime.UtcNow, last;
            lock (gate)
            {
                if (lastQuotaNotice.TryGetValue(key, out last) && (now - last).TotalSeconds < 60) return;
                lastQuotaNotice[key] = now;
            }
            Message(message);
            Toast(message);
        }

        // ------------------------------------------------------------------ PinSync v1 (§18)

        /// The replica engine: records, digest/index/delta flow, §18.9 quarantine,
        /// §18.10 rate limiting — all transport/UI effects through delegates.
        readonly PinSyncEngine pinSync = new PinSyncEngine();
        Timer pinTick;

        /// scope `k` (secret group) is opt-in per device; `c` syncs by default (§18.4).
        public bool PinSyncSecretEnabled
        {
            get { return kv.GetString("pinsync.scopeK") == "1"; }
            set
            {
                kv.SetString("pinsync.scopeK", value ? "1" : "0");
                pinSync.ScheduleDigest(0);                     // T3
                Notify();
            }
        }
        public bool PinSyncRetentionPaused
        {
            get { return pinSync.RetentionPaused; }
            set { pinSync.RetentionPaused = value; }
        }

        /// §18.9 pending bulk-delete decision surfaced to the Settings banner.
        public string PinBulkPeerName { get; private set; }
        public int PinBulkCount { get; private set; }
        public bool PinBulkPending { get { return pinSync.BulkGatePending; } }

        /// Settings banner buttons: 应用 → apply the remote deletions;
        /// 忽略并恢复 → rewrite the items newer so the deletion is undone group-wide.
        public void ResolvePinBulkDelete(bool apply)
        {
            pinSync.ResolveBulkGate(apply);
            PinBulkPeerName = null;
            PinBulkCount = 0;
            Notify();
        }

        /// App wiring: the pinboard store mirror (engine → store direction).
        public Action<PinSyncCore.State> OnPinState = delegate { };

        public void LoadPinReplica(PinSyncCore.State state) { pinSync.LoadReplica(state); }

        public void BindPinReplicaEvents(PinboardStore store)
        {
            store.ReplicaReset += () => LoadPinReplica(store.SyncSnapshot());
            store.Imported += () => pinSync.ScheduleDigest(0);
        }

        /// App wiring: PinboardStore.Changed → adopt local edits as §18.3 writes.
        public void PinStoreChanged(PinSyncCore.State storeState)
        {
            if (storeState == null) return;
            pinSync.PullFromStore(storeState);
        }

        void InitPinSync()
        {
            pinSync.SelfBy = () => DeviceId;
            pinSync.KEnabled = () => PinSyncSecretEnabled;
            pinSync.OutboundEnabled = () => OutboundSyncEnabled;
            pinSync.OnlinePeerIds = () => new HashSet<string>(OnlineDevices.Select(d => d.Id).Where(id => id != DeviceId));
            pinSync.CurrentEpoch = () => { lock (gate) return group == null ? 0u : group.Epoch; };
            pinSync.IsActivePeer = id => { lock (gate) return group != null && id != group.DeviceId && group.Roster.Any(r => r.DeviceId == id); };
            pinSync.PeerName = id => { var g = Group; return (g == null ? null : g.NameOf(id)) ?? "设备"; };
            pinSync.SendRaw = (body, target, lanOnly) => SendControl(body, target, lanOnly);
            pinSync.ApplyStore = st =>
            {
                var cb = OnPinState;
                if (cb != null) try { cb(st); } catch (Exception e) { LogDiag("pinsync store apply failed: " + e.Message); }
            };
            pinSync.BulkGateAsk = (name, d) =>
            {
                PinBulkPeerName = name;
                PinBulkCount = d;
                Toast("「" + name + "」删除了 " + d + " 条常驻条目，请到设置确认");
                Notify();
            };
            pinTick = new Timer(_ => { pinSync.Tick(); RetryPendingDepartures(); }, null, 2000, 1000);
        }

        void RetryPendingDepartures()
        {
            string[] ids;
            lock (gate) ids = pendingDepartures.ToArray();
            foreach (var id in ids) Rotate(id, true);
        }

        /// Engine sees an authenticated `kind:"pin"` body (§4.6 checks already done).
        void HandlePin(string senderId, string instanceId, byte[] raw, uint? epoch = null)
        {
            var obj = V3.ParseObject(raw);
            long? version = obj == null ? null : V3.Int(V3.Get(obj, "v"));
            lock (gate)
            {
                if (version.HasValue && version.Value == PinSyncCore.Version) incompatiblePinSyncPeers.Remove(senderId);
                else incompatiblePinSyncPeers.Add(senderId);
            }
            Notify();
            if (!version.HasValue || version.Value != PinSyncCore.Version) return;
            try { pinSync.HandleMessage(senderId, instanceId, raw, epoch); }
            catch (Exception e) { LogDiag("pinsync handle failed: " + e.Message); }
        }

        /// Dedicated §18.2 control send: meta_kind "text", ephemeral ttl 60,
        /// inner kind "pin". Never touches dedup, echo, clipboard or history,
        /// and a 429 here never surfaces the §11.1 quota copy (§18.10).
        internal PinSendOutcome SendControl(byte[] body, string targetId, bool lanOnly)
        {
            var failed = new PinSendOutcome { Code = PinSendOutcome.Kind.Failed };
            var g = Group;
            if (!OutboundSyncEnabled || g == null || body == null || body.Length == 0 || body.Length > PinSyncCore.MaxMsgBytes) return failed;
            var k = g.GroupKeys();
            ulong s;
            lock (gate) s = ++seq;
            byte[] inner = V3.BuildInner("pin", null, body, 0);
            int padded = PinSyncCore.Bucket(inner.Length);
            if (padded == 0) return failed;
            inner = V3.BuildInner("pin", null, body, padded);
            var env = new V3.Envelope
            {
                RoomId = g.RoomId, KeyEpoch = g.Epoch, SenderDeviceId = g.DeviceId, InstanceId = instanceId,
                Seq = s, Ts = clock.Now(), MetaKind = "text", Ephemeral = true, TtlSeconds = PinSyncCore.TtlSeconds,
                TargetDeviceId = targetId ?? ""
            };
            env.Seal(k.Content, V3.Random(12), inner);
            byte[] wire = env.Marshal();
            // 1) LAN direct (grp), in parallel — same probes as normal sends
            int lanOk = 0;
            var peers = ProbedPeers(string.IsNullOrEmpty(targetId) ? null : targetId);
            if (peers.Count > 0)
            {
                var threads = new List<Thread>();
                foreach (var p in peers)
                {
                    var peer = p;
                    var t = new Thread(() => { if (PostDirect(wire, peer)) Interlocked.Increment(ref lanOk); }) { IsBackground = true };
                    threads.Add(t);
                    t.Start();
                }
                foreach (var t in threads) t.Join(6000);
            }
            // 2) owner hub fan-out (opaque control traffic; the hub stores nothing for ephemeral)
            var h = hub;
            if (g.IsOwner && h != null) h.Publish(env, g.DeviceId);
            // 3) relay unless suppressed / LAN-only
            if (!lanOnly && g.Relay.Length > 0 && !g.RelayClosed)
            {
                var r = PostControlEnvelope(env, RelayEndpoint(g));
                if (r.Code == PinSendOutcome.Kind.Stale)
                {
                    // §18.10: one mailbox catch-up + a fresh digest later, never a resend
                    FetchMailbox(null);
                    return r;
                }
                if (r.Code == PinSendOutcome.Kind.Quota) return r;
                if (r.Code == PinSendOutcome.Kind.Sent || lanOk > 0) return new PinSendOutcome { Code = PinSendOutcome.Kind.Sent };
                return r;
            }
            if (!g.IsOwner && lanOk == 0)
            {
                var hep = HubEndpoint(g);
                if (hep != null)
                {
                    var r = PostControlEnvelope(env, hep);
                    if (r.Code != PinSendOutcome.Kind.Failed) return r;
                }
            }
            return new PinSendOutcome { Code = lanOk > 0 || g.IsOwner ? PinSendOutcome.Kind.Sent : PinSendOutcome.Kind.Failed };
        }

        /// POST clip for PinSync control traffic: same wire path, but a 429 is
        /// data for §18.10 (Retry-After), never the §11.1 user copy.
        PinSendOutcome PostControlEnvelope(V3.Envelope env, V3Endpoint ep)
        {
            var r0 = new PinSendOutcome { Code = PinSendOutcome.Kind.Failed };
            if (ep == null) return r0;
            try
            {
                var r = ep.Call("POST", "clip", "", env.Marshal(), false, false, 60000);
                if (r.Status == 200) return new PinSendOutcome { Code = PinSendOutcome.Kind.Sent };
                if (r.Status == 429)
                {
                    long ra;
                    var o = new PinSendOutcome { Code = PinSendOutcome.Kind.Quota };
                    if (long.TryParse(r.Header("Retry-After"), NumberStyles.None, CultureInfo.InvariantCulture, out ra)) o.RetryAfterSec = ra;
                    LogDiag("pinsync relay 429 (limit " + (r.QuotaLimit ?? "-") + "), backoff " + Math.Max(PinSyncCore.QuotaBackoffSeconds, ra) + "s");
                    return o;
                }
                if (r.Status == 409 && r.Error == "stale_epoch") return new PinSendOutcome { Code = PinSendOutcome.Kind.Stale };
                if (r.Status == 403 && r.Error == "revoked")
                {
                    string rd = r.Header("X-Pola-Device-Id");
                    var g = Group;
                    if (g == null || g.IsOwner || rd == g.DeviceId)
                    { if (g == null || !g.IsOwner) WipeGroup(RevokedMessage, true); return r0; }
                    return r0;
                }
                LogDiag("pinsync POST clip → " + r.Status + " " + r.Error);
                return r0;
            }
            catch (Exception e)
            {
                LogDiag("pinsync POST clip failed: " + e.Message);
                return r0;
            }
        }

        /// Engine output after epoch/rekey/roster changes (§18.12).
        void PinEpochChanged()
        {
            pinSync.OnEpochChange();
            pinSync.ScheduleDigest(0);   // T3
        }

        // ------------------------------------------------------------------ LAN probing (§9.3)

        sealed class LanPeer { public string DeviceId, Url; public V3Endpoint Ep; }

        List<RemoteDevice> LanPeers(string target)
        {
            string self = DeviceId;
            return OnlineDevices.Where(d => d.Id != self && d.LanUrl.Length > 0 && (target == null || d.Id == target)).ToList();
        }

        List<LanPeer> ProbedPeers(string target)
        {
            var o = new List<LanPeer>();
            var g = Group;
            if (!LanDirectEnabled || g == null) return o;
            var k = g.GroupKeys();
            foreach (var d in LanPeers(target))
            {
                var ep = new V3Endpoint { Base = d.LanUrl, Prefix = "", DeviceId = g.DeviceId, DevKey = k.GroupMac, Grp = true, Clock = clock };
                ProbeEntry c;
                lock (gate) probeCache.TryGetValue(d.Id, out c);
                if (c != null && c.Url == d.LanUrl && c.Until > DateTime.UtcNow)
                {
                    if (c.Ok) o.Add(new LanPeer { DeviceId = d.Id, Url = d.LanUrl, Ep = ep });
                    continue;
                }
                bool ok = Hello(d.LanUrl, k.GroupMac, g.RoomId, d.Id);
                lock (gate) probeCache[d.Id] = new ProbeEntry { Url = d.LanUrl, Ok = ok, Until = DateTime.UtcNow.AddSeconds(ok ? 30 : 60) };
                if (ok) o.Add(new LanPeer { DeviceId = d.Id, Url = d.LanUrl, Ep = ep });
            }
            return o;
        }

        /// GET {lan_url}/api/lan/hello?n= with a 250 ms timeout; verifies the proof (§9.3, X10).
        public static bool Hello(string url, byte[] groupMac, string roomId, string peerId)
        {
            string n = V3.B64u(V3.Random(16));
            try
            {
                var r = V3Http.Send("GET", url + "/api/lan/hello?n=" + n, null, null, LanProbeTimeoutMs);
                string proof = V3.StrOf(r.Json, "proof");
                return r.Status == 200 && proof != null && V3.Equal(V3.Utf8(proof), V3.Utf8(V3.LanHelloProof(groupMac, roomId, peerId, n)));
            }
            catch (Exception) { return false; }
        }

        static bool PostDirect(byte[] body, LanPeer p)
        {
            try { return p.Ep.Call("POST", "clip", "", body, false, false, 5000).Status == 200; }
            catch (Exception) { return false; }
        }

        // ------------------------------------------------------------------ owner: create group (§6.2, §10.1)

        public CreateResult CreateGroup(string relay, string adminToken)
        {
            string baseUrl = "";
            if (!string.IsNullOrWhiteSpace(relay))
            {
                baseUrl = V3.NormalizeBase(relay);
                if (baseUrl == null) { Message(RelayConfig.MissingRelayNotice); return CreateResult.NeedsRelay; }
            }
            string roomId = V3.RandomHex32(), devId = V3.RandomHex32();
            var g = new V3GroupState
            {
                RoomId = roomId, DeviceId = devId, DeviceSecret = V3.Random(32), GroupSecret = V3.Random(32), Epoch = 1, RosterRev = 1,
                OwnerDeviceId = devId, Relay = baseUrl, Hub = "", OwnerSecret = V3.Random(32)
            };
            g.Roster.Add(new V3.RosterEntry { DeviceId = devId, Name = V3Names.Clean(DeviceName, "Windows"), Platform = "windows", Role = "owner" });
            if (baseUrl.Length > 0)
            {
                protocolMismatch = false;
                if (!RefreshRelayHealth(baseUrl))
                {
                    if (protocolMismatch) { Message("中继版本过旧（需要 Protocol v3），请升级 polaclip-relay"); return CreateResult.ProtocolMismatch; }
                    Message("无法连接中继，跨网络暂不可用");
                    return CreateResult.Unreachable;
                }
                var dk = g.DeviceKeys();
                var ok = g.OwnerKeys();
                byte[] admin = null;
                if (!string.IsNullOrWhiteSpace(adminToken))
                {
                    admin = V3.B64uDecode(adminToken.Trim(), 32);
                    if (admin == null) { Message("中继管理口令格式不正确（应为 43 位 base64url）"); return CreateResult.AdminRequired; }
                }
                var ep = new V3Endpoint { Base = baseUrl, Prefix = "/r/" + roomId, DeviceId = devId, DevKey = dk.RelayAuth, AdminKey = admin, Clock = clock };
                byte[] body = V3.Utf8("{\"owner_auth\":\"" + V3.B64u(ok.AuthRelay) + "\",\"device\":{\"device_id\":\"" + devId + "\",\"relay_auth_key\":\"" + V3.B64u(dk.RelayAuth) + "\"},\"epoch\":1}");
                try
                {
                    var r = ep.Call("POST", "room/init", "", body, false, admin != null, 15000);
                    if (r.Status == 403 && r.Error == "admin_required") { Message("该中继需要管理口令才能创建组"); return CreateResult.AdminRequired; }
                    if (r.Status == 429) { Message(QuotaMessage(r.QuotaLimit ?? "", Limits)); return CreateResult.Quota; }
                    if (r.Status != 201) { Message("创建组失败（中继 HTTP " + r.Status + " " + r.Error + "）"); return CreateResult.Failed; }
                }
                catch (Exception e) { Message("无法连接中继：" + e.Message); return CreateResult.Unreachable; }
            }
            ReplaceGroup(g);
            Message(baseUrl.Length == 0 ? "已创建局域网同步组" : "已创建同步组（E2EE 中继 + 局域网）");
            return CreateResult.Ok;
        }

        void ReplaceGroup(V3GroupState g)
        {
            Stop();
            V3SecureStore.Wipe(secretDir);
            // Persist the new group BEFORE it becomes live (Fable #8).
            if (!PersistState(g)) LogDiag("group persist failed before swap");
            lock (gate)
            {
                group = g;
                relayReportedLeft.Clear();
                replay = new V3ReplayGuard();
                lastStreamId = null;
                staged.Clear();
            }
            kv.SetString("sync.enabled", "1");
            UpgradeNotice = null;
            PinEpochChanged();                              // §18.12 T3
            Restart();
        }

        // ------------------------------------------------------------------ owner: pairing window (§7.1, §8)

        /// Opens the 120 s window (owner, or any enrolled member on a relay-backed group).
        /// Returns false (with PairingWindow.Message) when it cannot.
        public bool OpenPairingWindow()
        {
            var g = Group;
            if (g == null) return false;
            if (!g.IsOwner && (g.Relay.Length == 0 || g.RelayClosed))
            {
                PairingWindow.Message = "纯局域网同步组仅支持由组主机添加新设备";
                Notify();
                return false;
            }
            var l = Limits;
            if (l != null && l.MaxDevices > 0 && g.Relay.Length > 0 && g.Roster.Count >= l.MaxDevices)
            {
                PairingWindow.Message = QuotaMessage("max_devices_per_room", l);
                Notify();
                return false;
            }
            byte[] invite = V3.Random(32), sid = V3.Random(16);
            var w = new V3PairWindow(invite, DateTime.UtcNow);
            long exp = (long)(w.ExpiresAt - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
            string uri = "";
            string shortCode = "";
            string shareCodeDisplay = "";
            string name = V3Names.Clean(DeviceName, "Windows");
            if (g.Relay.Length > 0 && !g.RelayClosed)
            {
                var ep = RelayEndpoint(g);
                string relayUri = new V3.PairUri { Via = "relay", Relay = g.Relay, Room = g.RoomId, Sid = sid, InviteToken = invite, Exp = exp, Name = name }.ToString();
                byte[] body = V3.Utf8("{\"sid\":\"" + V3.B64u(sid) + "\",\"slot_token_hash\":\"" + V3.SlotTokenHash(V3.SlotToken(invite)) + "\",\"expires_in\":" + V3.PairWindowSeconds + ",\"pair_uri\":" + V3.JsonString(relayUri) + "}");
                try
                {
                    var r = ep.Call("POST", g.IsOwner ? "pair/slots" : "pair/member/slots", body, g.IsOwner);
                    if (r.Status == 201)
                    {
                        uri = relayUri;
                        shortCode = V3.StrOf(r.Json, "short_code") ?? "";
                        if (shortCode.Length > 0)
                        {
                            string defNorm = V3.NormalizeBase(RelayConfig.DefaultRelayUrl ?? "") ?? "";
                            string curNorm = V3.NormalizeBase(g.Relay) ?? g.Relay;
                            if (defNorm.Length > 0 && string.Equals(curNorm, defNorm, StringComparison.OrdinalIgnoreCase))
                            {
                                shareCodeDisplay = shortCode;
                            }
                            else
                            {
                                string hostLabel = V3.HostOf(curNorm) ?? curNorm;
                                Uri parsed;
                                if (Uri.TryCreate(curNorm, UriKind.Absolute, out parsed) && !parsed.IsDefaultPort && parsed.Port > 0)
                                    hostLabel = parsed.Host + ":" + parsed.Port;
                                shareCodeDisplay = hostLabel + "#" + shortCode;
                            }
                        }
                    }
                    else if (r.IsQuota) { PairingWindow.Message = QuotaMessage(r.QuotaLimit ?? "", Limits); Notify(); return false; }
                    else
                    {
                        LogDiag((g.IsOwner ? "pair/slots" : "pair/member/slots") + " → " + r.Status);
                        if (!g.IsOwner)
                        {
                            PairingWindow.Message = r.Status == 404
                                ? "当前中继版本暂不支持组员邀请，请升级中继或在组主机上添加设备"
                                : "打开成员配对窗口失败（中继 HTTP " + r.Status + "）";
                            Notify();
                            return false;
                        }
                    }
                }
                catch (Exception e)
                {
                    LogDiag("pair/slots failed: " + e.Message);
                    CrossNetworkUnavailable = true;
                    if (!g.IsOwner)
                    {
                        PairingWindow.Message = "无法连接中继服务器，暂时无法发起邀请";
                        Notify();
                        return false;
                    }
                }
            }
            if (uri.Length == 0 && g.IsOwner && LanListenUrl.Length > 0)
            {
                uri = new V3.PairUri { Via = "lan", Hub = LanListenUrl, Sid = sid, InviteToken = invite, Exp = exp, Name = name }.ToString();
                shareCodeDisplay = LanListenUrl;
            }
            if (uri.Length == 0 && !g.IsOwner)
            {
                PairingWindow.Message = "未能生成配对链接，请确认中继连接正常";
                Notify();
                return false;
            }
            lock (gate) { relayWaits.Clear(); deliveredGrantSessions.Clear(); }
            pairBox.Open(w, V3.B64u(sid));
            PairingWindow = new PairingWindowUI { Open = true, ExpiresAt = w.ExpiresAt, InviteUri = uri, ShortCode = shortCode, ShareCodeDisplay = shareCodeDisplay, RemainingAttempts = V3.SasAttempts };
            lock (gate)
            {
                if (pairTimer != null) pairTimer.Dispose();
                pairTimer = new Timer(_ =>
                {
                    pairBox.With(x => { if (x == w) x.Tick(DateTime.UtcNow); return 0; });
                    if (pairBox.Read(x => x == w && !x.IsOpen && !x.AwaitingSasConfirmation))
                    {
                        lock (gate)
                        {
                            if (pairTimer == null || PairingWindow.ExpiresAt != w.ExpiresAt) return;
                            pairTimer.Dispose();
                            pairTimer = null;
                            PendingSasConfirm = null;
                        }
                        FinishPairingWindow();
                    }
                    else Notify();
                }, null, 1000, 1000);
            }
            Notify();
            return true;
        }

        public void ClosePairingWindow()
        {
            pairBox.Close();
            FinishPairingWindow();
        }

        void FinishPairingWindow(string approvedSession = null)
        {
            lock (gate)
            {
                if (pairTimer != null) { pairTimer.Dispose(); pairTimer = null; }
            }
            bool wasOpen = PairingWindow.Open;
            PendingSasConfirm = null;
            PairingWindow.Open = false;
            PairingWindow.InviteUri = "";
            PairingWindow.ShortCode = "";
            PairingWindow.ShareCodeDisplay = "";
            Notify();
            var g = Group;
            if ((!wasOpen && approvedSession == null) || g == null || g.Relay.Length == 0 || g.RelayClosed) return;
            var ep = RelayEndpoint(g);
            string sid = pairBox.InviteSid;
            bool isOwner = g.IsOwner;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                FlushRelayWaits(ep);   // answer any parked relay waits
                if (!string.IsNullOrEmpty(approvedSession))
                {
                    var deadline = DateTime.UtcNow.AddSeconds(12);
                    while (DateTime.UtcNow < deadline && pairBox.InviteSid == sid)
                    {
                        bool delivered;
                        lock (gate) delivered = deliveredGrantSessions.Contains(approvedSession);
                        if (delivered) break;
                        Thread.Sleep(200);
                        FlushRelayWaits(ep);
                    }
                    if (pairBox.InviteSid == sid) Thread.Sleep(2000);
                }
                if (sid.Length > 0 && pairBox.InviteSid == sid)
                    try { ep.Call("DELETE", (isOwner ? "pair/slots/" : "pair/member/slots/") + sid, null, isOwner); } catch (Exception) { }
            });
        }

        void RefreshPairingUI()
        {
            var pw = PairingWindow;
            pairBox.Read(w =>
            {
                pw.Pending = w == null ? new List<string>() : w.PendingNames;
                pw.RemainingAttempts = w == null ? 0 : w.RemainingSasAttempts;
                return 0;
            });
            Notify();
        }

        /// §7.3 + Fable #11: after the digits match, the host must still make an
        /// explicit allow/deny decision — nothing enrolls on a match alone.
        public sealed class SasConfirmation
        {
            public string SessionId = "", Name = "", Platform = "", Sas = "";
        }
        public SasConfirmation PendingSasConfirm { get; private set; }

        /// The host types the joiner's 6 digits (§7.3). Returns true when the
        /// digits matched a device — the UI then asks allow/deny (ConfirmSas).
        public bool EnterSas(string input)
        {
            if (V3.NormalizeSas(input) == null) { PairingWindow.Message = "请输入 6 位数字校验码"; Notify(); return false; }
            var r = pairBox.With(w => w == null ? new V3PairWindow.SasResult { Closed = true } : w.EnterSas(input, DateTime.UtcNow));
            PairingWindow.RemainingAttempts = r.Remaining;
            if (r.Matched == null)
            {
                if (r.Closed)
                {
                    PairingWindow.Message = r.Remaining == 0 ? "校验码连续 3 次不一致，已关闭配对；如非本人操作请检查网络" : "配对窗口已关闭";
                    FinishPairingWindow();
                }
                else PairingWindow.Message = "校验码不一致，还可再试 " + r.Remaining + " 次";
                Notify();
                return false;
            }
            PendingSasConfirm = new SasConfirmation { SessionId = r.Matched, Name = r.MatchedName ?? "", Platform = r.MatchedPlatform ?? "", Sas = V3.NormalizeSas(input) };
            PairingWindow.Message = null;
            Notify();
            return true;
        }

        /// #11 host decision on a matched SAS (§7.3): allow → approve + enroll;
        /// deny → the joiner's wait ends with "denied". done(ok) fires on a
        /// background thread once the enroll finished (or immediately on deny).
        public void ConfirmSas(bool allow, Action<bool> done)
        {
            SasConfirmation p;
            lock (gate)
            {
                p = PendingSasConfirm;
                PendingSasConfirm = null;
                if (p != null && pairTimer != null) { pairTimer.Dispose(); pairTimer = null; }
            }
            if (p == null) { if (done != null) done(false); return; }
            if (!allow)
            {
                pairBox.With(w => { if (w != null) w.ConfirmSas(p.SessionId, false); return 0; });
                PairingWindow.Message = "已拒绝 " + (p.Name.Length > 0 ? p.Name : "该设备");
                FinishPairingWindow();
                if (done != null) done(false);
                return;
            }
            Notify();
            ThreadPool.QueueUserWorkItem(_ =>
            {
                bool ok = pairBox.With(w => w != null && DateTime.UtcNow < w.ExpiresAt && w.ConfirmSas(p.SessionId, true));
                if (ok) ok = Enroll(p.SessionId);
                FinishPairingWindow(ok ? p.SessionId : null);
                if (done != null) try { done(ok); } catch (Exception) { }
            });
        }

        bool Enroll(string sessionId)
        {
            var g = Group;
            if (g == null) return false;
            if (!g.IsOwner && (g.Relay.Length == 0 || g.RelayClosed)) return false;
            var s = pairBox.Read(w => w == null ? null : w.Find(sessionId));
            if (s == null) return false;
            string id = V3.RandomHex32();
            byte[] secret = V3.Random(32);
            string created = DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
            if (g.Relay.Length > 0 && !g.RelayClosed)
            {
                var dk = V3.DeriveDeviceKeys(g.RoomId, id, secret);
                byte[] body = V3.Utf8("{\"device_id\":\"" + id + "\",\"relay_auth_key\":\"" + V3.B64u(dk.RelayAuth) + "\",\"created_at\":\"" + created + "\"}");
                V3Response r = null;
                try { r = RelayEndpoint(g).Call("POST", g.IsOwner ? "devices/enroll" : "devices/member-enroll", body, g.IsOwner); } catch (Exception) { }
                if (r == null || r.Status != 201)
                {
                    pairBox.With(w => { if (w != null) w.Deny(sessionId); return 0; });
                    PairingWindow.Message = r != null && r.IsQuota ? QuotaMessage("max_devices_per_room", Limits) : "添加设备失败（中继 HTTP " + (r == null ? 0 : r.Status) + "）";
                    Notify();
                    return false;
                }
            }
            List<V3.MailboxMsg> msgs = new List<V3.MailboxMsg>();
            lock (gate)
            {
                var gg = group;
                if (gg == null) return false;
                var next = gg.Clone();
                if (gg.IsOwner)
                    next.Members.Add(new V3MemberRecord { DeviceId = id, Name = s.Name, Platform = s.Platform, DeviceSecret = secret, CreatedAt = created });
                next.Roster.Add(new V3.RosterEntry { DeviceId = id, Name = s.Name, Platform = s.Platform, Role = "member" });
                next.RosterRev += 1;
                if (gg.IsOwner)
                {
                    // §6.3-4 roster mailbox (relay requires full coverage); the new device also gets its roster in the grant.
                    msgs = MailboxBatch(next, "roster", null, false, null);   // relay requires every non-revoked device incl. the new one
                    StoreHubMailboxInto(next, msgs);
                }
                // The new member's keys/roster are durable BEFORE the state goes
                // live and before success is reported (Fable #8).
                if (!PersistState(next))
                {
                    pairBox.With(w => { if (w != null) w.Deny(sessionId); return 0; });
                    PairingWindow.Message = "保存组状态失败，未能添加设备";
                    Notify();
                    return false;
                }
                group = next;
                g = next;
            }
            if (g.IsOwner && g.Relay.Length > 0 && !g.RelayClosed && msgs.Count > 0)
            {
                byte[] body = V3.Utf8("{\"messages\":[" + string.Join(",", msgs.Select(m => m.Json()).ToArray()) + "]}");
                try
                {
                    var r = RelayEndpoint(g).Call("POST", "mailbox", body, true);
                    if (r.Status != 200) LogDiag("roster mailbox → " + r.Status + " " + r.Error);
                }
                catch (Exception e) { LogDiag("roster mailbox failed: " + e.Message); }
            }
            var h = hub;
            if (g.IsOwner && h != null) { h.Update(HubContext(Group)); h.NotifyMailbox(msgs.Select(m => m.DeviceId).ToList(), g.Epoch, g.RosterRev); }
            var grant = new V3.Grant
            {
                RoomId = g.RoomId, Relay = g.Relay, Hub = g.IsOwner ? LanListenUrl : g.Hub, DeviceId = id, DeviceSecret = secret, KeyEpoch = g.Epoch,
                RosterRev = g.RosterRev, GroupSecret = g.GroupSecret, Roster = g.Roster, OwnerDeviceId = g.OwnerDeviceId, IssuedAt = clock.Now()
            };
            bool attached = pairBox.With(w => w != null && w.AttachGrant(sessionId, grant));
            if (!attached) return false;
            if (g.Relay.Length > 0) FlushRelayWaits(RelayEndpoint(g));
            if (!g.IsOwner && g.Relay.Length > 0 && !g.RelayClosed)
            {
                byte[] announce = V3.Utf8("{\"v\":3,\"device_id\":" + V3.JsonString(id) + ",\"name\":" + V3.JsonString(s.Name) +
                    ",\"platform\":" + V3.JsonString(s.Platform) + ",\"device_secret\":" + V3.JsonString(V3.B64u(secret)) +
                    ",\"created_at\":" + V3.JsonString(created) + "}");
                var env = new V3.Envelope
                {
                    RoomId = g.RoomId, KeyEpoch = g.Epoch, SenderDeviceId = g.DeviceId, InstanceId = instanceId,
                    Ts = clock.Now(), MetaKind = "text", Ephemeral = true, TtlSeconds = 300, TargetDeviceId = ""
                };
                lock (gate) env.Seq = ++seq;
                env.Seal(g.GroupKeys().Content, V3.Random(12), V3.BuildInner("member_added", null, announce, 0));
                PostControlEnvelope(env, RelayEndpoint(g));
            }
            Message("已添加 " + s.Name);
            RebuildOnline();
            return true;
        }

        void HandleMemberAdded(byte[] raw)
        {
            var payload = V3.ParseObject(raw);
            if (payload == null || V3.Int(V3.Get(payload, "v")) != 3) return;
            string id = V3.StrOf(payload, "device_id");
            string nameRaw = V3.StrOf(payload, "name");
            string platform = V3.StrOf(payload, "platform");
            byte[] secret = V3.B64uDecode(V3.StrOf(payload, "device_secret"), 32);
            if (!V3.IsHex32(id) || string.IsNullOrEmpty(nameRaw) || string.IsNullOrEmpty(platform) || secret == null) return;
            string name = V3Names.Clean(nameRaw, "Device");
            string created = V3.StrOf(payload, "created_at") ?? DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
            List<V3.MailboxMsg> msgs = new List<V3.MailboxMsg>();
            V3GroupState updated = null;
            lock (gate)
            {
                var gg = group;
                if (gg == null || gg.Revoked.Contains(id) || id == gg.DeviceId) return;
                bool inRoster = gg.Roster.Any(r => r.DeviceId == id);
                bool inMembers = gg.Members.Any(m => m.DeviceId == id);
                if (inRoster && (!gg.IsOwner || inMembers)) return;
                var next = gg.Clone();
                if (!inRoster)
                {
                    next.Roster.Add(new V3.RosterEntry { DeviceId = id, Name = name, Platform = platform, Role = "member" });
                    next.RosterRev += 1;
                }
                if (next.IsOwner && !inMembers)
                {
                    next.Members.Add(new V3MemberRecord { DeviceId = id, Name = name, Platform = platform, DeviceSecret = secret, CreatedAt = created });
                }
                if (next.IsOwner)
                {
                    msgs = MailboxBatch(next, "roster", null, false, null);
                    StoreHubMailboxInto(next, msgs);
                }
                if (!PersistState(next)) { LogDiag("member_added persist failed"); return; }
                group = next;
                updated = next;
            }
            if (updated != null && updated.IsOwner)
            {
                var h = hub;
                if (h != null) { h.Update(HubContext(updated)); h.NotifyMailbox(msgs.Select(m => m.DeviceId).ToList(), updated.Epoch, updated.RosterRev); }
                if (updated.Relay.Length > 0 && !updated.RelayClosed && msgs.Count > 0)
                {
                    var gSnap = updated;
                    var mSnap = msgs;
                    ThreadPool.QueueUserWorkItem(_ =>
                    {
                        byte[] body = V3.Utf8("{\"messages\":[" + string.Join(",", mSnap.Select(m => m.Json()).ToArray()) + "]}");
                        try
                        {
                            var r = RelayEndpoint(gSnap).Call("POST", "mailbox", body, true);
                            if (r.Status != 200) LogDiag("member_added roster mailbox → " + r.Status + " " + r.Error);
                        }
                        catch (Exception e) { LogDiag("member_added roster mailbox failed: " + e.Message); }
                    });
                }
            }
            RebuildOnline();
        }

        /// Mailbox messages for every non-revoked member (+ optionally the owner itself).
        List<V3.MailboxMsg> MailboxBatch(V3GroupState g, string kind, byte[] groupSecret, bool includeOwner, string excluding)
        {
            var targets = g.ActiveMembers.Where(m => m.DeviceId != excluding).Select(m => new KeyValuePair<string, byte[]>(m.DeviceId, m.DeviceSecret)).ToList();
            if (includeOwner) targets.Add(new KeyValuePair<string, byte[]>(g.DeviceId, g.DeviceSecret));
            byte[] pt = V3.MailboxPlaintext(kind, g.Epoch, g.RosterRev, groupSecret, g.Roster, g.DeviceId, clock.Now());
            var o = new List<V3.MailboxMsg>();
            foreach (var t in targets)
            {
                var m = new V3.MailboxMsg { Kind = kind, RoomId = g.RoomId, DeviceId = t.Key, KeyEpoch = g.Epoch, RosterRev = g.RosterRev };
                m.Seal(V3.DeriveDeviceKeys(g.RoomId, t.Key, t.Value).Wrap, V3.Random(12), pt);
                o.Add(m);
            }
            return o;
        }

        /// Stores per-device LAN mailbox messages into one group state (the
        /// caller persists that state BEFORE it goes live — Fable #8).
        static void StoreHubMailboxInto(V3GroupState st, List<V3.MailboxMsg> msgs)
        {
            foreach (var m in msgs)
            {
                if (m.DeviceId == st.DeviceId) continue;
                if (m.Kind == "rekey") { st.HubRekey[m.DeviceId] = m.Json(); st.HubRoster.Remove(m.DeviceId); }
                else st.HubRoster[m.DeviceId] = m.Json();
            }
        }

        /// Relay pairing: event pair {sid, step, req_id, body} → /respond.
        void HandleRelayPair(Dictionary<string, object> o, V3Endpoint ep)
        {
            string sid = V3.StrOf(o, "sid"), step = V3.StrOf(o, "step"), reqId = V3.StrOf(o, "req_id");
            var bodyObj = V3.Get(o, "body") as Dictionary<string, object>;
            if (sid == null || sid != pairBox.InviteSid || step == null || reqId == null || bodyObj == null) return;
            byte[] body = V3.Utf8(MiniJsonWriter.Write(bodyObj));
            DateTime now = DateTime.UtcNow;
            int st = 0;
            byte[] answer = null;
            switch (step)
            {
                case "commit":
                    // the relay already verified the slot token (it only stores its hash)
                    st = pairBox.With(w =>
                    {
                        byte[] a;
                        if (w == null) { answer = V3PairWindow.Err("not_found"); return 404; }
                        int c = w.Commit(body, "invite", w.SlotToken, now, out a);
                        answer = a;
                        return c;
                    });
                    break;
                case "reveal":
                    st = pairBox.With(w =>
                    {
                        byte[] a;
                        if (w == null) { answer = V3PairWindow.Err("not_found"); return 404; }
                        int c = w.Reveal(body, "invite", now, out a);
                        answer = a;
                        return c;
                    });
                    break;
                case "wait":
                    string session = V3.StrOf(bodyObj, "session_id");
                    if (session == null) return;
                    st = pairBox.Read(w =>
                    {
                        byte[] a;
                        if (w == null) { answer = V3PairWindow.Err("not_found"); return 404; }
                        int c = w.WaitAnswer(session, now, out a);
                        answer = a;
                        return c;
                    });
                    if (st == 0) { lock (gate) relayWaits[session] = reqId; return; }   // park until the SAS decision
                    Respond(ep, sid, reqId, st, answer);
                    if (st == 200) { lock (gate) deliveredGrantSessions.Add(session); }
                    return;
                default: return;
            }
            if (st != 0) Respond(ep, sid, reqId, st, answer);
        }

        void FlushRelayWaits(V3Endpoint ep)
        {
            string sid = pairBox.InviteSid;
            List<KeyValuePair<string, string>> waits;
            lock (gate) waits = relayWaits.ToList();
            foreach (var w in waits)
            {
                byte[] a = null;
                int st = pairBox.Read(x =>
                {
                    byte[] b;
                    if (x == null) { a = V3PairWindow.Err("not_found"); return 404; }
                    int c = x.WaitAnswer(w.Key, DateTime.UtcNow, out b);
                    a = b;
                    return c;
                });
                if (st == 0) continue;
                lock (gate) relayWaits.Remove(w.Key);
                Respond(ep, sid, w.Value, st, a);
                if (st == 200) { lock (gate) deliveredGrantSessions.Add(w.Key); }
            }
        }

        void Respond(V3Endpoint ep, string sid, string reqId, int status, byte[] body)
        {
            var g = Group;
            bool isOwner = g != null && g.IsOwner;
            byte[] b = V3.Concat(V3.Utf8("{\"req_id\":" + V3.JsonString(reqId) + ",\"status\":" + status + ",\"body\":"), body ?? V3.Utf8("{}"), V3.Utf8("}"));
            try
            {
                var r = ep.Call("POST", "pair/" + sid + "/respond", b, isOwner);
                LogDiag("pair respond " + status + " → " + r.Status + " " + r.Error);
            }
            catch (Exception e) { LogDiag("pair respond failed: " + e.Message); }
        }

        // ------------------------------------------------------------------ owner: kick / epoch rotation (§6.4, §6.6)

        /// UI entry (non-blocking).
        public void KickDevice(string deviceId, Action<bool> done)
        {
            ThreadPool.QueueUserWorkItem(_ =>
            {
                bool ok = Kick(deviceId);
                if (done != null) try { done(ok); } catch (Exception) { }
            });
        }

        /// Atomic single-owner kick: revoke + next_epoch = epoch + 1 + rekey mailbox.
        public bool Kick(string id)
        {
            var g = Group;
            if (g == null || !g.IsOwner) { Message("只有组主机可以断开设备"); return false; }
            if (id == g.OwnerDeviceId) { Message("不能断开组主机"); return false; }
            if (!g.ActiveMembers.Any(m => m.DeviceId == id)) return false;
            return Rotate(id, false);
        }

        void MemberLeft(string id)
        {
            var g = Group;
            if (g == null || !g.IsOwner || !g.ActiveMembers.Any(m => m.DeviceId == id)) return;
            Rotate(id, true);
        }

        readonly object rotateLock = new object();
        readonly HashSet<string> pendingDepartures = new HashSet<string>(StringComparer.Ordinal);

        bool Rotate(string id, bool left)
        {
            lock (rotateLock)
            {
                var g = Group;
                if (g == null || !g.IsOwner || g.Epoch == uint.MaxValue) return false;
                if (id != null && !g.ActiveMembers.Any(m => m.DeviceId == id)) return false;
                string name = (id == null ? null : g.NameOf(id)) ?? "设备";
                string now = DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
                var next = g.Clone();
                if (id != null)
                {
                    foreach (var m in next.Members) if (m.DeviceId == id) m.RevokedAt = now;
                    if (!next.Revoked.Contains(id)) next.Revoked.Add(id);
                    next.Roster.RemoveAll(r => r.DeviceId == id);
                    next.HubRekey.Remove(id);
                    next.HubRoster.Remove(id);
                }
                byte[] newSecret = V3.Random(32);
                next.Epoch += 1;
                next.RosterRev += 1;
                next.GroupSecret = newSecret;
                // owner included so the batch is never empty (the relay requires ≥ 1)
                var msgs = MailboxBatch(next, "rekey", newSecret, true, null);
                if (g.Relay.Length > 0 && !g.RelayClosed)
                {
                    var ep = RelayEndpoint(g);
                    string batch = string.Join(",", msgs.Select(m => m.Json()).ToArray());
                    V3Response r = null;
                    try
                    {
                        if (id != null)
                            r = ep.Call("POST", "devices/kick", V3.Utf8("{\"device_id\":\"" + id + "\",\"next_epoch\":" + next.Epoch + ",\"mailbox\":[" + batch + "]}"), true);
                        // If the member self-revoked first, the relay requires a
                        // rekey batch for its remaining registry instead.
                        if (id == null || (r.Status == 409 && r.Error == "conflict"))
                            r = ep.Call("POST", "epoch", V3.Utf8("{\"next_epoch\":" + next.Epoch + ",\"mailbox\":[" + batch + "]}"), true);
                    }
                    catch (Exception e) { LogDiag("rotate failed: " + e.Message); }
                    if (r == null || r.Status != 200)
                    {
                        Message("断开 " + name + " 失败（中继 HTTP " + (r == null ? 0 : r.Status) + " " + (r == null ? "" : r.Error) + "）");
                        if (left && id != null) lock (gate) pendingDepartures.Add(id);
                        return false;
                    }
                }
                StoreHubMailboxInto(next, msgs);
                // The rotated epoch / kicked roster is durable BEFORE the state
                // goes live and before success is reported (Fable #8).
                if (!PersistState(next))
                {
                    Message("保存组状态失败，未应用密钥轮换");
                    if (left && id != null) lock (gate) pendingDepartures.Add(id);
                    return false;
                }
                lock (gate)
                {
                    group = next;
                    if (id != null) pendingDepartures.Remove(id);
                    probeCache.Clear();
                    if (id != null) { relayReportedLeft.Remove(id); incompatiblePinSyncPeers.Remove(id); }
                }
                var h = hub;
                if (h != null)
                {
                    // Fable #9: the revoke MUST reach LAN subscribers before the
                    // hub context (keys/epoch) is updated.
                    if (id != null) h.Revoke(id, left ? "left" : "kicked");
                    h.Update(HubContext(Group));
                    h.NotifyMailbox(msgs.Select(m => m.DeviceId).ToList(), next.Epoch, next.RosterRev);
                }
                PinEpochChanged();                               // §18.12 T3
                Message(left ? name + " 已退出，组密钥已轮换" : "已断开 " + name + "，组密钥已轮换（epoch " + next.Epoch + "）");
                if (next.Relay.Length > 0 && !next.RelayClosed)
                {
                    // reconnect the relay stream with the new epoch's lan_hint
                    int gen;
                    HttpWebRequest old;
                    lock (gate) { gen = ++runGeneration; old = streamReq; streamReq = null; }
                    if (old != null) try { old.Abort(); } catch (Exception) { }
                    StartStream(gen);
                }
                RebuildOnline();
                return true;
            }
        }

        // ------------------------------------------------------------------ member: join (§7.3, §8.2)

        /// Parses an incoming link: v3 invite, or a legacy one (rejected with copy).
        public static string CheckPairingLink(string raw, out V3.PairUri uri)
        {
            uri = V3.PairUri.Parse(raw);
            if (uri != null) return "v3";
            return V3.PairUri.IsLegacy(raw) ? "legacy" : "invalid";
        }

        public const string LegacyLinkMessage = "该配对码来自旧版本，请在主机上升级到 PolaClip v3 后重新打开「添加设备」";

        /// Normalizes an 8-char Crockford-style short pairing code (strips '-', ' ', '_').
        public static string NormalizeShortPairCode(string raw)
        {
            if (string.IsNullOrEmpty(raw)) return null;
            var sb = new StringBuilder(8);
            string up = raw.Trim().ToUpperInvariant();
            for (int i = 0; i < up.Length; i++)
            {
                char c = up[i];
                if (c == '-' || c == ' ' || c == '_') continue;
                if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z')) sb.Append(c);
                else return null;
            }
            return sb.Length == 8 ? sb.ToString() : null;
        }

        /// Parses any join input across all 4 topologies:
        /// 1) Full polaclip://v3/pair?... link
        /// 2) Bare 8-char short code (7K3M-9X2Q) resolved against defaultRelay
        /// 3) Self-hosted relay.example.com#7K3M-9X2Q
        /// 4) Direct LAN / Tailscale host (macmini-m4, 100.64.x.y, 192.168.1.20, http://...:8766)
        public static SmartJoinTarget ParseSmartJoin(string rawInput, string defaultRelay)
        {
            string raw = (rawInput ?? "").Trim();
            if (raw.Length == 0) return new SmartJoinTarget { Kind = SmartJoinKind.Invalid };
            string lower = raw.ToLowerInvariant();
            if (lower.StartsWith("polaclip://", StringComparison.Ordinal) || lower.StartsWith("clipline://", StringComparison.Ordinal))
            {
                V3.PairUri parsed;
                string kind = CheckPairingLink(raw, out parsed);
                if (kind == "v3") return new SmartJoinTarget { Kind = SmartJoinKind.V3Uri, Uri = raw };
                if (kind == "legacy") return new SmartJoinTarget { Kind = SmartJoinKind.Legacy };
                return new SmartJoinTarget { Kind = SmartJoinKind.Invalid };
            }
            int hashIdx = raw.IndexOf('#');
            if (hashIdx >= 0)
            {
                string hostPart = raw.Substring(0, hashIdx).Trim();
                string codePart = raw.Substring(hashIdx + 1).Trim();
                string code = NormalizeShortPairCode(codePart);
                if (code == null || hostPart.Length == 0) return new SmartJoinTarget { Kind = SmartJoinKind.Invalid };
                string hl = hostPart.ToLowerInvariant();
                string baseUrl = (hl.StartsWith("http://", StringComparison.Ordinal) || hl.StartsWith("https://", StringComparison.Ordinal))
                    ? (V3.NormalizeBase(hostPart) ?? hostPart)
                    : (V3.NormalizeBase("https://" + hostPart) ?? ("https://" + hostPart));
                return new SmartJoinTarget { Kind = SmartJoinKind.ShortCode, RelayBase = baseUrl, Code = code };
            }
            if (raw.IndexOf('.') < 0 && raw.IndexOf(':') < 0 && raw.IndexOf('/') < 0)
            {
                string code = NormalizeShortPairCode(raw);
                if (code != null && !string.IsNullOrEmpty(defaultRelay))
                {
                    string baseUrl = V3.NormalizeBase(defaultRelay) ?? defaultRelay;
                    return new SmartJoinTarget { Kind = SmartJoinKind.ShortCode, RelayBase = baseUrl, Code = code };
                }
            }
            if (lower.StartsWith("http://", StringComparison.Ordinal) || lower.StartsWith("https://", StringComparison.Ordinal))
            {
                string norm = V3.NormalizeBase(raw);
                string host = norm == null ? null : V3.HostOf(norm);
                if (norm != null && !string.IsNullOrEmpty(host))
                    return new SmartJoinTarget { Kind = SmartJoinKind.LanHost, LanBase = norm, DisplayName = host };
                return new SmartJoinTarget { Kind = SmartJoinKind.Invalid };
            }
            if (raw.IndexOf(' ') < 0 && raw.IndexOf('/') < 0)
            {
                string withPort = raw.IndexOf(':') >= 0 ? ("http://" + raw) : ("http://" + raw + ":" + DefaultHostPort);
                string norm = V3.NormalizeBase(withPort);
                string host = norm == null ? null : V3.HostOf(norm);
                if (norm != null && !string.IsNullOrEmpty(host))
                    return new SmartJoinTarget { Kind = SmartJoinKind.LanHost, LanBase = norm, DisplayName = host };
            }
            return new SmartJoinTarget { Kind = SmartJoinKind.Invalid };
        }

        /// Resolves an 8-char short pairing code against a relay (official or self-hosted).
        public bool ResolvePairCode(string relayBase, string code, out string pairUri, out string err)
        {
            pairUri = null;
            err = null;
            string normBase = V3.NormalizeBase(relayBase);
            if (normBase == null) { err = "中继地址格式不正确"; return false; }
            try
            {
                var r = V3Http.Send("GET", normBase + "/api/pair/code/" + code, null, null, 10000);
                if (r.Status == 429) { err = "尝试过于频繁，请 1 分钟后再试"; return false; }
                string uri = r.Status == 200 ? V3.StrOf(r.Json, "pair_uri") : null;
                if (string.IsNullOrEmpty(uri)) { err = "短码无效或已过期，请在邀请设备上确认 8 位短码"; return false; }
                pairUri = uri;
                return true;
            }
            catch (Exception e)
            {
                err = "无法连接到 " + (V3.HostOf(normBase) ?? normBase) + "：" + e.Message;
                return false;
            }
        }

        /// Starts pairing (the caller MUST have shown the §8.2 confirmation). The
        /// SAS appears in JoinerSas; done(ok, message) fires on a background thread.
        public void JoinUri(V3.PairUri u, Action<bool, string> done)
        {
            StartJoin(() =>
            {
                var j = new V3Joiner(DeviceName, "windows", "invite", u.InviteToken);
                byte[] slot = V3.SlotToken(u.InviteToken);
                if (u.Via == "relay")
                {
                    protocolMismatch = false;
                    if (!RefreshRelayHealth(u.Relay)) { j.FailureDetail = protocolMismatch ? "中继版本不是 v3" : "无法连接中继"; return new KeyValuePair<V3Joiner, V3Joiner.Transport>(j, null); }
                    return new KeyValuePair<V3Joiner, V3Joiner.Transport>(j, new V3Joiner.Transport { PairBase = u.Relay + "/r/" + u.Room + "/api/pair/" + V3.B64u(u.Sid), SlotToken = slot });
                }
                return new KeyValuePair<V3Joiner, V3Joiner.Transport>(j, new V3Joiner.Transport { PairBase = u.Hub + "/api/pair/" + V3.B64u(u.Sid), SlotToken = slot });
            }, done);
        }

        /// lan mode: the user picked / typed the owner's LAN address (no secret, SAS only).
        public void JoinLanHost(string baseUrl, Action<bool, string> done)
        {
            string b = V3.NormalizeBase(baseUrl);
            if (b == null) { if (done != null) done(false, "地址格式不正确，例如 http://192.168.1.20:8766"); return; }
            StartJoin(() => new KeyValuePair<V3Joiner, V3Joiner.Transport>(new V3Joiner(DeviceName, "windows", "lan", null), new V3Joiner.Transport { PairBase = b + "/api/pair" }), done);
        }

        void StartJoin(Func<KeyValuePair<V3Joiner, V3Joiner.Transport>> make, Action<bool, string> done)
        {
            CancelJoin();
            joinCancelled = false;
            JoinerSas = null;
            JoinStatus = "正在连接…";
            Notify();
            var t = new Thread(() =>
            {
                var jt = make();
                using (var j = jt.Key)
                {
                    if (jt.Value == null) { FinishJoin(false, "配对失败：" + j.FailureDetail, done); return; }
                    string sas;
                    var o = j.Begin(jt.Value, out sas);
                    if (o != V3Joiner.Outcome.Ok) { FinishJoin(false, JoinMessage(o, j.FailureDetail), done); return; }
                    JoinerSas = sas;
                    JoinStatus = "请在主机上输入校验码 " + V3.FormatSas(sas);
                    Notify();
                    V3.Grant grant;
                    var w = j.Wait(() => joinCancelled, out grant);
                    if (joinCancelled) return;
                    if (w == V3Joiner.Outcome.Granted) { Adopt(grant); FinishJoin(true, "已加入同步组", done); }
                    else FinishJoin(false, JoinMessage(w, j.FailureDetail), done);
                }
            }) { IsBackground = true, Name = "PolaClipV3Join" };
            joinThread = t;
            t.Start();
        }

        void FinishJoin(bool ok, string msg, Action<bool, string> done)
        {
            JoinerSas = null;
            JoinStatus = ok ? null : msg;
            Message(msg);
            if (done != null) try { done(ok, msg); } catch (Exception) { }
        }

        public void CancelJoin()
        {
            joinCancelled = true;
            JoinerSas = null;
            JoinStatus = null;
        }

        public static string JoinMessage(V3Joiner.Outcome o, string detail)
        {
            switch (o)
            {
                case V3Joiner.Outcome.Granted: return "已加入同步组";
                case V3Joiner.Outcome.Denied: return "配对被拒绝，或校验码连续 3 次不一致";
                case V3Joiner.Outcome.Expired: return "配对已超时，请在主机上重新打开「添加设备」";
                case V3Joiner.Outcome.Quota: return "尝试次数已用完，请在电脑上重新打开添加窗口（局域网配对也可改用扫码）";
                case V3Joiner.Outcome.NotFound: return "配对窗口未打开或已关闭";
                default: return "配对失败：" + detail;
            }
        }

        /// Writes the grant to secure storage and connects (§7.4: grant relay wins).
        public void Adopt(V3.Grant grant)
        {
            var g = new V3GroupState
            {
                RoomId = grant.RoomId, DeviceId = grant.DeviceId, DeviceSecret = grant.DeviceSecret, GroupSecret = grant.GroupSecret,
                Epoch = grant.KeyEpoch, RosterRev = grant.RosterRev, Roster = grant.Roster, OwnerDeviceId = grant.OwnerDeviceId,
                Relay = grant.Relay, Hub = grant.Hub
            };
            ReplaceGroup(g);
        }

        // ------------------------------------------------------------------ member leave / owner dissolve (§6.2, §6.6)

        public void LeaveSyncGroup() { ThreadPool.QueueUserWorkItem(_ => LeaveGroup()); }

        public void LeaveGroup()
        {
            var g = Group;
            if (g == null) { WipeGroup(null); return; }
            if (g.IsOwner) { WipeGroup("已解散此组，本机组数据已删除"); return; }
            var ep = ControlEndpoint(g);
            if (ep != null)
            {
                var env = new V3.Envelope
                {
                    RoomId = g.RoomId, KeyEpoch = g.Epoch, SenderDeviceId = g.DeviceId, InstanceId = instanceId,
                    Ts = clock.Now(), MetaKind = "text", Ephemeral = true, TtlSeconds = 60,
                    TargetDeviceId = g.OwnerDeviceId
                };
                lock (gate) env.Seq = ++seq;
                string proof = V3.LeaveProof(g.DeviceKeys().Wrap, g.RoomId, g.DeviceId, g.Epoch);
                byte[] payload = V3.Utf8("{\"v\":3,\"device_id\":" + V3.JsonString(g.DeviceId) +
                    ",\"epoch\":" + V3.Dec(g.Epoch) + ",\"proof\":" + V3.JsonString(proof) + "}");
                env.Seal(g.GroupKeys().Content, V3.Random(12), V3.BuildInner("leave", null, payload, 0));
                var result = PostControlEnvelope(env, ep);
                if (result.Code != PinSendOutcome.Kind.Sent && g.Relay.Length > 0 && !g.RelayClosed)
                    PostControlEnvelope(env, HubEndpoint(g));
                try { ep.Call("POST", "devices/leave", V3.Utf8("{}"), false); } catch (Exception) { }
            }
            WipeGroup("已退出同步并清除配对");
        }

        // ------------------------------------------------------------------ network helpers

        public static string DetectTailscaleIp()
        {
            foreach (var ip in LocalIPv4())
            {
                var p = ip.GetAddressBytes();
                if (p[0] == 100 && p[1] >= 64 && p[1] <= 127) return ip.ToString();
            }
            return null;
        }

        public static string DetectLanIp()
        {
            foreach (var ip in LocalIPv4())
            {
                string s = ip.ToString();
                if (V3.LanHostOK(s) && !s.StartsWith("100.", StringComparison.Ordinal) && !s.StartsWith("169.254.", StringComparison.Ordinal)) return s;
            }
            return null;
        }

        static List<IPAddress> LocalIPv4()
        {
            var o = new List<IPAddress>();
            try
            {
                foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                        if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address)) o.Add(ua.Address);
                }
            }
            catch (Exception) { }
            return o;
        }

        // ------------------------------------------------------------------ test hooks

        /// Tests: override the LAN URL advertised in grants / lan_hint (loopback).
        public void TestSetLanListenUrl(string url) { LanListenUrl = url; }
        public int TestHubPort { get { var h = hub; return h == null ? 0 : h.BoundPort; } }
        public int TestHubConnections { get { var h = hub; return h == null ? 0 : h.ActiveConnections; } }
        /// Tests: forget the cached /api/health limits (simulates an expired cache, §4.7).
        public void TestClearRelayLimits() { Limits = null; }
        public V3PairBox TestPairBox { get { return pairBox; } }
        /// Tests: install a group state directly (mailbox / rotate paths, Fable #8).
        public void TestSetGroup(V3GroupState g) { lock (gate) group = g; }
        /// Tests: inject the owner hub (kick / rotate ordering, Fable #9).
        public void TestSetHub(LocalWindowsHub h) { hub = h; }
        public LocalWindowsHub TestHub { get { return hub; } }
        /// Tests: rotate synchronously (persist-before-success, Fable #8/#9).
        public bool TestRotate(string id, bool left) { return Rotate(id, left); }
        /// Tests: exercise SSE ready/clip catch-up cursor & freshness paths directly.
        public bool TestHandleStreamEvent(string eventType, string dataJson, bool viaRelay)
        {
            return HandleStreamEvent(new V3SseEvent { Type = eventType, Data = dataJson }, null, viaRelay);
        }
        /// Tests: simulate a server-side 401 stale_ts notice for ready.server_ts auto-clear verification.
        public void TestSetServerClockSkewNotice(string notice)
        {
            lock (gate)
            {
                clockSkewSenderId = null;
                ClockSkewNotice = notice;
            }
        }
        /// Tests: inspect whether an SSE catch-up cursor is currently active.
        public bool TestHasCatchUpCursor
        {
            get { lock (gate) return catchUpBoot != null && catchUpSeq >= 0; }
        }
        /// Tests: drive an SSE event through the real handler.
        public bool TestHandleStreamEvent(V3SseEvent ev, V3Endpoint ep, bool viaRelay) { return HandleStreamEvent(ev, ep, viaRelay); }
        /// Tests: the PinSync engine (§18 message flow).
        public PinSyncEngine TestPinSync { get { return pinSync; } }
        /// Tests: deliver an authenticated pin frame to the engine.
        public void TestHandlePin(string sender, string instance, byte[] body) { HandlePin(sender, instance, body); }
        /// Tests: run the receive pipeline against one envelope body.
        public void TestReceive(byte[] body, SyncTransportMode via) { Receive(body, via); }
    }

    /// Deterministic JSON writer for MiniJson values (re-serializes relay-forwarded pair bodies).
    static class MiniJsonWriter
    {
        public static string Write(object v)
        {
            if (v == null) return "null";
            if (v is string) return V3.JsonString((string)v);
            if (v is bool) return (bool)v ? "true" : "false";
            if (v is long) return ((long)v).ToString(CultureInfo.InvariantCulture);
            if (v is double) return ((double)v).ToString("R", CultureInfo.InvariantCulture);
            var d = v as Dictionary<string, object>;
            if (d != null) return "{" + string.Join(",", d.Select(kv => V3.JsonString(kv.Key) + ":" + Write(kv.Value)).ToArray()) + "}";
            var a = v as List<object>;
            if (a != null) return "[" + string.Join(",", a.Select(Write).ToArray()) + "]";
            return "null";
        }
    }

    // ====================================================================== LAN server (§9.5, §10.3)

    /// PolaClip Protocol v3 LAN server on a raw TcpListener (zero deps).
    /// - OwnerHub: the single owner's LAN hub — per-device lan_auth_key HMAC auth,
    ///   owner-sig verification, SSE, in-memory history, mailbox, windowed pairing
    ///   (lan + invite with slot token), plus the grp-signed direct inbox.
    /// - Inbox: a member's direct LAN inbox — only /api/health, /api/lan/hello and
    ///   a grp-signed POST /api/clip.
    /// No web page, no ?token=, no Bearer / X-Token, no plaintext clip path, no PIN,
    /// no /api/pair/exchange.
    sealed class LocalWindowsHub
    {
        public enum Mode { OwnerHub, Inbox }

        public sealed class Context
        {
            public string RoomId, SelfDeviceId, OwnerDeviceId;
            public uint Epoch;
            public ulong RosterRev;
            public byte[] GroupMac;
            public HashSet<string> RosterIds = new HashSet<string>();
            /// owner hub: device_id → lan_auth_key of every non-revoked member.
            public Dictionary<string, byte[]> LanKeys = new Dictionary<string, byte[]>();
            public byte[] OwnerAuthLan;
            public HashSet<string> Revoked = new HashSet<string>();
            public Dictionary<string, string> Rekey = new Dictionary<string, string>();
            public Dictionary<string, string> Roster = new Dictionary<string, string>();
        }

        public sealed class DeviceView
        {
            public string DeviceId = "", Role = "member", ConnectedAt = "", LanHint = "";
            public bool Online;
            public string Json()
            {
                return "{\"device_id\":" + V3.JsonString(DeviceId) + ",\"role\":" + V3.JsonString(Role) + ",\"online\":" + (Online ? "true" : "false") +
                       ",\"connected_at\":" + V3.JsonString(ConnectedAt) + ",\"lan_hint\":" + V3.JsonString(LanHint) + "}";
            }
        }

        sealed class Sub
        {
            public TcpClient Client;
            public Stream Stream;
            public string DeviceId, LanHint, ConnectedAt;
            public readonly FrameQueue Queue = new FrameQueue(512, 48L * 1024 * 1024);
        }

        sealed class Entry { public string Id; public long N; public DateTime At; public string Sender; public byte[] Full; }

        sealed class Request
        {
            public string Method, Path, RawQuery;
            public Dictionary<string, string> Headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            public byte[] Body = new byte[0];
            public string H(string k) { string v; return Headers.TryGetValue(k, out v) ? v : null; }
            public Dictionary<string, string> Query
            {
                get
                {
                    var q = new Dictionary<string, string>(StringComparer.Ordinal);
                    if (string.IsNullOrEmpty(RawQuery)) return q;
                    foreach (var kv in RawQuery.Split('&'))
                    {
                        int eq = kv.IndexOf('=');
                        string k = eq >= 0 ? kv.Substring(0, eq) : kv, v = eq >= 0 ? kv.Substring(eq + 1) : "";
                        try { q[Uri.UnescapeDataString(k)] = Uri.UnescapeDataString(v); }   // '+' stays '+'
                        catch (Exception) { }
                    }
                    return q;
                }
            }
        }

        public const int MaxConnections = 64;
        public const int MaxHistory = 24;
        const double HistoryWindowSec = 600;
        const int HeaderReadTimeoutMs = 10000;
        const int BodyReadTimeoutMs = 60000;
        public const int MaxPortFallbackAttempts = 8;
        /// Listen address (tests may restrict to loopback to avoid OS firewall prompts).
        public static IPAddress BindAddress = IPAddress.Any;

        public readonly Mode HubMode;
        readonly int preferredPort;
        readonly object gate = new object();
        readonly V3PairBox pairBox;
        readonly string bootId = V3.B64u(V3.Random(6));
        readonly string instanceId = V3.B64u(V3.Random(8));
        readonly List<Entry> history = new List<Entry>();
        readonly List<Sub> subs = new List<Sub>();
        readonly Dictionary<string, Dictionary<string, DateTime>> nonces = new Dictionary<string, Dictionary<string, DateTime>>();
        Context ctx;
        long nextN;
        TcpListener listener;
        volatile bool running;
        int boundPort;
        int activeConnections;

        /// A clip for this device. grp: arrived via the direct inbox. Return true when
        /// it decrypted and passed §4.6 (the inbox answers 200 / 400).
        public Func<byte[], bool, bool> OnClip;
        /// owner hub: a member left (§6.6) → the owner rotates the epoch.
        public Action<string> OnLeave;
        public Action<List<DeviceView>> OnDevicesChanged;

        public LocalWindowsHub(Mode mode, int port, Context context, V3PairBox pairs)
        {
            HubMode = mode;
            preferredPort = port;
            ctx = context;
            pairBox = mode == Mode.OwnerHub ? pairs : null;
        }

        public bool IsRunning { get { return running; } }
        public int BoundPort { get { return boundPort; } }
        /// Live TCP connections (SSE subscribers included); released exactly once on kick / disconnect.
        public int ActiveConnections { get { return Thread.VolatileRead(ref activeConnections); } }

        public bool Start()
        {
            for (int i = 0; i <= MaxPortFallbackAttempts; i++)
            {
                int p = preferredPort == 0 ? 0 : preferredPort + i;
                try
                {
                    var l = new TcpListener(BindAddress, p);
                    l.Start();
                    listener = l;
                    boundPort = ((IPEndPoint)l.LocalEndpoint).Port;
                    running = true;
                    new Thread(AcceptLoop) { IsBackground = true, Name = "PolaClipV3HubAccept" }.Start();
                    new Thread(PingLoop) { IsBackground = true, Name = "PolaClipV3HubPing" }.Start();
                    return true;
                }
                catch (SocketException) { if (preferredPort == 0) return false; }
            }
            return false;
        }

        public void Stop()
        {
            running = false;
            try { if (listener != null) listener.Stop(); } catch (Exception) { }
            List<Sub> snap;
            lock (gate) { snap = new List<Sub>(subs); subs.Clear(); }
            foreach (var s in snap) { s.Queue.Close(); try { s.Client.Close(); } catch (Exception) { } }
        }

        /// Test seam (Fable #9): observes hub operation order — "revoke", "update", "mailbox".
        public Action<string> OpTrace = delegate { };
        void Trace(string op) { var t = OpTrace; if (t != null) try { t(op); } catch (Exception) { } }

        /// New keys / roster / epoch. Clears history from older epochs; drops streams of removed devices.
        public void Update(Context c)
        {
            Trace("update");
            List<Sub> drop = new List<Sub>();
            lock (gate)
            {
                if (c.Epoch != ctx.Epoch) history.Clear();
                ctx = c;
                foreach (var s in subs) if (!c.LanKeys.ContainsKey(s.DeviceId)) drop.Add(s);
                foreach (var s in drop) subs.Remove(s);
            }
            foreach (var s in drop) { s.Queue.Close(); try { s.Client.Close(); } catch (Exception) { } }
        }

        /// owner: kick / leave → event: revoked to that device's streams (§6.4-6), then close.
        public void Revoke(string deviceId, string reason)
        {
            Trace("revoke");
            List<Sub> hit = new List<Sub>();
            lock (gate)
            {
                foreach (var s in subs) if (s.DeviceId == deviceId) hit.Add(s);
                foreach (var s in hit) subs.Remove(s);
            }
            byte[] f = Frame("revoked", "{\"reason\":\"" + reason + "\",\"device_id\":\"" + deviceId + "\"}");
            foreach (var s in hit) { s.Queue.Enqueue(f); s.Queue.CloseAfterDrain(); }
            BroadcastDevices(deviceId);
        }

        /// owner: an envelope this PC sent (or received from the relay) to the hub's
        /// LAN subscribers, plus history when shared.
        public void Publish(V3.Envelope e, string sender)
        {
            lock (gate) StoreLocked(e, sender, null);
            Trace("publish");
        }

        /// owner: tells subscribed members to fetch /api/mailbox.
        public void NotifyMailbox(List<string> deviceIds, uint epoch, ulong rosterRev)
        {
            Trace("mailbox");
            byte[] f = Frame("mailbox", "{\"key_epoch\":" + epoch + ",\"roster_rev\":" + rosterRev + "}");
            List<Sub> snapshot;
            // Fable #10: filter under the lock into a thread-safe snapshot, then
            // enqueue WITHOUT the gate — FrameQueue is internally synchronized,
            // so a concurrent Revoke / Update / Stop can never corrupt iteration.
            lock (gate) snapshot = subs.Where(s => deviceIds.Contains(s.DeviceId)).ToList();
            var dropped = new List<Sub>();
            foreach (var s in snapshot) if (!s.Queue.Enqueue(f)) dropped.Add(s);
            if (dropped.Count > 0)
            {
                lock (gate) foreach (var s in dropped) subs.Remove(s);
                foreach (var s in dropped) try { s.Client.Close(); } catch (Exception) { }
            }
        }

        public List<DeviceView> Devices() { lock (gate) return DeviceListLocked(); }

        // —— connections ——

        void AcceptLoop()
        {
            while (running)
            {
                TcpClient c;
                try
                {
                    // poll instead of a blocking Accept(): Stop() can then always close the socket promptly
                    if (!listener.Server.Poll(200000, SelectMode.SelectRead)) continue;
                    if (!running) break;
                    c = listener.AcceptTcpClient();
                }
                catch (Exception) { if (!running) break; Thread.Sleep(50); continue; }
                if (Interlocked.Increment(ref activeConnections) > MaxConnections)
                {
                    Interlocked.Decrement(ref activeConnections);
                    try { WriteResp(c.GetStream(), 503, V3.Utf8("{\"error\":\"busy\"}"), null); c.Close(); } catch (Exception) { }
                    continue;
                }
                var client = c;
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    try { Handle(client); }
                    catch (Exception) { }
                    finally
                    {
                        try { client.Close(); } catch (Exception) { }
                        Interlocked.Decrement(ref activeConnections);
                    }
                });
            }
        }

        void PingLoop()
        {
            byte[] ping = V3.Utf8(": ping\n\n");
            while (running)
            {
                for (int i = 0; i < 100 && running; i++) Thread.Sleep(200);
                if (!running) break;
                lock (gate) foreach (var s in subs.ToList()) Enqueue(s, ping);
            }
        }

        void Handle(TcpClient client)
        {
            client.ReceiveTimeout = HeaderReadTimeoutMs;
            client.SendTimeout = 15000;
            var stream = client.GetStream();
            var req = ReadRequest(stream, client);
            if (req == null) return;
            Route(client, stream, req);
        }

        /// Reads one request: headers ≤ 64 KiB within a 10 s TOTAL deadline,
        /// §5.2 steps 1–4 and DNS-rebinding checks before any body byte, then
        /// the body (≤ 16 MiB, 60 s) (Fable #2).
        Request ReadRequest(NetworkStream stream, TcpClient client)
        {
            var buf = new MemoryStream();
            var one = new byte[4096];
            int hdrEnd = -1;
            DateTime hdrDeadline = DateTime.UtcNow.AddMilliseconds(HeaderReadTimeoutMs);
            while (hdrEnd < 0)
            {
                if (DateTime.UtcNow > hdrDeadline) { WriteResp(stream, 408, V3.Utf8("{\"error\":\"timeout\"}"), null); return null; }
                int n;
                try { n = stream.Read(one, 0, one.Length); } catch (IOException) { return null; }
                if (n <= 0) return null;
                buf.Write(one, 0, n);
                hdrEnd = IndexOf(buf.GetBuffer(), (int)buf.Length, new byte[] { 13, 10, 13, 10 });
                if (hdrEnd < 0 && buf.Length > 64 * 1024) { WriteResp(stream, 431, V3.Utf8("{\"error\":\"headers\"}"), null); return null; }
            }
            byte[] all = buf.ToArray();
            string head = Encoding.UTF8.GetString(all, 0, hdrEnd);
            string[] lines = head.Split(new[] { "\r\n" }, StringSplitOptions.None);
            string[] parts = lines[0].Split(' ');
            if (parts.Length < 2) return null;
            var req = new Request { Method = parts[0] };
            string target = parts[1];
            int qi = target.IndexOf('?');
            req.Path = qi >= 0 ? target.Substring(0, qi) : target;
            req.RawQuery = qi >= 0 ? target.Substring(qi + 1) : "";
            for (int i = 1; i < lines.Length; i++)
            {
                int c = lines[i].IndexOf(':');
                if (c > 0) req.Headers[lines[i].Substring(0, c).Trim()] = lines[i].Substring(c + 1).Trim();
            }
            int bodyLimit = req.Path == "/api/clip" && req.Method == "POST" ? V3.MaxBody :
                req.Path == "/api/health" || req.Path == "/api/lan/hello" || req.Path == "/" ? 0 : 8 * 1024;
            int cl = 0;
            string rawCl = req.H("Content-Length");
            if (rawCl != null)
            {
                long n;
                string t = rawCl.Trim();
                if (t.Length == 0 || t.Length > 19 || !t.All(ch => ch >= '0' && ch <= '9') || !long.TryParse(t, NumberStyles.None, CultureInfo.InvariantCulture, out n))
                { WriteResp(stream, 400, V3.Utf8("{\"error\":\"bad_request\"}"), null); return null; }
                if (n > bodyLimit) { WriteResp(stream, 413, V3.Utf8("{\"error\":\"too_large\"}"), null); return null; }
                cl = (int)n;
            }
            string early = Preflight(req);
            if (early != null)
            {
                int st = int.Parse(early.Substring(0, 3), CultureInfo.InvariantCulture);
                WriteResp(stream, st, V3.Utf8(early.Substring(4)), null);
                return null;
            }
            // Fable #2 / §5.2 steps 1–4: validate headers, timestamp, nonce
            // uniqueness and the device BEFORE consuming a single body byte —
            // an unknown / revoked / stale request must never get its body read.
            if (!PreflightAuth(stream, req)) return null;
            int start = hdrEnd + 4;
            var body = new MemoryStream();
            body.Write(all, start, all.Length - start);
            client.ReceiveTimeout = BodyReadTimeoutMs;
            DateTime deadline = DateTime.UtcNow.AddMilliseconds(BodyReadTimeoutMs);
            while (body.Length < cl)
            {
                if (DateTime.UtcNow > deadline) return null;
                int n;
                try { n = stream.Read(one, 0, (int)Math.Min(one.Length, cl - body.Length)); } catch (IOException) { return null; }
                if (n <= 0) return null;
                body.Write(one, 0, n);
            }
            byte[] b = body.ToArray();
            req.Body = b.Length == cl ? b : V3.Slice(b, 0, cl);
            return req;
        }

        static int IndexOf(byte[] hay, int len, byte[] needle)
        {
            for (int i = 0; i + needle.Length <= len; i++)
            {
                bool ok = true;
                for (int j = 0; j < needle.Length; j++) if (hay[i + j] != needle[j]) { ok = false; break; }
                if (ok) return i;
            }
            return -1;
        }

        /// §7.1 anti-DNS-rebinding: Host must be an IP literal / localhost / *.local.
        public static bool IsAllowedHost(string header)
        {
            if (string.IsNullOrEmpty(header)) return false;
            string h = header.ToLowerInvariant();
            if (h.StartsWith("[", StringComparison.Ordinal))
            {
                int end = h.IndexOf(']');
                IPAddress a6;
                return end > 0 && IPAddress.TryParse(h.Substring(1, end - 1), out a6) && a6.AddressFamily == AddressFamily.InterNetworkV6 &&
                       (end == h.Length - 1 || PortOK(h.Substring(end + 1)));
            }
            int colon = h.LastIndexOf(':');
            if (colon >= 0)
            {
                if (!PortOK(h.Substring(colon))) return false;
                h = h.Substring(0, colon);
            }
            if (h == "localhost" || (h.EndsWith(".local", StringComparison.Ordinal) && h.Length > 6)) return true;
            string[] p = h.Split('.');
            if (p.Length != 4) return false;
            foreach (var x in p)
            {
                int v;
                if (x.Length == 0 || x.Length > 3 || !int.TryParse(x, NumberStyles.None, CultureInfo.InvariantCulture, out v) || v > 255) return false;
            }
            return true;
        }

        static bool PortOK(string colonPort)
        {
            int port;
            return colonPort.Length > 1 && colonPort[0] == ':' && int.TryParse(colonPort.Substring(1), NumberStyles.None, CultureInfo.InvariantCulture, out port) && port > 0 && port <= 65535;
        }

        /// "NNN {json}" or null.
        string Preflight(Request r)
        {
            if (!IsAllowedHost(r.H("Host"))) return "421 {\"error\":\"misdirected\"}";
            if (r.H("Origin") != null) return "403 {\"error\":\"origin\"}";
            if (r.Method == "POST")
            {
                string ct = (r.H("Content-Type") ?? "").Split(';')[0].Trim().ToLowerInvariant();
                if (ct != "application/json")
                {
                    if (r.Path == "/api/clip" && (ct == "text/plain" || ct.StartsWith("image/", StringComparison.Ordinal))) return "422 {\"error\":\"e2ee_required\"}";
                    return "415 {\"error\":\"unsupported_media_type\"}";
                }
            }
            return null;
        }

        /// §5.2 steps 1–4 at the header stage (Fable #2): required headers +
        /// X-Pola-Ver, timestamp freshness, nonce uniqueness (CHECKED but not
        /// stored — the nonce is committed only after the body authenticates in
        /// Auth) and device existence / revocation.  Runs before a single body
        /// byte is consumed so unknown / revoked / stale requests never get
        /// their body read.  Returns false once an error response was written.
        /// Unauthenticated routes (health, lan/hello, pair) are skipped — they
        /// carry no device signature by design.
        bool PreflightAuth(NetworkStream stream, Request r)
        {
            // Keep the retired root route deliberately anonymous so it reaches
            // the route gate and returns D7's 404 instead of an auth 401.
            if (r.Method == "GET" && (r.Path == "/" || r.Path == "/api/health" || r.Path == "/api/lan/hello")) return true;
            // An inbox exposes only health, LAN hello, and grp-signed clip
            // ingestion. Let other paths reach the common 404 gate; accepting
            // their headers here would not make an unsupported route live.
            if (HubMode != Mode.OwnerHub && !(r.Method == "POST" && r.Path == "/api/clip")) return true;
            if (r.Path.StartsWith("/api/pair/", StringComparison.Ordinal)) return true;
            string dev = r.H("X-Pola-Device"), tsS = r.H("X-Pola-Ts"), nonce = r.H("X-Pola-Nonce");
            long ts;
            if (r.H("X-Pola-Ver") != "3" || !V3.IsHex32(dev) || tsS == null ||
                !long.TryParse(tsS, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out ts) ||
                V3.Dec(ts) != tsS || V3.B64uDecode(nonce, 16) == null || V3.B64uDecode(r.H("X-Pola-Sig"), 32) == null)
            {
                Json(stream, 401, "{\"error\":\"auth\"}");
                return false;
            }
            long now = V3Clock.UnixNow();
            if (!V3.SkewOK(ts, now))
            {
                var extra = new Dictionary<string, string> { { "X-Pola-Server-Ts", V3.Dec(now) } };
                WriteResp(stream, 401, V3.Utf8("{\"error\":\"stale_ts\"}"), extra);
                return false;
            }
            bool grp = r.H("X-Pola-Auth") == "grp";
            byte[] key;
            bool revoked;
            lock (gate) key = AuthKeyLocked(dev, grp, r.Path == "/api/clip", out revoked);
            if (revoked) { Json(stream, 403, "{\"error\":\"revoked\"}"); return false; }
            if (key == null) { Json(stream, 401, "{\"error\":\"auth\"}"); return false; }
            string scope = (grp ? "g:" : "d:") + dev;
            DateTime nowD = DateTime.UtcNow;
            lock (gate)
            {
                Dictionary<string, DateTime> seen;
                if (nonces.TryGetValue(scope, out seen))
                {
                    foreach (var k in seen.Where(x => x.Value <= nowD).Select(x => x.Key).ToList()) seen.Remove(k);
                    if (seen.ContainsKey(nonce)) { Json(stream, 401, "{\"error\":\"auth\"}"); return false; }
                }
            }
            return true;
        }

        // —— routing ——

        void Route(TcpClient client, NetworkStream s, Request r)
        {
            Context c;
            lock (gate) c = ctx;
            if (r.Method == "GET" && r.Path == "/api/health")
            {
                string body = "{\"ok\":true,\"service\":\"polaclip-hub\",\"protocol\":3,\"ts\":" + V3Clock.UnixNow() + ",\"role\":\"" + (HubMode == Mode.OwnerHub ? "hub" : "inbox") +
                              "\",\"limits\":{\"max_text_bytes\":" + V3.MaxRawBytes + ",\"max_image_bytes\":" + V3.MaxRawBytes +
                              ",\"max_devices_per_room\":0,\"max_clips_per_min\":0,\"max_bytes_per_day\":0,\"history_ttl_seconds\":600}}";
                WriteResp(s, 200, V3.Utf8(body), null);
                return;
            }
            if (r.Method == "GET" && r.Path == "/api/lan/hello")
            {
                string n;
                if (!r.Query.TryGetValue("n", out n) || V3.B64uDecode(n, 16) == null) { Json(s, 400, "{\"error\":\"bad_request\"}"); return; }
                Json(s, 200, "{\"proof\":\"" + V3.LanHelloProof(c.GroupMac, c.RoomId, c.SelfDeviceId, n) + "\"}");
                return;
            }
            if (r.Method == "POST" && r.Path == "/api/clip") { HandleClip(s, r); return; }
            if (HubMode != Mode.OwnerHub) { Json(s, 404, "{\"error\":\"not_found\"}"); return; }
            if (r.Path.StartsWith("/api/pair/", StringComparison.Ordinal)) { HandlePair(s, r); return; }
            string dev;
            switch (r.Method + " " + r.Path)
            {
                case "GET /api/devices":
                    if (Auth(s, r, false, false) == null) return;
                    lock (gate) Json(s, 200, "[" + string.Join(",", DeviceListLocked().Select(d => d.Json()).ToArray()) + "]");
                    return;
                case "GET /api/events":
                    dev = Auth(s, r, false, false);
                    if (dev == null) return;
                    OpenSse(client, s, r, dev);
                    return;
                case "GET /api/mailbox":
                    dev = Auth(s, r, false, false);
                    if (dev == null) return;
                    {
                        var msgs = new List<string>();
                        string m;
                        if (c.Rekey.TryGetValue(dev, out m)) msgs.Add(m);
                        if (c.Roster.TryGetValue(dev, out m)) msgs.Add(m);
                        Json(s, 200, "{\"messages\":[" + string.Join(",", msgs.ToArray()) + "],\"epoch\":" + c.Epoch + ",\"roster_rev\":" + c.RosterRev + "}");
                    }
                    return;
                case "POST /api/devices/leave":
                    dev = Auth(s, r, false, false);
                    if (dev == null) return;
                    if (dev == c.OwnerDeviceId) { Json(s, 409, "{\"error\":\"owner_cannot_leave\"}"); return; }
                    lock (gate) { ctx.LanKeys.Remove(dev); ctx.Revoked.Add(dev); }
                    Json(s, 200, "{\"left\":true}");
                    Revoke(dev, "left");
                    if (OnLeave != null) OnLeave(dev);
                    return;
                case "POST /api/devices/kick":
                case "POST /api/epoch":
                case "POST /api/mailbox":
                    // the single owner is this PC: owner operations run in-process (§6.2)
                    if (Auth(s, r, true, false) == null) return;
                    Json(s, 409, "{\"error\":\"conflict\"}");
                    return;
                case "GET /api/clip":
                    if (Auth(s, r, false, false) == null) return;
                    lock (gate)
                    {
                        PruneLocked();
                        if (history.Count > 0) WriteResp(s, 200, history[history.Count - 1].Full, null);
                        else WriteResp(s, 204, null, null);
                    }
                    return;
                case "GET /api/history":
                    if (Auth(s, r, false, false) == null) return;
                    lock (gate)
                    {
                        PruneLocked();
                        var items = history.AsEnumerable().Reverse().Select(h => Encoding.UTF8.GetString(h.Full)).ToArray();
                        Json(s, 200, "{\"items\":[" + string.Join(",", items) + "],\"epoch\":" + ctx.Epoch + "}");
                    }
                    return;
            }
            string[] p = r.Path.Split('/');   // "", "api", "history", id, "raw"
            if (r.Method == "GET" && p.Length == 5 && p[1] == "api" && p[2] == "history" && p[4] == "raw")
            {
                if (Auth(s, r, false, false) == null) return;
                lock (gate)
                {
                    PruneLocked();
                    var h = history.FirstOrDefault(x => x.Id == p[3]);
                    if (h != null) { WriteResp(s, 200, h.Full, null); return; }   // Content-Type fixed: application/json (L12)
                }
            }
            Json(s, 404, "{\"error\":\"not_found\"}");
        }

        byte[] AuthKeyLocked(string dev, bool grp, bool allowGrp, out bool revoked)
        {
            revoked = ctx != null && ctx.Revoked.Contains(dev);
            if (ctx == null || revoked) return null;
            if (grp) return allowGrp && ctx.RosterIds.Contains(dev) ? ctx.GroupMac : null;
            byte[] key;
            return HubMode == Mode.OwnerHub && ctx.LanKeys.TryGetValue(dev, out key) ? key : null;
        }

        /// §5.2 verification. Returns the device id or writes the error.
        string Auth(Stream s, Request r, bool owner, bool allowGrp)
        {
            string dev = r.H("X-Pola-Device"), tsS = r.H("X-Pola-Ts"), nonce = r.H("X-Pola-Nonce");
            byte[] sig = V3.B64uDecode(r.H("X-Pola-Sig"), 32);
            long ts;
            if (r.H("X-Pola-Ver") != "3" || !V3.IsHex32(dev) || tsS == null || !long.TryParse(tsS, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out ts) ||
                V3.Dec(ts) != tsS || V3.B64uDecode(nonce, 16) == null || sig == null)
            { Json(s, 401, "{\"error\":\"auth\"}"); return null; }
            long now = V3Clock.UnixNow();
            if (!V3.SkewOK(ts, now))
            {
                var extra = new Dictionary<string, string> { { "X-Pola-Server-Ts", V3.Dec(now) } };
                WriteResp(s, 401, V3.Utf8("{\"error\":\"stale_ts\"}"), extra);
                return null;
            }
            bool grp = r.H("X-Pola-Auth") == "grp";
            Context c;
            byte[] key;
            bool revoked;
            lock (gate) { c = ctx; key = AuthKeyLocked(dev, grp, allowGrp, out revoked); }
            if (revoked) { Json(s, 403, "{\"error\":\"revoked\"}"); return null; }
            if (key == null) { Json(s, 401, "{\"error\":\"auth\"}"); return null; }
            string scope = (grp ? "g:" : "d:") + dev;
            byte[] canon = V3.Canonical(V3.LabelReq, r.Method, r.Path, r.RawQuery, dev, ts, nonce, r.Body);
            if (!V3.Equal(V3.Hmac(key, canon), sig)) { Json(s, 401, "{\"error\":\"auth\"}"); return null; }
            if (owner)
            {
                byte[] os = V3.B64uDecode(r.H("X-Pola-Owner-Sig"), 32);
                if (dev != c.OwnerDeviceId || c.OwnerAuthLan == null || os == null ||
                    !V3.Equal(V3.Hmac(c.OwnerAuthLan, V3.Canonical(V3.LabelOwner, r.Method, r.Path, r.RawQuery, dev, ts, nonce, r.Body)), os))
                { Json(s, 403, "{\"error\":\"owner_required\"}"); return null; }
            }
            int status = 0;
            lock (gate)
            {
                var currentKey = AuthKeyLocked(dev, grp, allowGrp, out revoked);
                if (revoked) status = 403;
                else if (ctx != c || currentKey != key) status = 401;
                else
                {
                    DateTime nowD = DateTime.UtcNow;
                    Dictionary<string, DateTime> seen;
                    if (!nonces.TryGetValue(scope, out seen))
                        nonces[scope] = seen = new Dictionary<string, DateTime>();
                    foreach (var expired in seen.Where(x => x.Value <= nowD).Select(x => x.Key).ToList()) seen.Remove(expired);
                    if (seen.ContainsKey(nonce)) status = 401;
                    else if (seen.Count >= 4096) status = 429;
                    else seen.Add(nonce, nowD.AddSeconds(120));
                }
            }
            if (status == 403) Json(s, 403, "{\"error\":\"revoked\"}");
            else if (status == 429) Json(s, 429, "{\"error\":\"rate_limited\"}");
            else if (status == 401) Json(s, 401, "{\"error\":\"auth\"}");
            return status == 0 ? dev : null;
        }

        // —— clips (§4.5, §9.5) ——

        void HandleClip(Stream s, Request r)
        {
            bool grp = r.H("X-Pola-Auth") == "grp";
            if (HubMode == Mode.Inbox && !grp) { Json(s, 401, "{\"error\":\"auth\"}"); return; }
            string dev = Auth(s, r, false, true);
            if (dev == null) return;
            const string rejected = "{\"error\":\"rejected\"}";
            V3.Envelope e;
            var st = V3.ParseEnvelopeStrict(r.Body, out e);
            if (st == V3.EnvelopeParse.E2eeRequired) { Json(s, grp ? 400 : 422, grp ? rejected : "{\"error\":\"e2ee_required\"}"); return; }
            if (st == V3.EnvelopeParse.UnknownField) { Json(s, 400, grp ? rejected : "{\"error\":\"unknown_field\"}"); return; }
            if (st != V3.EnvelopeParse.Ok) { Json(s, 400, grp ? rejected : "{\"error\":\"bad_request\"}"); return; }
            Context c;
            lock (gate) c = ctx;
            if (e.RoomId != c.RoomId) { Json(s, 400, grp ? rejected : "{\"error\":\"bad_request\"}"); return; }
            if (e.SenderDeviceId != dev) { Json(s, grp ? 400 : 403, grp ? rejected : "{\"error\":\"sender_mismatch\"}"); return; }
            if (e.KeyEpoch != c.Epoch) { Json(s, grp ? 400 : 409, grp ? rejected : "{\"error\":\"stale_epoch\",\"epoch\":" + c.Epoch + "}"); return; }
            if (grp)
            {
                // direct inbox: local delivery only, never stored or re-broadcast
                bool ok = OnClip != null && OnClip(r.Body, true);
                Json(s, ok ? 200 : 400, ok ? "{\"ok\":true}" : rejected);
                return;
            }
            string id;
            int delivered;
            lock (gate)
            {
                id = bootId + ":" + (++nextN);
                delivered = StoreLocked(e, dev, id);
            }
            if ((e.TargetDeviceId.Length == 0 || e.TargetDeviceId == c.SelfDeviceId) && OnClip != null) OnClip(e.Marshal(), false);
            Json(s, 200, "{\"id\":\"" + id + "\",\"delivered\":" + delivered + "}");
        }

        int StoreLocked(V3.Envelope e, string sender, string id)
        {
            if (id == null) id = bootId + ":" + (++nextN);
            string full = e.Json();
            full = full.Substring(0, full.Length - 1) + ",\"id\":\"" + id + "\",\"created_at\":\"" + DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture) + "\"}";
            byte[] fullB = V3.Utf8(full);
            byte[] f = Frame("clip", fullB);
            int n = 0;
            foreach (var s in subs.ToList())
                if (s.DeviceId != sender && (e.TargetDeviceId.Length == 0 || e.TargetDeviceId == s.DeviceId)) { Enqueue(s, f); n++; }
            if (!e.Ephemeral && e.TargetDeviceId.Length == 0)
            {
                history.Add(new Entry { Id = id, N = nextN, At = DateTime.UtcNow, Sender = sender, Full = fullB });
                PruneLocked();
            }
            return n;
        }

        void PruneLocked()
        {
            DateTime now = DateTime.UtcNow;
            history.RemoveAll(h => (now - h.At).TotalSeconds > HistoryWindowSec);
            while (history.Count > MaxHistory) history.RemoveAt(0);
        }

        // —— SSE (§10.4) ——

        List<DeviceView> DeviceListLocked()
        {
            var online = new Dictionary<string, Sub>();
            foreach (var s in subs) online[s.DeviceId] = s;
            var ids = ctx.LanKeys.Keys.ToList();
            if (!ids.Contains(ctx.OwnerDeviceId)) ids.Add(ctx.OwnerDeviceId);
            ids.Sort(StringComparer.Ordinal);
            var o = new List<DeviceView>();
            foreach (var id in ids)
            {
                if (id == ctx.OwnerDeviceId) { o.Add(new DeviceView { DeviceId = id, Role = "owner", Online = true }); continue; }
                Sub s;
                bool on = online.TryGetValue(id, out s);
                o.Add(new DeviceView { DeviceId = id, Role = "member", Online = on, ConnectedAt = on ? s.ConnectedAt : "", LanHint = on ? s.LanHint : "" });
            }
            return o;
        }

        void BroadcastDevices(string left)
        {
            List<DeviceView> list;
            lock (gate)
            {
                list = DeviceListLocked();
                string body = "{\"devices\":[" + string.Join(",", list.Select(d => d.Json()).ToArray()) + "]" + (left != null ? ",\"left\":\"" + left + "\"" : "") + "}";
                byte[] f = Frame("devices", body);
                foreach (var s in subs.ToList()) Enqueue(s, f);
            }
            var cb = OnDevicesChanged;
            if (cb != null) try { cb(list); } catch (Exception) { }
        }

        void OpenSse(TcpClient client, NetworkStream stream, Request r, string dev)
        {
            var q = r.Query;
            if (q.Keys.Any(k => k != "meta" && k != "since")) { Json(stream, 400, "{\"error\":\"bad_request\"}"); return; }
            string hint = r.H("X-Pola-Lan-Hint") ?? "";
            if (hint.Length > V3.MaxLanHint) { Json(stream, 400, "{\"error\":\"bad_request\"}"); return; }
            var sub = new Sub { Client = client, Stream = stream, DeviceId = dev, LanHint = hint, ConnectedAt = DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture) };
            List<Sub> replaced = new List<Sub>();
            lock (gate)
            {
                foreach (var old in subs) if (old.DeviceId == dev) replaced.Add(old);   // a reconnecting device replaces its stale stream
                foreach (var old in replaced) subs.Remove(old);
                subs.Add(sub);
                PruneLocked();
                string ready = "{\"devices\":[" + string.Join(",", DeviceListLocked().Select(d => d.Json()).ToArray()) + "],\"latest_id\":" +
                               V3.JsonString(history.Count > 0 ? history[history.Count - 1].Id : "") + ",\"epoch\":" + ctx.Epoch + ",\"roster_rev\":" + ctx.RosterRev +
                               ",\"server_ts\":" + V3Clock.UnixNow() + ",\"instance_id\":\"" + instanceId + "\"}";
                sub.Queue.Enqueue(Frame("ready", ready));
                string since;
                if (q.TryGetValue("since", out since) && since.Length > 0)
                {
                    string[] sp = since.Split(':');
                    long after = -1, n;
                    if (sp.Length == 2 && sp[0] == bootId && long.TryParse(sp[1], NumberStyles.None, CultureInfo.InvariantCulture, out n)) after = n;
                    foreach (var h in history) if (h.Sender != dev && h.N > after) sub.Queue.Enqueue(Frame("clip", h.Full));
                }
            }
            foreach (var old in replaced) { old.Queue.Close(); try { old.Client.Close(); } catch (Exception) { } }
            string head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n" +
                          "Date: " + DateTime.UtcNow.ToString("r", CultureInfo.InvariantCulture) + "\r\nConnection: keep-alive\r\n\r\n";
            try
            {
                byte[] hb = Encoding.ASCII.GetBytes(head);
                stream.Write(hb, 0, hb.Length);
                stream.Flush();
                BroadcastDevices(null);
                byte[] f;
                while ((f = sub.Queue.Dequeue()) != null)
                {
                    stream.Write(f, 0, f.Length);
                    stream.Flush();
                }
            }
            catch (Exception) { }
            finally
            {
                bool removed;
                lock (gate) removed = subs.Remove(sub);
                sub.Queue.Close();
                if (removed) BroadcastDevices(null);
            }
        }

        void Enqueue(Sub s, byte[] f)
        {
            if (!s.Queue.Enqueue(f))
            {
                subs.Remove(s);   // overflowed: drop the slow subscriber (callers hold gate)
                try { s.Client.Close(); } catch (Exception) { }
            }
        }

        public static byte[] Frame(string ev, string json) { return Frame(ev, V3.Utf8(json)); }

        public static byte[] Frame(string ev, byte[] data)
        {
            return V3.Concat(V3.Utf8("event: " + ev + "\ndata: "), data, V3.Utf8("\n\n"));
        }

        // —— pairing (§7, §10.3) ——

        void HandlePair(Stream s, Request r)
        {
            var box = pairBox;
            if (box == null) { Json(s, 404, "{\"error\":\"not_found\"}"); return; }
            string[] comps = r.Path.Trim('/').Split('/');   // api, pair, [sid,] step
            string mode = "lan", step;
            byte[] slot = null;
            string rawSlot = r.H("X-Pola-Slot-Token");
            if (comps.Length == 3)
            {
                step = comps[2];
                if (rawSlot != null)
                {
                    bool open = box.Read(w => w != null && w.IsOpen);
                    Json(s, open ? 400 : 404, open ? "{\"error\":\"bad_request\"}" : "{\"error\":\"not_found\"}");
                    return;
                }
            }
            else if (comps.Length == 4)
            {
                mode = "invite";
                step = comps[3];
                // missing / wrong slot token or unknown sid → 404, no quota (N2)
                byte[] tok = V3.B64uDecode(rawSlot, 32);
                string sid = box.InviteSid;
                if (sid.Length == 0 || comps[2] != sid || tok == null || !box.Read(w => w != null && w.SlotToken != null && V3.Equal(w.SlotToken, tok)))
                { Json(s, 404, "{\"error\":\"not_found\"}"); return; }
                slot = tok;
            }
            else { Json(s, 404, "{\"error\":\"not_found\"}"); return; }
            DateTime now = DateTime.UtcNow;
            byte[] resp = null;
            int st;
            if (r.Method == "POST" && step == "commit")
            {
                if (!box.Read(w => w != null && w.IsOpen)) { Json(s, 404, "{\"error\":\"not_found\"}"); return; }
                st = box.With(w =>
                {
                    byte[] a;
                    if (w == null) { resp = V3PairWindow.Err("not_found"); return 404; }
                    int c = w.Commit(r.Body, mode, slot, now, out a);
                    resp = a;
                    return c;
                });
                WriteResp(s, st, resp, null);
            }
            else if (r.Method == "POST" && step == "reveal")
            {
                st = box.With(w =>
                {
                    byte[] a;
                    if (w == null) { resp = V3PairWindow.Err("not_found"); return 404; }
                    int c = w.Reveal(r.Body, mode, now, out a);
                    resp = a;
                    return c;
                });
                WriteResp(s, st, resp, null);
            }
            else if (r.Method == "GET" && step == "wait")
            {
                string sid;
                if (!r.Query.TryGetValue("session_id", out sid) || V3.B64uDecode(sid, 16) == null) { Json(s, 400, "{\"error\":\"bad_request\"}"); return; }
                DateTime until = now.AddSeconds(25);
                while (true)
                {
                    st = box.Read(w =>
                    {
                        byte[] a;
                        if (w == null) { resp = V3PairWindow.Err("not_found"); return 404; }
                        int c = w.WaitAnswer(sid, DateTime.UtcNow, out a);
                        resp = a;
                        return c;
                    });
                    if (st != 0) { WriteResp(s, st, resp, null); return; }
                    if (DateTime.UtcNow >= until || !running) { Json(s, 504, "{\"error\":\"timeout\"}"); return; }
                    Thread.Sleep(200);
                }
            }
            else Json(s, 404, "{\"error\":\"not_found\"}");
        }

        // —— responses ——

        static string Reason(int st)
        {
            switch (st)
            {
                case 200: return "OK";
                case 201: return "Created";
                case 202: return "Accepted";
                case 204: return "No Content";
                case 400: return "Bad Request";
                case 401: return "Unauthorized";
                case 403: return "Forbidden";
                case 404: return "Not Found";
                case 409: return "Conflict";
                case 410: return "Gone";
                case 413: return "Payload Too Large";
                case 415: return "Unsupported Media Type";
                case 421: return "Misdirected Request";
                case 422: return "Unprocessable Entity";
                case 429: return "Too Many Requests";
                case 431: return "Request Header Fields Too Large";
                case 503: return "Service Unavailable";
                case 504: return "Gateway Timeout";
                default: return "Status";
            }
        }

        static void Json(Stream s, int status, string body) { WriteResp(s, status, V3.Utf8(body), null); }

        static void WriteResp(Stream s, int status, byte[] body, Dictionary<string, string> extra)
        {
            var sb = new StringBuilder();
            sb.Append("HTTP/1.1 ").Append(status).Append(' ').Append(Reason(status)).Append("\r\n");
            if (status != 204) sb.Append("Content-Type: application/json\r\nContent-Length: ").Append(body == null ? 0 : body.Length).Append("\r\n");
            sb.Append("Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nDate: ")
              .Append(DateTime.UtcNow.ToString("r", CultureInfo.InvariantCulture)).Append("\r\n");
            if (extra != null) foreach (var kv in extra) sb.Append(kv.Key).Append(": ").Append(kv.Value).Append("\r\n");
            sb.Append("Connection: close\r\n\r\n");
            try
            {
                byte[] h = Encoding.ASCII.GetBytes(sb.ToString());
                s.Write(h, 0, h.Length);
                if (status != 204 && body != null && body.Length > 0) s.Write(body, 0, body.Length);
                s.Flush();
            }
            catch (Exception) { }
        }
    }
}
