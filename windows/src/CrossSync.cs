using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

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
        public long Id;
        public int TtlSeconds;
    }

    /// Cross-device clipboard sync engine (SSE + REST, zero external deps).
    /// Supports:
    /// 1) Sydney public E2EE blind relay (AES-256-GCM) + CrossDesk LAN-first 250ms direct delivery
    /// 2) Embedded local host mode (LAN / Tailscale) with 6-digit PIN exchange
    /// 3) Direct client mode to any PolaClip Hub
    sealed class CrossSync
    {
        public static readonly CrossSync Instance = new CrossSync();

        const int MaxBytes = 10 * 1024 * 1024;
        const int LanDirectTimeoutMs = 250;
        readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 24 * 1024 * 1024 };
        readonly SyncDedup dedup = new SyncDedup();
        readonly object stateLock = new object();
        readonly object lifecycleLock = new object();

        CancellationTokenSource cts;
        LocalWindowsHub localHub;       // Host mode hub (port HostPort)
        LocalWindowsHub lanReceiver;    // Silent LAN-direct E2EE receiver (ports 8766..8774)
        int lanReceiverPort;
        string activeHubURL = "";
        string lastHubInstanceId = "";
        long lastClipId = 0;
        readonly List<PendingClip> pendingOutbound = new List<PendingClip>();
        readonly List<string> diagLogs = new List<string>();
        Timer networkDebounceTimer;

        sealed class PendingClip
        {
            public string Kind;
            public string Text;
            public byte[] Png;
            public string TargetId;
            public string TargetName;
        }

        public SyncState State { get; private set; }
        public string ErrorText { get; private set; }
        public List<RemoteDevice> OnlineDevices { get; private set; }
        public SyncTransportMode LastTransport { get; private set; }
        public string Notice { get; private set; }
        public bool HubSupportsTargets { get; private set; }

        public Action<string> OnRevoked;
        /// Raised when sync has a user-visible notice while connected (e.g. sticky target is offline & staged).
        public Action<string> OnNotice;
        public event Action Changed;
        public Action<RemoteClip> OnRemote;

        CrossSync()
        {
            ServicePointManager.SecurityProtocol =
                (SecurityProtocolType)3072 | (SecurityProtocolType)12288 | SecurityProtocolType.Tls12;
            ServicePointManager.DefaultConnectionLimit = 16;
            ServicePointManager.Expect100Continue = false;
            OnlineDevices = new List<RemoteDevice>();
            State = SyncState.Disabled;
            LastTransport = SyncTransportMode.None;
            ErrorText = "";
            Notice = "";
            BootstrapDefaults();
            try
            {
                NetworkChange.NetworkAddressChanged += delegate { ScheduleNetworkReconnect("network changed"); };
                Microsoft.Win32.SystemEvents.PowerModeChanged += (s, e) =>
                {
                    if (e.Mode == Microsoft.Win32.PowerModes.Resume)
                        ScheduleNetworkReconnect("system resume");
                };
            }
            catch (Exception) { }
        }

        void ScheduleNetworkReconnect(string reason)
        {
            if (!Enabled) return;
            lock (stateLock)
            {
                if (networkDebounceTimer != null)
                {
                    try { networkDebounceTimer.Dispose(); } catch (Exception) { }
                }
                networkDebounceTimer = new Timer(_ =>
                {
                    if (!Enabled) return;
                    // Falbe audit #6: do NOT tear down / rebuild a running local Host Hub on transient network jitter.
                    if (HostMode && localHub != null && localHub.IsRunning)
                    {
                        LogDiag(reason + " -> host hub stays up");
                        Notify();
                        return;
                    }
                    LogDiag(reason + " -> reconnect");
                    Restart();
                }, null, 900, Timeout.Infinite);
            }
        }

        void LogDiag(string msg)
        {
            lock (diagLogs)
            {
                diagLogs.Add("[" + DateTime.Now.ToString("HH:mm:ss") + "] " + msg);
                if (diagLogs.Count > 40) diagLogs.RemoveAt(0);
            }
        }

        public string DeviceId
        {
            get
            {
                string id = Settings.GetString("sync.deviceId");
                if (string.IsNullOrWhiteSpace(id))
                {
                    id = Guid.NewGuid().ToString("D");
                    Settings.SetString("sync.deviceId", id);
                }
                return id.Trim();
            }
        }

        string LastWorkingHub
        {
            get { return Settings.GetString("sync.lastWorkingHub") ?? ""; }
            set { Settings.SetString("sync.lastWorkingHub", (value ?? "").Trim()); }
        }

        void BootstrapDefaults()
        {
            if (Settings.GetString("sync.initialized") != null) return;
            Settings.SetString("sync.initialized", "1");
            Settings.Set("sync.syncImages", true);
            if (string.IsNullOrEmpty(Settings.GetString("sync.deviceName")))
                Settings.SetString("sync.deviceName", Environment.MachineName.ToLowerInvariant());
        }

        public bool Enabled
        {
            get { return Settings.Get("sync.enabled"); }
            set { Settings.Set("sync.enabled", value); if (value) { Notice = ""; Restart(); } else Stop(); }
        }

        public bool HostMode
        {
            get { return Settings.Get("sync.hostMode"); }
            set
            {
                Settings.Set("sync.hostMode", value);
                if (value) Settings.Set("sync.e2eeMode", false);
                if (value && string.IsNullOrWhiteSpace(Token)) Token = GenerateToken();
                if (Enabled) Restart(); else Notify();
            }
        }

        public bool IsE2eeMode
        {
            get { return Settings.Get("sync.e2eeMode") && !HostMode; }
            set { Settings.Set("sync.e2eeMode", value); }
        }

        public string E2eeRelayBase
        {
            get
            {
                string r = Settings.GetString("sync.e2eeRelay");
                return string.IsNullOrWhiteSpace(r) ? E2eeRoomConfig.DefaultRelayBase : r.Trim().TrimEnd('/');
            }
            set { Settings.SetString("sync.e2eeRelay", (value ?? "").Trim().TrimEnd('/')); }
        }

        public string E2eeRoomId
        {
            get { return (Settings.GetString("sync.e2eeRoom") ?? "").Trim(); }
            set { Settings.SetString("sync.e2eeRoom", (value ?? "").Trim()); }
        }

        public int HostPort
        {
            get
            {
                int p;
                return int.TryParse(Settings.GetString("sync.hostPort"), out p) && p > 0 ? p : 8766;
            }
            set { Settings.SetString("sync.hostPort", value.ToString(CultureInfo.InvariantCulture)); }
        }

        public string HubURL
        {
            get { return Settings.GetString("sync.hubURL") ?? ""; }
            set { Settings.SetString("sync.hubURL", (value ?? "").Trim()); }
        }

        public string PairPin
        {
            get
            {
                var h = localHub;
                return HostMode && h != null ? h.CurrentPairPin : "";
            }
        }

        public void RotatePairPin()
        {
            var h = localHub;
            if (HostMode && h != null) { h.RotatePairPin(); Notify(); }
        }

        // ------------------------------------------------------------------ DPAPI protected secrets (Token + E2EE key)

        readonly object tokenLock = new object();
        string tokenCacheRaw = "", tokenCachePlain = "", memoryOnlyToken = "";
        string e2eeKeyCacheRaw = "", e2eeKeyCachePlain = "", memoryOnlyE2eeKey = "";

        public void MigrateTokenOnStartup()
        {
            var app = System.Windows.Application.Current;
            if (app == null || !app.Dispatcher.CheckAccess()) return;
            lock (tokenLock)
            {
                string raw = Settings.GetString("sync.token") ?? "";
                if (!string.IsNullOrEmpty(raw) && !raw.StartsWith("dpapi:", StringComparison.Ordinal))
                    StoreSecretLocked("sync.token", raw, ref tokenCacheRaw, ref tokenCachePlain, ref memoryOnlyToken);

                string rawKey = Settings.GetString("sync.e2eeKey") ?? "";
                if (!string.IsNullOrEmpty(rawKey) && !rawKey.StartsWith("dpapi:", StringComparison.Ordinal))
                    StoreSecretLocked("sync.e2eeKey", rawKey, ref e2eeKeyCacheRaw, ref e2eeKeyCachePlain, ref memoryOnlyE2eeKey);
            }
        }

        public string Token
        {
            get { lock (tokenLock) { return LoadSecretLocked("sync.token", ref tokenCacheRaw, ref tokenCachePlain, ref memoryOnlyToken); } }
            set { lock (tokenLock) { StoreSecretLocked("sync.token", (value ?? "").Trim(), ref tokenCacheRaw, ref tokenCachePlain, ref memoryOnlyToken); } }
        }

        public string E2eeKeyBase64Url
        {
            get { lock (tokenLock) { return LoadSecretLocked("sync.e2eeKey", ref e2eeKeyCacheRaw, ref e2eeKeyCachePlain, ref memoryOnlyE2eeKey); } }
            set { lock (tokenLock) { StoreSecretLocked("sync.e2eeKey", (value ?? "").Trim(), ref e2eeKeyCacheRaw, ref e2eeKeyCachePlain, ref memoryOnlyE2eeKey); } }
        }

        byte[] CurrentE2eeKeyBytes()
        {
            return RelayCrypto.DecodeBase64Url(E2eeKeyBase64Url);
        }

        string LoadSecretLocked(string key, ref string cacheRaw, ref string cachePlain, ref string memOnly)
        {
            string raw = Settings.GetString(key) ?? "";
            if (string.IsNullOrEmpty(raw)) return memOnly;
            if (!raw.StartsWith("dpapi:", StringComparison.Ordinal)) return raw;
            if (raw == cacheRaw) return cachePlain;
            try
            {
                byte[] enc = Convert.FromBase64String(raw.Substring(6));
                byte[] plain = ProtectedData.Unprotect(enc, null, DataProtectionScope.CurrentUser);
                cacheRaw = raw;
                cachePlain = Encoding.UTF8.GetString(plain);
                return cachePlain;
            }
            catch (Exception) { return ""; }
        }

        void StoreSecretLocked(string key, string v, ref string cacheRaw, ref string cachePlain, ref string memOnly)
        {
            memOnly = "";
            if (string.IsNullOrEmpty(v))
            {
                cacheRaw = cachePlain = "";
                Settings.SetString(key, "");
                return;
            }
            try
            {
                byte[] enc = ProtectedData.Protect(Encoding.UTF8.GetBytes(v), null, DataProtectionScope.CurrentUser);
                string stored = "dpapi:" + Convert.ToBase64String(enc);
                Settings.SetString(key, stored);
                cacheRaw = stored;
                cachePlain = v;
            }
            catch (Exception)
            {
                memOnly = v;
                cacheRaw = cachePlain = "";
                Settings.SetString(key, "");
                LogDiag("DPAPI unavailable: secret kept in memory only");
            }
        }

        public string DeviceName
        {
            get
            {
                string d = Settings.GetString("sync.deviceName");
                return string.IsNullOrWhiteSpace(d) ? Environment.MachineName.ToLowerInvariant() : d.Trim();
            }
            set { Settings.SetString("sync.deviceName", (value ?? "").Trim()); }
        }

        public bool SyncImages
        {
            get { return Settings.GetString("sync.syncImages") != "0"; }
            set { Settings.Set("sync.syncImages", value); }
        }

        public bool HasTailscale { get { return DetectTailscaleIP() != null; } }

        public string TransportLabel
        {
            get
            {
                if (!Enabled || State != SyncState.Connected) return "";
                if (HostMode) return "本地主机";
                if (IsE2eeMode)
                {
                    if (LastTransport == SyncTransportMode.LanDirect) return "⚡ 局域网直连";
                    return "☁️ E2EE 加密中继";
                }
                return "局域网同步";
            }
        }

        public string StatusSummary
        {
            get
            {
                if (!Enabled) return string.IsNullOrEmpty(Notice) ? Loc.L("Off", "Desactivado", "未开启") : Notice;
                switch (State)
                {
                    case SyncState.Connected:
                        int n = Math.Max(1, OnlineDevices.Count);
                        string tr = TransportLabel;
                        if (!string.IsNullOrEmpty(tr))
                            return string.Format("{0} · {1} 台在线", tr, n);
                        return string.Format("已连接（{0} 台在线）", n);
                    case SyncState.Connecting:
                        return Loc.L("Connecting...", "Conectando...", "连接中…");
                    case SyncState.Error:
                        return string.IsNullOrEmpty(ErrorText) ? Loc.L("Error", "Error", "连接异常") : ErrorText;
                    default:
                        return Loc.L("Off", "Desactivado", "未开启");
                }
            }
        }

        public string ShareableHubURL
        {
            get
            {
                if (IsE2eeMode)
                {
                    var cfg = CurrentE2eeRoom();
                    return cfg != null ? cfg.RoomApiBase : E2eeRelayBase;
                }
                if (HostMode)
                {
                    string ip = DetectTailscaleIP() ?? DetectLANIP() ?? "127.0.0.1";
                    return "http://" + ip + ":" + HostPort;
                }
                var cands = CandidateURLs();
                var https = cands.FirstOrDefault(u => u.StartsWith("https://", StringComparison.OrdinalIgnoreCase));
                if (https != null) return https;
                string first = !string.IsNullOrEmpty(activeHubURL) ? activeHubURL : (cands.FirstOrDefault() ?? ("http://127.0.0.1:" + HostPort));
                try
                {
                    var uri = new Uri(first);
                    if (uri.Host == "127.0.0.1" || uri.Host.Equals("localhost", StringComparison.OrdinalIgnoreCase))
                    {
                        string ip = DetectTailscaleIP() ?? DetectLANIP();
                        if (ip != null)
                        {
                            var b = new UriBuilder(uri) { Host = ip };
                            return b.Uri.ToString().TrimEnd('/');
                        }
                    }
                }
                catch (Exception) { }
                return first;
            }
        }

        public E2eeRoomConfig CurrentE2eeRoom()
        {
            if (!IsE2eeMode) return null;
            var cfg = new E2eeRoomConfig
            {
                RelayBase = E2eeRelayBase,
                RoomId = E2eeRoomId,
                RoomAuth = Token,
                KeyBase64Url = E2eeKeyBase64Url
            };
            return cfg.IsValid ? cfg : null;
        }

        public string PairingCode
        {
            get
            {
                if (IsE2eeMode)
                {
                    var room = CurrentE2eeRoom();
                    return room == null ? "" : room.ToPairingUri();
                }
                if (string.IsNullOrEmpty(Token)) return "";
                return "polaclip://pair?hub=" + Uri.EscapeDataString(ShareableHubURL) + "&token=" + Uri.EscapeDataString(Token);
            }
        }

        public string PairingWebURL
        {
            get
            {
                if (IsE2eeMode) return E2eeRelayBase;
                if (string.IsNullOrEmpty(Token)) return ShareableHubURL;
                return ShareableHubURL.TrimEnd('/') + "/#pair=" + Uri.EscapeDataString(Token);
            }
        }

        /// One-click creation of a fresh Sydney public E2EE room (zero plaintext ever touches relay).
        public E2eeRoomConfig CreateE2eeRoom(string relayBase)
        {
            var room = RelayCrypto.CreateNewRoom(relayBase);
            ApplyE2eeRoom(room);
            return room;
        }

        void ApplyE2eeRoom(E2eeRoomConfig room)
        {
            Settings.Set("sync.hostMode", false);
            Settings.Set("sync.e2eeMode", true);
            E2eeRelayBase = room.RelayBase;
            E2eeRoomId = room.RoomId;
            HubURL = room.RoomApiBase;
            Token = room.RoomAuth;
            E2eeKeyBase64Url = room.KeyBase64Url;
            LastWorkingHub = "";
            Notice = "";
            Settings.Set("sync.enabled", true);
            Restart();
        }

        /// Applies an already-parsed and user-confirmed PairingInfo.
        public bool ApplyPairing(PairingInfo info)
        {
            if (info == null) return false;
            if (info.IsE2ee && info.E2eeRoom != null && info.E2eeRoom.IsValid)
            {
                ApplyE2eeRoom(info.E2eeRoom);
                return true;
            }
            Settings.Set("sync.hostMode", false);
            Settings.Set("sync.e2eeMode", false);
            E2eeRoomId = "";
            E2eeKeyBase64Url = "";
            HubURL = info.Hub;
            Token = info.Token;
            LastWorkingHub = "";
            Notice = "";
            Settings.Set("sync.enabled", true);
            Restart();
            return true;
        }

        public bool ImportPairing(string raw)
        {
            var info = SyncProtocol.ParsePairing(raw);
            return info != null && ApplyPairing(info);
        }

        public void StartIfEnabled()
        {
            if (Enabled) Restart();
            else { State = SyncState.Disabled; Notify(); }
        }

        public void Restart()
        {
            lock (lifecycleLock)
            {
                StopInternalLocked(false);
                if (!Enabled)
                {
                    State = SyncState.Disabled;
                    LastTransport = SyncTransportMode.None;
                    Notify();
                    return;
                }

                if (HostMode)
                {
                    if (string.IsNullOrWhiteSpace(Token)) Token = GenerateToken();
                    localHub = new LocalWindowsHub(HostPort, Token) { OwnerDeviceId = DeviceId };
                    if (!localHub.Start())
                    {
                        State = SyncState.Error;
                        ErrorText = "端口 " + HostPort + " 启动失败";
                        Notify();
                        return;
                    }
                    LastTransport = SyncTransportMode.LocalHost;
                }

                bool e2ee = IsE2eeMode;
                string advertisedLanUrl = "";
                if (e2ee)
                {
                    var room = CurrentE2eeRoom();
                    if (room == null)
                    {
                        State = SyncState.Error;
                        ErrorText = "E2EE 房间配置不完整，请重新创建或导入";
                        Notify();
                        return;
                    }
                    advertisedLanUrl = StartSilentLanReceiverLocked(room.RoomAuth, room.RoomId);
                    LastTransport = SyncTransportMode.CloudRelay;
                }

                var cands = HostMode
                    ? new List<string> { "http://127.0.0.1:" + HostPort }
                    : (e2ee ? new List<string> { CurrentE2eeRoom().RoomApiBase } : OrderedCandidates());

                if (cands.Count == 0 || string.IsNullOrWhiteSpace(Token))
                {
                    State = SyncState.Error;
                    ErrorText = "请创建 E2EE 房间、粘贴配对码或开启本机主机";
                    Notify();
                    return;
                }

                State = SyncState.Connecting;
                ErrorText = "";
                Notice = "";
                Notify();

                cts = new CancellationTokenSource();
                var token = cts.Token;
                string authToken = Token;
                string dev = DeviceName;
                string devId = DeviceId;
                bool isHost = HostMode;

                var thread = new Thread(() => SSELoop(cands, authToken, dev, devId, isHost, e2ee, advertisedLanUrl, token))
                {
                    IsBackground = true,
                    Name = "CrossSyncSSE"
                };
                thread.Start();
            }
        }

        /// CrossDesk LAN-first receiver: silently binds first free port in 8766..8774 in E2EE mode.
        string StartSilentLanReceiverLocked(string roomAuth, string roomId)
        {
            lanReceiverPort = 0;
            for (int p = 8766; p <= 8774; p++)
            {
                var h = new LocalWindowsHub(p, roomAuth)
                {
                    OwnerDeviceId = DeviceId,
                    OnE2eeEnvelope = env => HandleIncomingE2eeEnvelope(env, roomId, true)
                };
                if (h.Start())
                {
                    lanReceiver = h;
                    lanReceiverPort = p;
                    string ip = DetectLANIP() ?? DetectTailscaleIP();
                    if (!string.IsNullOrEmpty(ip))
                    {
                        LogDiag("LAN direct receiver ready on http://" + ip + ":" + p);
                        return "http://" + ip + ":" + p;
                    }
                    return "";
                }
            }
            return "";
        }

        public void Stop()
        {
            lock (lifecycleLock) { StopInternalLocked(true); }
        }

        // ------------------------------------------------------------------ Protocol v2.1: revoked / kick / leave

        sealed class GroupStore : ISyncGroupStore
        {
            readonly CrossSync o;
            public GroupStore(CrossSync owner) { o = owner; }
            public bool Enabled { get { return Settings.Get("sync.enabled"); } set { Settings.Set("sync.enabled", value); } }
            public string HubURL { get { return o.HubURL; } set { o.HubURL = value; } }
            public string Token { get { return o.Token; } set { o.Token = value; } }
            public string LastWorkingHub { get { return o.LastWorkingHub; } set { o.LastWorkingHub = value; } }
            public string StickyTargetId { get { return o.StickyTargetId; } set { o.StickyTargetId = value; } }
            public string StickyTargetName { get { return o.StickyTargetName; } set { o.StickyTargetName = value; } }
            public string Notice { get { return o.Notice; } set { o.Notice = value; } }
            public void ClearOnlineDevices() { lock (o.stateLock) { o.OnlineDevices = new List<RemoteDevice>(); } }
        }

        void HandleRevoked(string reason)
        {
            LogDiag("revoked/auth-stop: " + reason);
            string status = SyncProtocol.ApplyRevoked(new GroupStore(this), reason);
            lock (pendingOutbound) { pendingOutbound.Clear(); }
            lock (lifecycleLock) { StopInternalLocked(false); }
            lock (stateLock) { State = SyncState.Error; ErrorText = status; LastTransport = SyncTransportMode.None; }
            Notify();
            var cb = OnRevoked;
            if (cb != null) { try { cb(status); } catch (Exception) { } }
        }

        public void LeaveSyncGroup()
        {
            SyncProtocol.ApplyLeave(new GroupStore(this));
            Settings.Set("sync.e2eeMode", false);
            Settings.Set("sync.hostMode", false);
            E2eeRoomId = "";
            E2eeKeyBase64Url = "";
            Interlocked.Exchange(ref lastClipId, 0);
            lock (pendingOutbound) { pendingOutbound.Clear(); }
            lock (lifecycleLock) { StopInternalLocked(false); }
            lock (stateLock) { State = SyncState.Disabled; ErrorText = ""; LastTransport = SyncTransportMode.None; }
            HubSupportsTargets = false;
            LogDiag("left sync group");
            Notify();
        }

        public void KickDevice(string deviceId, Action<bool> done)
        {
            string id = (deviceId ?? "").Trim();
            if (id.Length == 0 || string.Equals(id, DeviceId, StringComparison.OrdinalIgnoreCase))
            {
                if (done != null) done(false);
                return;
            }
            ThreadPool.QueueUserWorkItem(_ =>
            {
                bool ok = false;
                try { ok = KickCore(id); }
                catch (Exception ex) { LogDiag("kick fail: " + ex.Message); }
                if (ok)
                {
                    lock (stateLock) { OnlineDevices = SyncProtocol.WithoutDevice(OnlineDevices, id); }
                    Notify();
                }
                if (done != null) { try { done(ok); } catch (Exception) { } }
            });
        }

        bool KickCore(string id)
        {
            var hub = localHub;
            if (HostMode && hub != null) return hub.Kick(id) > 0;
            string tok = Token;
            if (string.IsNullOrEmpty(tok)) return false;
            var targets = new List<string>();
            lock (stateLock) { if (!string.IsNullOrEmpty(activeHubURL)) targets.Add(activeHubURL); }
            foreach (var c in OrderedCandidates()) if (!targets.Contains(c)) targets.Add(c);
            byte[] body = Encoding.UTF8.GetBytes(SyncProtocol.KickBody(id));
            foreach (var baseUrl in targets)
            {
                try
                {
                    var req = CreateRequest(baseUrl + "/api/devices/kick", "POST", tok, 8000);
                    req.ContentType = "application/json";
                    req.ContentLength = body.Length;
                    using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                    using (var resp = (HttpWebResponse)req.GetResponse())
                    using (var rd = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                        return SyncProtocol.ParseKicked(rd.ReadToEnd()) > 0;
                }
                catch (WebException ex)
                {
                    LogDiag("kick (" + baseUrl + ") " + ex.Message);
                    var r = ex.Response as HttpWebResponse;
                    if (r != null && (int)r.StatusCode >= 400 && (int)r.StatusCode < 500) return false;
                }
            }
            return false;
        }

        void ProbeFeatures(string baseUrl, string tok, bool e2eeMode)
        {
            if (e2eeMode) { HubSupportsTargets = true; Notify(); return; }
            ThreadPool.QueueUserWorkItem(_ =>
            {
                bool ok = false;
                try
                {
                    var req = CreateRequest(baseUrl + "/api/health", "GET", tok, 5000);
                    using (var resp = (HttpWebResponse)req.GetResponse())
                    using (var rd = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                    {
                        string body = rd.ReadToEnd();
                        ok = SyncProtocol.HealthSupportsTargets(body) || SyncProtocol.HealthHasFeature(body, "target_device_id");
                    }
                }
                catch (Exception) { }
                if (ok != HubSupportsTargets) { HubSupportsTargets = ok; Notify(); }
            });
        }

        void StopInternalLocked(bool notify)
        {
            if (cts != null)
            {
                try { cts.Cancel(); } catch (Exception) { }
                cts = null;
            }
            if (localHub != null)
            {
                localHub.Stop();
                localHub = null;
            }
            if (lanReceiver != null)
            {
                lanReceiver.Stop();
                lanReceiver = null;
                lanReceiverPort = 0;
            }
            lock (stateLock)
            {
                OnlineDevices = new List<RemoteDevice>();
                activeHubURL = "";
                if (!Enabled) { State = SyncState.Disabled; LastTransport = SyncTransportMode.None; }
            }
            if (notify) Notify();
        }

        List<string> CandidateURLs()
        {
            return (HubURL ?? "")
                .Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries)
                .Select(s => s.Trim().TrimEnd('/'))
                .Where(s => s.Length > 0)
                .ToList();
        }

        List<string> OrderedCandidates()
        {
            var list = CandidateURLs();
            string last = LastWorkingHub;
            if (!string.IsNullOrEmpty(last))
            {
                int idx = list.IndexOf(last);
                if (idx > 0)
                {
                    list.RemoveAt(idx);
                    list.Insert(0, last);
                }
            }
            return list;
        }

        // ------------------------------------------------------------------ Sticky target + offline fallback

        public string StickyTargetId
        {
            get { return Settings.GetString("sync.targetId") ?? ""; }
            set { Settings.SetString("sync.targetId", value ?? ""); }
        }

        public string StickyTargetName
        {
            get { return Settings.GetString("sync.targetName") ?? ""; }
            set { Settings.SetString("sync.targetName", value ?? ""); }
        }

        public bool HasStickyTarget
        {
            get { return !string.IsNullOrEmpty(StickyTargetId) || !string.IsNullOrEmpty(StickyTargetName); }
        }

        public void ClearStickyTarget()
        {
            StickyTargetId = "";
            StickyTargetName = "";
            Notify();
        }

        /// Falbe re-review #4: when a sticky target is offline, DO NOT silently broadcast!
        /// Stage the clip for that target and notify the user visibly when connected.
        bool TryResolveStickyOrStage(string kind, string text, byte[] png, out string tid, out string tname)
        {
            tid = StickyTargetId;
            tname = StickyTargetName;
            List<RemoteDevice> snap;
            bool connected;
            lock (stateLock)
            {
                snap = new List<RemoteDevice>(OnlineDevices);
                connected = State == SyncState.Connected;
            }
            var res = SyncProtocol.ResolveStickyState(tid, tname, snap);
            if (res == StickyResolution.Broadcast)
            {
                tid = "";
                tname = "";
                return true;
            }
            if (res == StickyResolution.TargetOnline)
                return true;

            // TargetOffline: stage for target (never silently broadcast!) and alert user
            string label = string.IsNullOrEmpty(tname) ? tid : tname;
            EnqueuePending(kind, text, png, tid, tname);
            string msg = "定向目标「" + label + "」当前离线，已暂存（上线后自动发送）";
            LogDiag("sticky target offline (" + label + "), staged");
            Notice = msg;
            Notify();
            if (connected)
            {
                var cb = OnNotice;
                if (cb != null) { try { cb(msg); } catch (Exception) { } }
            }
            return false;
        }

        public void PushText(string text)
        {
            if (!Enabled || string.IsNullOrEmpty(text)) return;
            byte[] raw = Encoding.UTF8.GetBytes(text);
            if (raw.Length > MaxBytes) return;
            string hash = ComputeHash("text", raw);
            if (!dedup.ShouldPushOutbound(hash)) return;
            string tid, tname;
            if (!TryResolveStickyOrStage("text", text, null, out tid, out tname)) return;
            ThreadPool.QueueUserWorkItem(_ => SendClip("text", text, null, tid, tname, true));
        }

        public void PushText(string text, string targetId, string targetName)
        {
            if (!Enabled || string.IsNullOrEmpty(text)) return;
            byte[] raw = Encoding.UTF8.GetBytes(text);
            if (raw.Length > MaxBytes) return;
            ThreadPool.QueueUserWorkItem(_ => SendClip("text", text, null, targetId, targetName, true));
        }

        public void PushImage(byte[] png)
        {
            if (!Enabled || !SyncImages || png == null || png.Length == 0 || png.Length > MaxBytes) return;
            string hash = ComputeHash("image", png);
            if (!dedup.ShouldPushOutbound(hash)) return;
            string tid, tname;
            if (!TryResolveStickyOrStage("image", null, png, out tid, out tname)) return;
            ThreadPool.QueueUserWorkItem(_ => SendClip("image", null, png, tid, tname, true));
        }

        public void PushImage(byte[] png, string targetId, string targetName)
        {
            if (!Enabled || !SyncImages || png == null || png.Length == 0 || png.Length > MaxBytes) return;
            ThreadPool.QueueUserWorkItem(_ => SendClip("image", null, png, targetId, targetName, true));
        }

        void FlushPendingOutbound()
        {
            List<RemoteDevice> snap;
            lock (stateLock) { snap = new List<RemoteDevice>(OnlineDevices); }
            var ready = new List<PendingClip>();
            lock (pendingOutbound)
            {
                if (pendingOutbound.Count == 0) return;
                var keep = new List<PendingClip>();
                for (int i = 0; i < pendingOutbound.Count; i++)
                {
                    var p = pendingOutbound[i];
                    var st = SyncProtocol.ResolveStickyState(p.TargetId, p.TargetName, snap);
                    if (st == StickyResolution.TargetOffline) keep.Add(p);
                    else ready.Add(p);
                }
                pendingOutbound.Clear();
                pendingOutbound.AddRange(keep);
            }
            foreach (var p in ready)
                ThreadPool.QueueUserWorkItem(_ => SendClip(p.Kind, p.Text, p.Png, p.TargetId, p.TargetName, false));
        }

        void SendClip(string kind, string text, byte[] png, string targetId, string targetName, bool enqueueOnFail)
        {
            string tok = Token;
            string dev = DeviceName;
            string devId = DeviceId;
            if (string.IsNullOrEmpty(tok)) return;

            if (IsE2eeMode)
            {
                SendE2eeClip(kind, text, png, targetId, targetName, tok, dev, devId, enqueueOnFail);
                return;
            }

            var targets = new List<string>();
            if (HostMode) targets.Add("http://127.0.0.1:" + HostPort);
            else
            {
                lock (stateLock) { if (!string.IsNullOrEmpty(activeHubURL)) targets.Add(activeHubURL); }
                foreach (var c in OrderedCandidates())
                    if (!targets.Contains(c)) targets.Add(c);
            }
            if (targets.Count == 0) return;

            var dict = new Dictionary<string, object>
            {
                { "kind", kind },
                { "device", dev },
                { "device_id", devId },
                { "platform", "windows" }
            };
            if (kind == "text") dict["text"] = text;
            else
            {
                dict["mime"] = "image/png";
                dict["data_base64"] = Convert.ToBase64String(png);
            }
            if (!string.IsNullOrEmpty(targetId)) dict["target_device_id"] = targetId;
            if (!string.IsNullOrEmpty(targetName)) dict["target_device"] = targetName;
            byte[] body = Encoding.UTF8.GetBytes(json.Serialize(dict));

            foreach (var baseUrl in targets)
            {
                try
                {
                    var req = CreateRequest(baseUrl + "/api/clip", "POST", tok, 8000);
                    req.ContentType = "application/json";
                    req.Headers["X-Device"] = dev;
                    req.Headers["X-Device-Id"] = devId;
                    req.Headers["X-Platform"] = "windows";
                    req.ContentLength = body.Length;
                    using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                    using (var resp = (HttpWebResponse)req.GetResponse())
                    {
                        if ((int)resp.StatusCode < 300)
                        {
                            lock (stateLock) { activeHubURL = baseUrl; }
                            if (!HostMode) LastWorkingHub = baseUrl;
                            return;
                        }
                    }
                }
                catch (Exception ex) { LogDiag("push " + kind + " fail: " + ex.Message); }
            }
            if (enqueueOnFail) EnqueuePending(kind, text, png, targetId, targetName);
        }

        /// E2EE send with CrossDesk LAN-first 250ms direct delivery, falling back automatically to Sydney blind relay.
        void SendE2eeClip(string kind, string text, byte[] png, string targetId, string targetName,
            string tok, string dev, string devId, bool enqueueOnFail)
        {
            var room = CurrentE2eeRoom();
            byte[] key = CurrentE2eeKeyBytes();
            if (room == null || key == null || key.Length != RelayCrypto.KeyBytes) return;

            var inner = new E2eeInnerPayload { Kind = kind };
            if (kind == "image")
            {
                inner.Mime = "image/png";
                inner.DataBase64 = Convert.ToBase64String(png);
            }
            else
            {
                inner.Text = text ?? "";
            }

            E2eeEnvelope env;
            try { env = RelayCrypto.SealPayload(room.RoomId, key, inner); }
            catch (Exception ex) { LogDiag("e2ee seal fail: " + ex.Message); return; }

            dedup.RememberInboundHash(env.Hash);

            var outer = new Dictionary<string, object>
            {
                { "kind", "e2ee" },
                { "alg", "aes-256-gcm" },
                { "nonce", env.NonceBase64 },
                { "ciphertext", env.CiphertextBase64 },
                { "meta_kind", env.MetaKind },
                { "size_bytes", env.SizeBytes },
                { "hash", env.Hash },
                { "device", dev },
                { "device_id", devId },
                { "platform", "windows" }
            };
            if (!string.IsNullOrEmpty(targetId)) outer["target_device_id"] = targetId;
            if (!string.IsNullOrEmpty(targetName)) outer["target_device"] = targetName;
            byte[] body = Encoding.UTF8.GetBytes(json.Serialize(outer));

            // 1) CrossDesk LAN-first direct delivery (250ms probe/deliver to peers with lan_url)
            if (TryLanDirectDelivery(body, tok, dev, devId, targetId, targetName))
            {
                if (LastTransport != SyncTransportMode.LanDirect)
                {
                    LastTransport = SyncTransportMode.LanDirect;
                    Notify();
                }
                return;
            }

            // 2) Fallback: Sydney E2EE blind relay (ciphertext only; server never sees plaintext or key)
            try
            {
                var req = CreateRequest(room.RoomApiBase + "/api/clip", "POST", tok, 10000);
                req.ContentType = "application/json";
                req.Headers["X-Device"] = dev;
                req.Headers["X-Device-Id"] = devId;
                req.Headers["X-Platform"] = "windows";
                req.ContentLength = body.Length;
                using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                using (var resp = (HttpWebResponse)req.GetResponse())
                {
                    if ((int)resp.StatusCode < 300)
                    {
                        if (LastTransport != SyncTransportMode.CloudRelay)
                        {
                            LastTransport = SyncTransportMode.CloudRelay;
                            Notify();
                        }
                        return;
                    }
                }
            }
            catch (Exception ex) { LogDiag("e2ee relay push fail: " + ex.Message); }

            if (enqueueOnFail) EnqueuePending(kind, text, png, targetId, targetName);
        }

        bool TryLanDirectDelivery(byte[] body, string tok, string dev, string devId, string targetId, string targetName)
        {
            List<RemoteDevice> peers;
            lock (stateLock)
            {
                peers = OnlineDevices.Where(d => SyncProtocol.CanKick(d, devId, dev)).ToList();
            }
            if (peers.Count == 0) return false;

            if (!string.IsNullOrEmpty(targetId))
                peers = peers.Where(d => string.Equals(d.Id, targetId, StringComparison.OrdinalIgnoreCase)).ToList();
            else if (!string.IsNullOrEmpty(targetName))
                peers = peers.Where(d => string.Equals(d.Name, targetName, StringComparison.OrdinalIgnoreCase)).ToList();

            if (peers.Count == 0) return false;
            // Every intended peer must have a valid LAN URL for zero-relay delivery
            for (int i = 0; i < peers.Count; i++)
                if (string.IsNullOrEmpty(peers[i].LanUrl)) return false;

            int delivered = 0;
            for (int i = 0; i < peers.Count; i++)
            {
                string url = peers[i].LanUrl.TrimEnd('/') + "/api/clip";
                try
                {
                    var req = CreateRequest(url, "POST", tok, LanDirectTimeoutMs);
                    req.ReadWriteTimeout = LanDirectTimeoutMs;
                    req.ContentType = "application/json";
                    req.Headers["X-Device"] = dev;
                    req.Headers["X-Device-Id"] = devId;
                    req.Headers["X-Platform"] = "windows";
                    req.ContentLength = body.Length;
                    using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                    using (var resp = (HttpWebResponse)req.GetResponse())
                    {
                        if ((int)resp.StatusCode >= 200 && (int)resp.StatusCode < 300) delivered++;
                    }
                }
                catch (Exception ex)
                {
                    LogDiag("LAN direct miss (" + peers[i].Name + "): " + ex.Message);
                    return false;
                }
            }
            if (delivered == peers.Count)
            {
                LogDiag("LAN direct delivered to " + delivered + " peer(s)");
                return true;
            }
            return false;
        }

        void EnqueuePending(string kind, string text, byte[] png, string targetId, string targetName)
        {
            lock (pendingOutbound)
            {
                pendingOutbound.Add(new PendingClip { Kind = kind, Text = text, Png = png, TargetId = targetId, TargetName = targetName });
                if (pendingOutbound.Count > 3) pendingOutbound.RemoveAt(0);
            }
        }

        // ------------------------------------------------------------------ SSE Loop

        void SSELoop(List<string> candidates, string tok, string dev, string devId, bool isHost, bool e2eeMode, string lanUrl, CancellationToken ct)
        {
            if (isHost) Thread.Sleep(250);
            int idx = 0;
            int backoffMs = 1000;
            while (!ct.IsCancellationRequested)
            {
                string baseUrl = candidates[idx % candidates.Count];
                idx++;
                HttpWebRequest req = null;
                try
                {
                    string sseUrl = baseUrl + "/api/events?device=" + Uri.EscapeDataString(dev)
                        + "&device_id=" + Uri.EscapeDataString(devId)
                        + "&platform=windows";
                    // In E2EE mode omit meta=1 so ciphertext arrives inline (required for ephemeral OTP envelopes).
                    if (!e2eeMode) sseUrl += "&meta=1";
                    if (e2eeMode && !string.IsNullOrEmpty(lanUrl))
                        sseUrl += "&lan_url=" + Uri.EscapeDataString(lanUrl);
                    long since = Interlocked.Read(ref lastClipId);
                    if (since > 0) sseUrl += "&since=" + since;

                    req = CreateRequest(sseUrl, "GET", tok, 8000);
                    req.ReadWriteTimeout = 35000;
                    using (ct.Register(() => { try { req.Abort(); } catch (Exception) { } }))
                    using (var resp = (HttpWebResponse)req.GetResponse())
                    {
                        if (resp.StatusCode == HttpStatusCode.Unauthorized)
                        {
                            // Falbe audit #6: 401 stops auto-reconnect and prompts re-pairing
                            HandleRevoked("unauthorized");
                            return;
                        }
                        if (resp.StatusCode != HttpStatusCode.OK)
                        {
                            SetError("HTTP " + (int)resp.StatusCode);
                            WaitCancel(ct, 4000);
                            continue;
                        }
                        backoffMs = 1000;
                        lock (stateLock)
                        {
                            activeHubURL = baseUrl;
                            State = SyncState.Connected;
                            ErrorText = "";
                        }
                        if (!isHost) LastWorkingHub = baseUrl;
                        LogDiag("SSE connected " + baseUrl);
                        Notify();
                        ProbeFeatures(baseUrl, tok, e2eeMode);
                        FlushPendingOutbound();

                        using (var reader = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                        {
                            var parser = new SyncProtocol.SseLineParser();
                            string line;
                            while (!ct.IsCancellationRequested && (line = reader.ReadLine()) != null)
                            {
                                var frame = parser.Feed(line);
                                if (frame == null) continue;
                                if (frame.Type == "revoked")
                                {
                                    HandleRevoked(SyncProtocol.ParseRevokedReason(frame.Data));
                                    return;
                                }
                                HandleEvent(frame.Type, frame.Data, dev, devId, baseUrl, tok, e2eeMode);
                            }
                        }
                    }
                }
                catch (WebException ex)
                {
                    if (ct.IsCancellationRequested) break;
                    var httpResp = ex.Response as HttpWebResponse;
                    if (httpResp != null && httpResp.StatusCode == HttpStatusCode.Unauthorized)
                    {
                        HandleRevoked("unauthorized");
                        return;
                    }
                    LogDiag("SSE err (" + baseUrl + "): " + ex.Message);
                    lock (stateLock) { if (State == SyncState.Connected) State = SyncState.Connecting; }
                    Notify();
                }
                catch (Exception ex)
                {
                    if (ct.IsCancellationRequested) break;
                    LogDiag("SSE err (" + baseUrl + "): " + ex.Message);
                    lock (stateLock) { if (State == SyncState.Connected) State = SyncState.Connecting; }
                    Notify();
                }
                int waitMs = (candidates.Count > 1 && idx % candidates.Count != 0) ? 400 : backoffMs;
                WaitCancel(ct, waitMs);
                if (idx % candidates.Count == 0) backoffMs = Math.Min(backoffMs * 2, 15000);
            }
        }

        void HandleEvent(string type, string data, string localDev, string localDevId, string baseUrl, string authToken, bool e2eeMode)
        {
            try
            {
                if (type == "ready")
                {
                    var obj = json.Deserialize<Dictionary<string, object>>(data);
                    if (obj != null)
                    {
                        string inst = GetStr(obj, "instance_id");
                        if (!string.IsNullOrEmpty(inst) && inst != lastHubInstanceId)
                        {
                            lastHubInstanceId = inst;
                            Interlocked.Exchange(ref lastClipId, 0);
                        }
                        if (obj.ContainsKey("devices"))
                            UpdateDevices(obj["devices"] as object[]);
                        Interlocked.Exchange(ref lastClipId, GetLong(obj, "latest_id"));
                    }
                }
                else if (type == "devices")
                {
                    var arr = json.Deserialize<object[]>(data);
                    UpdateDevices(arr);
                }
                else if (type == "clip")
                {
                    var obj = json.Deserialize<Dictionary<string, object>>(data);
                    if (obj == null) return;
                    long cid = GetLong(obj, "id");
                    if (cid > Interlocked.Read(ref lastClipId)) Interlocked.Exchange(ref lastClipId, cid);
                    string kind = GetStr(obj, "kind");
                    if (kind == "e2ee")
                    {
                        if (!e2eeMode) return;
                        string ct = GetStr(obj, "ciphertext");
                        if (!string.IsNullOrEmpty(ct))
                        {
                            HandleIncomingE2eeEnvelope(obj, E2eeRoomId, false);
                        }
                        else if (cid > 0)
                        {
                            ThreadPool.QueueUserWorkItem(_ => FetchRemoteE2ee(baseUrl, authToken, cid));
                        }
                        return;
                    }

                    string dev = GetStr(obj, "device");
                    string devId = GetStr(obj, "device_id");
                    string hash = GetStr(obj, "hash");
                    if (kind == "text" && GetBool(obj, "ephemeral")) kind = "otp";
                    bool isSelf = !string.IsNullOrEmpty(devId)
                        ? string.Equals(devId, localDevId, StringComparison.OrdinalIgnoreCase)
                        : string.Equals(dev, localDev, StringComparison.OrdinalIgnoreCase);
                    if (isSelf || !dedup.TryAcceptInbound(hash)) return;

                    var rc = new RemoteClip
                    {
                        Kind = kind, Device = dev, DeviceId = devId, Id = cid,
                        Platform = GetStr(obj, "platform"), TtlSeconds = (int)GetLong(obj, "ttl_seconds")
                    };
                    var cb = OnRemote;
                    if (cb == null) return;
                    if (kind == "text" || kind == "otp")
                    {
                        rc.Text = GetStr(obj, "text");
                        if (!string.IsNullOrEmpty(rc.Text)) cb(rc);
                    }
                    else if (kind == "image" && SyncImages)
                    {
                        string b64 = GetStr(obj, "data_base64");
                        if (!string.IsNullOrEmpty(b64))
                        {
                            if (b64.Length > MaxBytes / 3 * 4 + 8) return;
                            rc.Png = Convert.FromBase64String(b64);
                            if (rc.Png.Length > 0) cb(rc);
                        }
                        else if (cid > 0)
                        {
                            ThreadPool.QueueUserWorkItem(_ => FetchRemoteImage(baseUrl, authToken, rc));
                        }
                    }
                }
            }
            catch (Exception) { }
        }

        void HandleIncomingE2eeEnvelope(Dictionary<string, object> obj, string roomId, bool fromLanDirect)
        {
            if (obj == null) return;
            string dev = GetStr(obj, "device");
            string devId = GetStr(obj, "device_id");
            bool isSelf = !string.IsNullOrEmpty(devId)
                ? string.Equals(devId, DeviceId, StringComparison.OrdinalIgnoreCase)
                : string.Equals(dev, DeviceName, StringComparison.OrdinalIgnoreCase);
            if (isSelf) return;

            string wireHash = GetStr(obj, "hash");

            byte[] key = CurrentE2eeKeyBytes();
            if (key == null || key.Length != RelayCrypto.KeyBytes) return;

            string nonceB64 = GetStr(obj, "nonce");
            string ctB64 = GetStr(obj, "ciphertext");
            string ptHash;
            E2eeInnerPayload inner;
            try
            {
                inner = RelayCrypto.OpenPayload(roomId, key, nonceB64, ctB64, out ptHash);
            }
            catch (Exception ex)
            {
                LogDiag("e2ee open fail: " + ex.Message);
                return;
            }

            // Dedup using plaintext hash (and wire hash) + record content hash so immediate echo back is suppressed
            if (!dedup.TryAcceptInbound(ptHash)) return;
            if (!string.IsNullOrEmpty(wireHash)) dedup.RememberInboundHash(wireHash);
            if (inner.Kind == "text" && !string.IsNullOrEmpty(inner.Text))
                dedup.TryAcceptInbound(ComputeHash("text", Encoding.UTF8.GetBytes(inner.Text)));
            else if (inner.Kind == "image" && !string.IsNullOrEmpty(inner.DataBase64))
            {
                try { dedup.TryAcceptInbound(ComputeHash("image", Convert.FromBase64String(inner.DataBase64))); }
                catch (FormatException) { }
            }

            var nextTr = fromLanDirect ? SyncTransportMode.LanDirect : SyncTransportMode.CloudRelay;
            if (LastTransport != nextTr) { LastTransport = nextTr; Notify(); }

            string kind = inner.Kind;
            if (GetBool(obj, "ephemeral") || GetStr(obj, "meta_kind") == "otp") kind = "otp";

            var rc = new RemoteClip
            {
                Kind = kind,
                Device = dev,
                DeviceId = devId,
                Platform = GetStr(obj, "platform"),
                Id = GetLong(obj, "id"),
                TtlSeconds = inner.TtlSeconds > 0 ? inner.TtlSeconds : (int)GetLong(obj, "ttl_seconds")
            };

            var cb = OnRemote;
            if (cb == null) return;
            if (kind == "text" || kind == "otp")
            {
                rc.Text = inner.Text ?? "";
                if (!string.IsNullOrEmpty(rc.Text)) cb(rc);
            }
            else if (kind == "image" && SyncImages && !string.IsNullOrEmpty(inner.DataBase64))
            {
                try
                {
                    if (inner.DataBase64.Length > MaxBytes / 3 * 4 + 8) return;
                    rc.Png = Convert.FromBase64String(inner.DataBase64);
                    if (rc.Png.Length > 0) cb(rc);
                }
                catch (FormatException) { }
            }
        }

        void FetchRemoteE2ee(string baseUrl, string authToken, long clipId)
        {
            try
            {
                var req = CreateRequest(baseUrl + "/api/history/" + clipId + "/raw", "GET", authToken, 15000);
                using (var resp = (HttpWebResponse)req.GetResponse())
                {
                    if (resp.StatusCode != HttpStatusCode.OK) return;
                    if (resp.ContentLength > MaxBytes * 2) return;
                    using (var rd = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                    {
                        var obj = json.Deserialize<Dictionary<string, object>>(rd.ReadToEnd());
                        HandleIncomingE2eeEnvelope(obj, E2eeRoomId, false);
                    }
                }
            }
            catch (Exception ex) { LogDiag("fetch e2ee #" + clipId + " fail: " + ex.Message); }
        }

        void FetchRemoteImage(string baseUrl, string authToken, RemoteClip rc)
        {
            long clipId = rc.Id;
            try
            {
                var req = CreateRequest(baseUrl + "/api/history/" + clipId + "/raw", "GET", authToken, 15000);
                using (var resp = (HttpWebResponse)req.GetResponse())
                {
                    if (resp.StatusCode != HttpStatusCode.OK) return;
                    if (resp.ContentLength > MaxBytes) return;
                    using (var ms = new MemoryStream())
                    {
                        var buf = new byte[16 * 1024];
                        int n;
                        var src = resp.GetResponseStream();
                        while ((n = src.Read(buf, 0, buf.Length)) > 0)
                        {
                            ms.Write(buf, 0, n);
                            if (ms.Length > MaxBytes) return;
                        }
                        byte[] bytes = ms.ToArray();
                        var cb = OnRemote;
                        if (bytes.Length > 0 && cb != null)
                        {
                            rc.Png = bytes;
                            cb(rc);
                        }
                    }
                }
            }
            catch (Exception ex) { LogDiag("fetch img #" + clipId + " fail: " + ex.Message); }
        }

        static bool GetBool(Dictionary<string, object> d, string key)
        {
            object v;
            if (!d.TryGetValue(key, out v) || v == null) return false;
            if (v is bool) return (bool)v;
            string t = Convert.ToString(v);
            return t == "1" || string.Equals(t, "true", StringComparison.OrdinalIgnoreCase);
        }

        static long GetLong(Dictionary<string, object> d, string key)
        {
            object v;
            long n;
            return d.TryGetValue(key, out v) && v != null && long.TryParse(Convert.ToString(v), out n) ? n : 0;
        }

        void UpdateDevices(object[] arr)
        {
            if (arr == null) return;
            var list = new List<RemoteDevice>();
            foreach (var item in arr)
            {
                var d = item as Dictionary<string, object>;
                if (d == null) continue;
                list.Add(new RemoteDevice
                {
                    Id = GetStr(d, "id"),
                    Name = GetStr(d, "name"),
                    Platform = GetStr(d, "platform"),
                    LanUrl = GetStr(d, "lan_url")
                });
            }
            lock (stateLock) { OnlineDevices = list; }
            Notify();
            FlushPendingOutbound();
        }

        static string GetStr(Dictionary<string, object> d, string key)
        {
            object v;
            return d.TryGetValue(key, out v) && v != null ? Convert.ToString(v) : "";
        }

        void SetError(string msg)
        {
            lock (stateLock) { State = SyncState.Error; ErrorText = msg; }
            Notify();
        }

        void Notify()
        {
            var h = Changed;
            if (h != null) h();
        }

        static void WaitCancel(CancellationToken ct, int ms)
        {
            try { ct.WaitHandle.WaitOne(ms); } catch (Exception) { }
        }

        public static string ComputeHash(string kind, byte[] raw)
        {
            using (var sha = SHA256.Create())
            {
                byte[] prefix = Encoding.UTF8.GetBytes(kind + "\0");
                byte[] combined = new byte[prefix.Length + raw.Length];
                Buffer.BlockCopy(prefix, 0, combined, 0, prefix.Length);
                Buffer.BlockCopy(raw, 0, combined, prefix.Length, raw.Length);
                byte[] sum = sha.ComputeHash(combined);
                var sb = new StringBuilder(sum.Length * 2);
                foreach (byte b in sum) sb.Append(b.ToString("x2"));
                return sb.ToString();
            }
        }

        static HttpWebRequest CreateRequest(string url, string method, string token, int timeoutMs)
        {
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.Method = method;
            req.Timeout = timeoutMs;
            req.KeepAlive = true;
            req.Headers["Authorization"] = "Bearer " + token;
            if (IsDirectLANOrTailscale(req.RequestUri))
                req.Proxy = null;
            return req;
        }

        static bool IsDirectLANOrTailscale(Uri uri)
        {
            if (uri == null) return false;
            string host = uri.Host.ToLowerInvariant();
            if (host == "localhost" || host == "127.0.0.1" || host == "::1" || host.EndsWith(".local") || host.EndsWith(".ts.net"))
                return true;
            IPAddress ip;
            if (!IPAddress.TryParse(host, out ip) || ip.AddressFamily != AddressFamily.InterNetwork) return false;
            byte[] b = ip.GetAddressBytes();
            if (b[0] == 10 || b[0] == 127) return true;
            if (b[0] == 192 && b[1] == 168) return true;
            if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
            if (b[0] == 100 && b[1] >= 64 && b[1] <= 127) return true;
            return false;
        }

        public static string GenerateToken()
        {
            return RelayCrypto.RandomHex(16);
        }

        public static string DetectTailscaleIP()
        {
            foreach (var ip in LocalIPv4s())
            {
                var b = ip.GetAddressBytes();
                if (b[0] == 100 && b[1] >= 64 && b[1] <= 127) return ip.ToString();
            }
            return null;
        }

        public static string DetectLANIP()
        {
            foreach (var ip in LocalIPv4s())
            {
                var b = ip.GetAddressBytes();
                if ((b[0] == 192 && b[1] == 168) || b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31)) return ip.ToString();
            }
            return null;
        }

        static List<IPAddress> LocalIPv4s()
        {
            var list = new List<IPAddress>();
            try
            {
                foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up) continue;
                    foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                    {
                        if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address))
                            list.Add(ua.Address);
                    }
                }
            }
            catch (Exception) { }
            return list;
        }
    }

    /// Hardened zero-admin TcpListener HTTP+SSE hub for Windows Host Mode and E2EE LAN-direct reception.
    /// Falbe audit #6:
    /// - Targeted clips NEVER enter /api/history
    /// - Image MIME strictly whitelisted
    /// - /api/pair/exchange enforces Content-Type: application/json + per-IP rate limit
    /// - Connection cap (64) + 5s total header read timeout
    sealed class LocalWindowsHub
    {
        readonly int port;
        readonly string token;
        readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 24 * 1024 * 1024 };
        readonly object syncLock = new object();
        readonly List<StoredEntry> history = new List<StoredEntry>();
        readonly List<Sub> subs = new List<Sub>();
        readonly Dictionary<string, List<DateTime>> pinFailures = new Dictionary<string, List<DateTime>>();

        const long MaxHistoryBytes = 48L * 1024 * 1024;
        const long MaxBodyBytes = 16L * 1024 * 1024;
        const int MaxConnections = 64;
        const int HeaderReadTimeoutMs = 5000;
        const int BodyReadTimeoutMs = 30000;

        readonly string instanceId = RelayCrypto.RandomHex(8);
        long totalHistoryBytes;
        int activeConnections;
        int boundPort;
        TcpListener listener;
        volatile bool running;
        long nextId;
        string pairPin = "";
        DateTime pairPinExpires = DateTime.MinValue;

        public bool IsRunning { get { return running; } }
        public int BoundPort { get { return boundPort > 0 ? boundPort : port; } }
        public int ActiveConnections { get { return Thread.VolatileRead(ref activeConnections); } }
        public string InstanceId { get { return instanceId; } }
        public string OwnerDeviceId = "";
        /// Optional callback for E2EE LAN-direct receiver mode.
        public Action<Dictionary<string, object>> OnE2eeEnvelope;

        public const string HealthJson = "{\"ok\":true,\"app\":\"PolaClip\",\"protocol\":3,\"features\":[\"target_device\",\"otp\",\"meta\",\"ephemeral\",\"kick\",\"pair_pin\",\"e2ee\"]}";

        sealed class StoredEntry
        {
            public long Id;
            public Dictionary<string, object> Item;
            public byte[] Raw;
            public string Kind;
            public string Mime;
            public string Hash;
            public string Device;
            public string DeviceId;
            public string TargetId = "";
            public string TargetName = "";
            public DateTime CreatedAt;
        }

        sealed class Sub
        {
            public TcpClient Client;
            public Stream Stream;
            public string Device;
            public string DeviceId;
            public string Platform;
            public string ConnectedAt;
            public bool MetaOnly;
            public int Released;
            public readonly FrameQueue Queue = new FrameQueue(256, 64L * 1024 * 1024);
        }

        public LocalWindowsHub(int port, string token)
        {
            this.port = port;
            this.token = token;
            RotatePairPin();
        }

        public string CurrentPairPin
        {
            get
            {
                lock (syncLock)
                {
                    if (DateTime.UtcNow > pairPinExpires || pairPin.Length != 6)
                        RotatePairPinLocked();
                    return pairPin;
                }
            }
        }

        public void RotatePairPin()
        {
            lock (syncLock) { RotatePairPinLocked(); }
        }

        void RotatePairPinLocked()
        {
            byte[] b = RelayCrypto.RandomBytes(4);
            uint v = BitConverter.ToUInt32(b, 0) % 1000000u;
            pairPin = v.ToString("D6", CultureInfo.InvariantCulture);
            pairPinExpires = DateTime.UtcNow.AddMinutes(5);
        }

        static bool MatchesTarget(string targetId, string targetName, Sub s)
        {
            if (!string.IsNullOrEmpty(targetId))
                return !string.IsNullOrEmpty(s.DeviceId) && s.DeviceId == targetId;
            if (!string.IsNullOrEmpty(targetName))
                return string.Equals(s.Device, targetName, StringComparison.OrdinalIgnoreCase);
            return true;
        }

        public bool Start()
        {
            try
            {
                listener = new TcpListener(IPAddress.Any, port);
                listener.Start();
                var ep = listener.LocalEndpoint as IPEndPoint;
                boundPort = ep != null ? ep.Port : port;
                running = true;
                new Thread(AcceptLoop) { IsBackground = true, Name = "LocalWinHubAccept" }.Start();
                new Thread(PingLoop) { IsBackground = true, Name = "LocalWinHubPing" }.Start();
                return true;
            }
            catch (Exception) { return false; }
        }

        public void Stop()
        {
            running = false;
            try { if (listener != null) listener.Stop(); } catch (Exception) { }
            List<Sub> snap;
            lock (syncLock)
            {
                snap = new List<Sub>(subs);
                subs.Clear();
            }
            for (int i = 0; i < snap.Count; i++)
            {
                var s = snap[i];
                s.Queue.Close();
                try { s.Client.Close(); } catch (Exception) { }
                ReleaseSubConnection(s);
            }
        }

        void ReleaseSubConnection(Sub s)
        {
            if (Interlocked.Exchange(ref s.Released, 1) == 0)
                Interlocked.Decrement(ref activeConnections);
        }

        void AcceptLoop()
        {
            while (running)
            {
                try
                {
                    var client = listener.AcceptTcpClient();
                    if (Interlocked.Increment(ref activeConnections) > MaxConnections)
                    {
                        Interlocked.Decrement(ref activeConnections);
                        try { client.Close(); } catch (Exception) { }
                        continue;
                    }
                    ThreadPool.QueueUserWorkItem(_ => HandleClient(client));
                }
                catch (Exception) { if (!running) break; }
            }
        }

        void PingLoop()
        {
            while (running)
            {
                Thread.Sleep(20000);
                if (!running) break;
                SendAll(": ping\n\n");
            }
        }

        void HandleClient(TcpClient client)
        {
            bool keepOpen = false;
            try
            {
                client.ReceiveTimeout = HeaderReadTimeoutMs;
                client.SendTimeout = 5000;
                var stream = client.GetStream();
                byte[] headerBytes;
                byte[] extra;
                if (!ReadHeaders(stream, HeaderReadTimeoutMs, out headerBytes, out extra)) return;

                string headerText = Encoding.UTF8.GetString(headerBytes);
                string[] lines = headerText.Split(new[] { "\r\n" }, StringSplitOptions.None);
                if (lines.Length == 0) return;
                string[] reqParts = lines[0].Split(' ');
                if (reqParts.Length < 2) return;
                string method = reqParts[0].ToUpperInvariant();
                string target = reqParts[1];

                var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                for (int i = 1; i < lines.Length; i++)
                {
                    int idx = lines[i].IndexOf(':');
                    if (idx > 0) headers[lines[i].Substring(0, idx).Trim()] = lines[i].Substring(idx + 1).Trim();
                }

                // Falbe re-review #2: validate Host header (IP / localhost / .local / .ts.net only) to block DNS rebinding.
                string hostHdr;
                if (!headers.TryGetValue("Host", out hostHdr) || !SyncProtocol.IsAllowedLocalHostHeader(hostHdr))
                {
                    WriteResp(stream, "403 Forbidden", "text/plain", Encoding.UTF8.GetBytes("forbidden host"));
                    return;
                }

                string path = target;
                var query = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                int qIdx = target.IndexOf('?');
                if (qIdx >= 0)
                {
                    path = target.Substring(0, qIdx);
                    foreach (var kv in target.Substring(qIdx + 1).Split('&'))
                    {
                        int eq = kv.IndexOf('=');
                        if (eq > 0) query[kv.Substring(0, eq)] = Uri.UnescapeDataString(kv.Substring(eq + 1));
                    }
                }

                if (path == "/api/health")
                {
                    WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes(HealthJson));
                    return;
                }
                if (path == "/")
                {
                    WriteResp(stream, "200 OK", "text/html; charset=utf-8", Encoding.UTF8.GetBytes(MiniHTML));
                    return;
                }

                // Unauthenticated PIN exchange (only when acting as Host Hub, not E2EE LAN receiver)
                if (method == "POST" && path == "/api/pair/exchange" && OnE2eeEnvelope == null)
                {
                    HandlePairExchange(client, stream, headers, extra);
                    return;
                }

                if (!Authorized(headers, query))
                {
                    WriteResp(stream, "401 Unauthorized", "text/plain", Encoding.UTF8.GetBytes("unauthorized"));
                    return;
                }

                byte[] body;
                if (!ReadRequestBody(stream, method, headers, extra, MaxBodyBytes, out body)) return;

                if (method == "GET" && path == "/api/devices")
                {
                    WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes(json.Serialize(DevicesList())));
                }
                else if (method == "GET" && path == "/api/history")
                {
                    List<object> list;
                    lock (syncLock) { list = history.Select(h => (object)h.Item).ToList(); }
                    WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes(json.Serialize(list)));
                }
                else if (method == "GET" && path == "/api/clip")
                {
                    StoredEntry latest;
                    lock (syncLock) { latest = history.FirstOrDefault(); }
                    if (latest == null) WriteResp(stream, "204 No Content", "text/plain", new byte[0]);
                    else if (query.ContainsKey("raw") && query["raw"] == "1") WriteResp(stream, "200 OK", latest.Mime, latest.Raw,
                        "X-Clip-Kind: " + HeaderSafe(latest.Kind) + "\r\nX-Clip-Hash: " + HeaderSafe(latest.Hash) + "\r\n");
                    else WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes(SerializeEntry(latest, false)));
                }
                else if (method == "GET" && path.StartsWith("/api/history/") && path.EndsWith("/raw"))
                {
                    string idStr = path.Substring("/api/history/".Length);
                    idStr = idStr.Substring(0, idStr.Length - "/raw".Length);
                    long wantId;
                    StoredEntry found = null;
                    if (long.TryParse(idStr, out wantId))
                    {
                        lock (syncLock) { found = history.FirstOrDefault(h => h.Id == wantId); }
                    }
                    if (found == null) WriteResp(stream, "404 Not Found", "text/plain", Encoding.UTF8.GetBytes("not found"));
                    else WriteResp(stream, "200 OK", found.Mime, found.Raw,
                        "X-Clip-Kind: " + HeaderSafe(found.Kind) + "\r\nX-Clip-Hash: " + HeaderSafe(found.Hash) + "\r\n");
                }
                else if (method == "POST" && path == "/api/clip")
                {
                    HandlePost(stream, headers, body);
                }
                else if (method == "POST" && path == "/api/devices/kick")
                {
                    HandleKick(stream, body);
                }
                else if (method == "GET" && path == "/api/events")
                {
                    keepOpen = true;
                    client.ReceiveTimeout = Timeout.Infinite;
                    client.SendTimeout = 5000;
                    HandleSSE(client, stream, headers, query);
                }
                else
                {
                    WriteResp(stream, "404 Not Found", "text/plain", Encoding.UTF8.GetBytes("not found"));
                }
            }
            catch (Exception) { }
            finally
            {
                if (!keepOpen)
                {
                    try { client.Close(); } catch (Exception) { }
                    Interlocked.Decrement(ref activeConnections);
                }
            }
        }

        void HandlePairExchange(TcpClient client, Stream stream, Dictionary<string, string> headers, byte[] extra)
        {
            string ct = headers.ContainsKey("Content-Type") ? headers["Content-Type"].ToLowerInvariant() : "";
            if (!ct.StartsWith("application/json", StringComparison.Ordinal))
            {
                WriteResp(stream, "415 Unsupported Media Type", "text/plain", Encoding.UTF8.GetBytes("application/json required"));
                return;
            }
            string ip = "unknown";
            try
            {
                var ep = client.Client.RemoteEndPoint as IPEndPoint;
                if (ep != null) ip = ep.Address.ToString();
            }
            catch (Exception) { }

            lock (syncLock)
            {
                List<DateTime> fails;
                if (pinFailures.TryGetValue(ip, out fails))
                {
                    DateTime cut = DateTime.UtcNow.AddMinutes(-1);
                    fails.RemoveAll(t => t < cut);
                    if (fails.Count >= 5)
                    {
                        WriteResp(stream, "429 Too Many Requests", "text/plain", Encoding.UTF8.GetBytes("rate limited"));
                        return;
                    }
                }
            }

            byte[] body;
            if (!ReadRequestBody(stream, "POST", headers, extra, 4096, out body)) return;
            var map = SyncProtocol.ParseFlatJson(Encoding.UTF8.GetString(body));
            string gotPin = "";
            if (map != null) map.TryGetValue("pin", out gotPin);
            gotPin = (gotPin ?? "").Replace(" ", "").Trim();

            string expected = CurrentPairPin;
            if (gotPin.Length != 6 || !FixedTimeEquals(gotPin, expected))
            {
                lock (syncLock)
                {
                    List<DateTime> fails;
                    if (!pinFailures.TryGetValue(ip, out fails)) { fails = new List<DateTime>(); pinFailures[ip] = fails; }
                    fails.Add(DateTime.UtcNow);
                }
                WriteResp(stream, "401 Unauthorized", "text/plain", Encoding.UTF8.GetBytes("invalid pin"));
                return;
            }

            string hostIp = CrossSync.DetectLANIP() ?? CrossSync.DetectTailscaleIP() ?? "127.0.0.1";
            string hub = "http://" + hostIp + ":" + port;
            string resp = "{\"hub\":" + SyncProtocol.JsonString(hub) + ",\"token\":" + SyncProtocol.JsonString(token) + "}";
            WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes(resp));
        }

        bool ReadRequestBody(Stream stream, string method, Dictionary<string, string> headers, byte[] extra, long maxBytes, out byte[] body)
        {
            body = new byte[0];
            long declared = 0;
            string clStr;
            if (headers.TryGetValue("Content-Length", out clStr))
            {
                if (!long.TryParse(clStr, NumberStyles.None, CultureInfo.InvariantCulture, out declared) || declared < 0)
                {
                    WriteResp(stream, "400 Bad Request", "text/plain", Encoding.UTF8.GetBytes("bad content-length"));
                    return false;
                }
            }
            if (declared > maxBytes)
            {
                WriteResp(stream, "413 Payload Too Large", "text/plain", Encoding.UTF8.GetBytes("too large"));
                return false;
            }
            string te;
            if (headers.TryGetValue("Transfer-Encoding", out te) && te.Length > 0 && !string.Equals(te, "identity", StringComparison.OrdinalIgnoreCase))
            {
                WriteResp(stream, "411 Length Required", "text/plain", Encoding.UTF8.GetBytes("chunked bodies are not supported"));
                return false;
            }
            int contentLen = (int)declared;
            if (method == "POST" && contentLen > 0)
            {
                string expect;
                if (headers.TryGetValue("Expect", out expect) && expect.IndexOf("100-continue", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    byte[] cont = Encoding.ASCII.GetBytes("HTTP/1.1 100 Continue\r\n\r\n");
                    stream.Write(cont, 0, cont.Length);
                    stream.Flush();
                }
                body = new byte[contentLen];
                int copied = Math.Min(extra.Length, contentLen);
                if (copied > 0) Buffer.BlockCopy(extra, 0, body, 0, copied);
                int off = copied;
                // Falbe re-review #2: enforce total deadline for body reads (30s)
                var sw = Stopwatch.StartNew();
                while (off < contentLen)
                {
                    int remaining = BodyReadTimeoutMs - (int)sw.ElapsedMilliseconds;
                    if (remaining <= 0)
                    {
                        WriteResp(stream, "408 Request Timeout", "text/plain", Encoding.UTF8.GetBytes("body timeout"));
                        return false;
                    }
                    try { stream.ReadTimeout = Math.Min(remaining, 10000); } catch (Exception) { }
                    int r;
                    try { r = stream.Read(body, off, contentLen - off); }
                    catch (IOException)
                    {
                        WriteResp(stream, "408 Request Timeout", "text/plain", Encoding.UTF8.GetBytes("body timeout"));
                        return false;
                    }
                    if (r <= 0) break;
                    off += r;
                }
                if (off < contentLen)
                {
                    WriteResp(stream, "400 Bad Request", "text/plain", Encoding.UTF8.GetBytes("truncated body"));
                    return false;
                }
            }
            return true;
        }

        string SerializeEntry(StoredEntry entry, bool metaOnly)
        {
            if (metaOnly || entry.Kind != "image") return json.Serialize(entry.Item);
            var copy = new Dictionary<string, object>(entry.Item);
            copy["data_base64"] = Convert.ToBase64String(entry.Raw);
            return json.Serialize(copy);
        }

        void HandlePost(Stream stream, Dictionary<string, string> headers, byte[] body)
        {
            string ct = headers.ContainsKey("Content-Type") ? headers["Content-Type"].ToLowerInvariant() : "";
            string dev = headers.ContainsKey("X-Device") ? headers["X-Device"] : "unknown";
            string devId = headers.ContainsKey("X-Device-Id") ? headers["X-Device-Id"] : "";
            string plat = headers.ContainsKey("X-Platform") ? headers["X-Platform"] : "other";
            string kind = "text";
            string mime = "text/plain; charset=utf-8";
            byte[] raw = body;
            string targetId = headers.ContainsKey("X-Target-Device-Id") ? headers["X-Target-Device-Id"].Trim() : "";
            string targetName = headers.ContainsKey("X-Target-Device") ? headers["X-Target-Device"].Trim() : "";
            int ttl = 0;
            if (headers.ContainsKey("X-TTL-Seconds")) int.TryParse(headers["X-TTL-Seconds"], out ttl);
            bool wantEphemeral = headers.ContainsKey("X-Ephemeral") && (headers["X-Ephemeral"] == "1" || string.Equals(headers["X-Ephemeral"], "true", StringComparison.OrdinalIgnoreCase));

            if (ct.StartsWith("application/json"))
            {
                Dictionary<string, object> obj;
                try { obj = json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(body)); }
                catch (Exception) { WriteResp(stream, "400 Bad Request", "text/plain", Encoding.UTF8.GetBytes("bad json")); return; }
                if (obj != null)
                {
                    string objKind = obj.ContainsKey("kind") && obj["kind"] != null ? Convert.ToString(obj["kind"]) : "";
                    if (objKind == "e2ee")
                    {
                        var cb = OnE2eeEnvelope;
                        if (cb != null)
                        {
                            try { cb(obj); } catch (Exception) { }
                            WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes("{\"ok\":true,\"direct\":true}"));
                            return;
                        }
                        WriteResp(stream, "400 Bad Request", "text/plain", Encoding.UTF8.GetBytes("e2ee receiver inactive"));
                        return;
                    }

                    if (obj.ContainsKey("device") && obj["device"] != null) dev = Convert.ToString(obj["device"]);
                    if (obj.ContainsKey("device_id") && obj["device_id"] != null) devId = Convert.ToString(obj["device_id"]);
                    if (obj.ContainsKey("platform") && obj["platform"] != null) plat = Convert.ToString(obj["platform"]);
                    kind = !string.IsNullOrEmpty(objKind) ? objKind : (obj.ContainsKey("data_base64") ? "image" : "text");
                    if (kind == "image" && obj.ContainsKey("data_base64"))
                    {
                        try { raw = Convert.FromBase64String(Convert.ToString(obj["data_base64"])); }
                        catch (FormatException) { WriteResp(stream, "400 Bad Request", "text/plain", Encoding.UTF8.GetBytes("bad base64")); return; }
                        mime = SyncProtocol.SanitizeImageMime(obj.ContainsKey("mime") && obj["mime"] != null ? Convert.ToString(obj["mime"]) : "image/png");
                    }
                    else
                    {
                        if (kind != "otp") kind = "text";
                        raw = Encoding.UTF8.GetBytes(obj.ContainsKey("text") && obj["text"] != null ? Convert.ToString(obj["text"]) : "");
                    }
                    if (obj.ContainsKey("target_device_id") && obj["target_device_id"] != null) targetId = Convert.ToString(obj["target_device_id"]).Trim();
                    if (obj.ContainsKey("target_device") && obj["target_device"] != null) targetName = Convert.ToString(obj["target_device"]).Trim();
                    if (obj.ContainsKey("ttl_seconds") && obj["ttl_seconds"] != null) int.TryParse(Convert.ToString(obj["ttl_seconds"]), out ttl);
                    if (obj.ContainsKey("ephemeral") && obj["ephemeral"] != null)
                    {
                        string ev = Convert.ToString(obj["ephemeral"]);
                        wantEphemeral = ev == "1" || string.Equals(ev, "true", StringComparison.OrdinalIgnoreCase);
                    }
                }
            }
            else if (ct.StartsWith("image/"))
            {
                kind = "image";
                mime = SyncProtocol.SanitizeImageMime(ct);
            }

            if (raw.Length == 0) { WriteResp(stream, "400 Bad Request", "text/plain", Encoding.UTF8.GetBytes("empty")); return; }
            string hash = CrossSync.ComputeHash(kind, raw);
            bool ephemeral = kind == "otp" || wantEphemeral;
            bool targeted = targetId.Length > 0 || targetName.Length > 0;
            if (ephemeral && ttl <= 0) ttl = 60;

            StoredEntry entry;
            lock (syncLock)
            {
                if (!ephemeral && !targeted && history.Count > 0 && history[0].Hash == hash)
                {
                    WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes("{\"duplicate\":true}"));
                    return;
                }
                nextId++;
                var now = DateTime.UtcNow;
                var item = new Dictionary<string, object>
                {
                    { "id", nextId },
                    { "kind", kind },
                    { "mime", mime },
                    { "size_bytes", raw.Length },
                    { "hash", hash },
                    { "device", dev },
                    { "platform", plat },
                    { "created_at", now.ToString("o") }
                };
                if (!string.IsNullOrEmpty(devId)) item["device_id"] = devId;
                if (kind == "text" || kind == "otp") item["text"] = Encoding.UTF8.GetString(raw);
                if (targetId.Length > 0) item["target_device_id"] = targetId;
                if (targetName.Length > 0) item["target_device"] = targetName;
                if (ephemeral) { item["ephemeral"] = true; item["ttl_seconds"] = ttl; }

                entry = new StoredEntry
                {
                    Id = nextId, Item = item, Raw = raw, Kind = kind, Mime = mime, Hash = hash,
                    Device = dev, DeviceId = devId, TargetId = targetId, TargetName = targetName, CreatedAt = now
                };
                // Falbe audit #6: NEITHER ephemeral NOR targeted items are stored in shared /api/history!
                if (!ephemeral && !targeted)
                {
                    history.Insert(0, entry);
                    totalHistoryBytes += raw.Length;
                }
                while (history.Count > 30 || (history.Count > 1 && totalHistoryBytes > MaxHistoryBytes))
                {
                    var dropped = history[history.Count - 1];
                    history.RemoveAt(history.Count - 1);
                    totalHistoryBytes -= dropped.Raw.Length;
                }
            }
            BroadcastClip(entry);
            WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes("{\"duplicate\":false}"));
        }

        void HandleKick(Stream stream, byte[] body)
        {
            Dictionary<string, string> obj = SyncProtocol.ParseFlatJson(Encoding.UTF8.GetString(body ?? new byte[0]));
            string id = "", name = "";
            if (obj != null)
            {
                string v;
                if (obj.TryGetValue("device_id", out v)) id = (v ?? "").Trim();
                if (obj.TryGetValue("device", out v)) name = (v ?? "").Trim();
            }
            if (id.Length == 0 && name.Length == 0)
            {
                WriteResp(stream, "400 Bad Request", "application/json", Encoding.UTF8.GetBytes("{\"error\":\"device_id or device required\"}"));
                return;
            }
            int n = Kick(id.Length > 0 ? id : name);
            WriteResp(stream, "200 OK", "application/json", Encoding.UTF8.GetBytes("{\"kicked\":" + n + "}"));
        }

        public int Kick(string idOrName)
        {
            string key = (idOrName ?? "").Trim();
            if (key.Length == 0) return 0;
            List<Sub> matched;
            List<Dictionary<string, string>> devs;
            lock (syncLock)
            {
                matched = subs.Where(s =>
                    !(OwnerDeviceId.Length > 0 && string.Equals(s.DeviceId, OwnerDeviceId, StringComparison.OrdinalIgnoreCase)) &&
                    (string.Equals(s.DeviceId, key, StringComparison.OrdinalIgnoreCase) ||
                     (string.IsNullOrEmpty(s.DeviceId) && string.Equals(s.Device, key, StringComparison.OrdinalIgnoreCase)))).ToList();
                foreach (var m in matched) subs.Remove(m);
                devs = DevicesListLocked();
            }
            foreach (var m in matched)
            {
                string payload = "{\"reason\":\"kicked_by_host\"" + (string.IsNullOrEmpty(m.DeviceId) ? "" : ",\"device_id\":" + SyncProtocol.JsonString(m.DeviceId)) + "}";
                m.Queue.Enqueue(Encoding.UTF8.GetBytes("event: revoked\ndata: " + payload + "\n\n"));
                m.Queue.CloseAfterDrain();
            }
            if (matched.Count > 0) SendAll("event: devices\ndata: " + json.Serialize(devs) + "\n\n");
            return matched.Count;
        }

        void HandleSSE(TcpClient client, Stream stream, Dictionary<string, string> headers, Dictionary<string, string> query)
        {
            string dev = query.ContainsKey("device") ? query["device"] : (headers.ContainsKey("X-Device") ? headers["X-Device"] : "client");
            string devId = query.ContainsKey("device_id") ? query["device_id"] : (headers.ContainsKey("X-Device-Id") ? headers["X-Device-Id"] : "");
            string plat = query.ContainsKey("platform") ? query["platform"] : (headers.ContainsKey("X-Platform") ? headers["X-Platform"] : "other");
            bool metaOnly = query.ContainsKey("meta") && query["meta"] == "1";
            long since = 0;
            if (query.ContainsKey("since")) long.TryParse(query["since"], out since);
            var sub = new Sub { Client = client, Stream = stream, Device = dev, DeviceId = devId, Platform = plat, ConnectedAt = DateTime.UtcNow.ToString("o"), MetaOnly = metaOnly };

            List<Dictionary<string, string>> devs;
            long latestId;
            string catchUpJson = null;
            lock (syncLock)
            {
                latestId = nextId;
                var preview = new List<Sub>(subs) { sub };
                devs = DevicesListFrom(preview);
                if (since > 0 && history.Count > 0)
                {
                    var latest = history[0];
                    if (latest.Id > since && (DateTime.UtcNow - latest.CreatedAt).TotalMinutes <= 10)
                    {
                        bool isSelf = !string.IsNullOrEmpty(devId) && !string.IsNullOrEmpty(latest.DeviceId)
                            ? string.Equals(devId, latest.DeviceId, StringComparison.OrdinalIgnoreCase)
                            : string.Equals(dev, latest.Device, StringComparison.OrdinalIgnoreCase);
                        if (!isSelf && MatchesTarget(latest.TargetId, latest.TargetName, sub)) catchUpJson = SerializeEntry(latest, metaOnly);
                    }
                }
            }
            string ready = json.Serialize(new Dictionary<string, object> { { "clients", devs.Count }, { "devices", devs }, { "latest_id", latestId }, { "instance_id", instanceId } });
            string headStr = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\nevent: ready\ndata: " + ready + "\n\n";
            if (!string.IsNullOrEmpty(catchUpJson)) headStr += "event: clip\ndata: " + catchUpJson + "\n\n";
            byte[] head = Encoding.UTF8.GetBytes(headStr);
            try { stream.Write(head, 0, head.Length); stream.Flush(); }
            catch (Exception)
            {
                try { client.Close(); } catch (Exception) { }
                Interlocked.Decrement(ref activeConnections);
                return;
            }

            lock (syncLock)
            {
                subs.Add(sub);
                devs = DevicesListLocked();
            }
            new Thread(() => WriterLoop(sub)) { IsBackground = true, Name = "LocalWinHubSSE" }.Start();
            SendAll("event: devices\ndata: " + json.Serialize(devs) + "\n\n");
        }

        List<Dictionary<string, string>> DevicesList() { lock (syncLock) { return DevicesListLocked(); } }
        List<Dictionary<string, string>> DevicesListLocked() { return DevicesListFrom(subs); }

        static List<Dictionary<string, string>> DevicesListFrom(IEnumerable<Sub> source)
        {
            var map = new Dictionary<string, Dictionary<string, string>>();
            foreach (var s in source)
            {
                string key = !string.IsNullOrEmpty(s.DeviceId) ? s.DeviceId : s.Device;
                var rec = new Dictionary<string, string> { { "name", s.Device }, { "platform", s.Platform }, { "connected_at", s.ConnectedAt } };
                if (!string.IsNullOrEmpty(s.DeviceId)) rec["id"] = s.DeviceId;
                map[key] = rec;
            }
            return map.Values.OrderBy(d => d["name"]).ToList();
        }

        void RemoveSub(Sub s)
        {
            List<Dictionary<string, string>> devs = null;
            lock (syncLock)
            {
                if (subs.Remove(s)) devs = DevicesListLocked();
            }
            s.Queue.Close();
            try { s.Client.Close(); } catch (Exception) { }
            // Falbe re-review #3: always decrement activeConnections exactly once (even if Kick already removed s from subs!)
            ReleaseSubConnection(s);
            if (devs != null) SendAll("event: devices\ndata: " + json.Serialize(devs) + "\n\n");
        }

        void BroadcastClip(StoredEntry entry)
        {
            List<Sub> snap;
            lock (syncLock) { snap = subs.ToList(); }
            byte[] metaBytes = null;
            byte[] fullBytes = null;
            bool targeted = entry.TargetId.Length > 0 || entry.TargetName.Length > 0;
            foreach (var s in snap)
            {
                if (!MatchesTarget(entry.TargetId, entry.TargetName, s)) continue;
                byte[] frame;
                // Targeted images are not in history, so always inline them on SSE!
                if ((s.MetaOnly && !targeted) || entry.Kind != "image")
                {
                    if (metaBytes == null) metaBytes = Encoding.UTF8.GetBytes("event: clip\ndata: " + SerializeEntry(entry, true) + "\n\n");
                    frame = metaBytes;
                }
                else
                {
                    if (fullBytes == null) fullBytes = Encoding.UTF8.GetBytes("event: clip\ndata: " + SerializeEntry(entry, false) + "\n\n");
                    frame = fullBytes;
                }
                Enqueue(s, frame);
            }
        }

        void SendAll(string text)
        {
            byte[] bytes = Encoding.UTF8.GetBytes(text);
            List<Sub> snap;
            lock (syncLock) { snap = subs.ToList(); }
            foreach (var s in snap) Enqueue(s, bytes);
        }

        void Enqueue(Sub s, byte[] frame)
        {
            if (!s.Queue.Enqueue(frame)) RemoveSub(s);
        }

        void WriterLoop(Sub s)
        {
            try
            {
                byte[] frame;
                while ((frame = s.Queue.Dequeue()) != null)
                {
                    s.Stream.Write(frame, 0, frame.Length);
                    s.Stream.Flush();
                }
            }
            catch (Exception) { }
            RemoveSub(s);
        }

        bool Authorized(Dictionary<string, string> headers, Dictionary<string, string> query)
        {
            return SyncProtocol.IsHubRequestAuthorized(headers, query, token);
        }

        static bool FixedTimeEquals(string a, string b)
        {
            return SyncProtocol.FixedTimeEquals(a, b);
        }

        static bool ReadHeaders(Stream s, int totalTimeoutMs, out byte[] headerBytes, out byte[] extra)
        {
            headerBytes = null; extra = null;
            var sw = Stopwatch.StartNew();
            var ms = new MemoryStream();
            byte[] buf = new byte[4096];
            while (ms.Length < 65536 && sw.ElapsedMilliseconds < totalTimeoutMs)
            {
                int r = s.Read(buf, 0, buf.Length);
                if (r <= 0) return false;
                ms.Write(buf, 0, r);
                byte[] all = ms.ToArray();
                for (int i = 0; i <= all.Length - 4; i++)
                {
                    if (all[i] == 13 && all[i + 1] == 10 && all[i + 2] == 13 && all[i + 3] == 10)
                    {
                        headerBytes = new byte[i];
                        Buffer.BlockCopy(all, 0, headerBytes, 0, i);
                        int rem = all.Length - (i + 4);
                        extra = new byte[rem];
                        if (rem > 0) Buffer.BlockCopy(all, i + 4, extra, 0, rem);
                        return true;
                    }
                }
            }
            return false;
        }

        static string HeaderSafe(string v) { return (v ?? "").Replace("\r", "").Replace("\n", ""); }

        static void WriteResp(Stream s, string status, string ct, byte[] body, string extraHeaders = "")
        {
            byte[] head = Encoding.UTF8.GetBytes("HTTP/1.1 " + status + "\r\nContent-Type: " + ct + "\r\nContent-Length: " + body.Length + "\r\n" + extraHeaders + "Connection: close\r\n\r\n");
            s.Write(head, 0, head.Length);
            if (body.Length > 0) s.Write(body, 0, body.Length);
            s.Flush();
        }

        const string MiniHTML = "<!doctype html><html lang='zh-CN'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'><title>PolaClip Sync</title><style>body{font-family:system-ui,sans-serif;max-width:680px;margin:0 auto;padding:16px;background:#16181d;color:#f3f4f6}textarea{width:100%;padding:10px;border-radius:10px;border:1px solid #2f3441;background:#20232b;color:#fff;box-sizing:border-box}button{padding:10px 14px;border-radius:10px;border:0;background:#ff5a36;color:#fff;font-weight:600;margin:6px 6px 6px 0}.card{background:#20232b;border:1px solid #2f3441;border-radius:12px;padding:12px;margin:10px 0;white-space:pre-wrap}</style></head><body><h3>PolaClip 跨设备剪贴板</h3><textarea id='t' rows='3' placeholder='输入文字发送...'></textarea><div><button onclick='send()'>发送</button><button onclick='pull()'>复制最新</button></div><div id='h'></div><script>const hp=new URLSearchParams(location.hash.replace(/^#/,'')),sp=new URLSearchParams(location.search),pt=hp.get('pair')||sp.get('pair');if(pt){localStorage.pc_tok=pt;history.replaceState(null,'',location.pathname);}const tok=localStorage.pc_tok||prompt('Token')||'';localStorage.pc_tok=tok;const esc=s=>String(s||'').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');const hdr={'Authorization':'Bearer '+tok,'X-Device':'mobile-web','X-Platform':'web'};async function load(){const r=await fetch('api/history',{headers:hdr});if(!r.ok)return;const a=await r.json();document.getElementById('h').innerHTML=a.map(x=>'<div class=card><small>'+esc(x.device)+'</small><br>'+(x.kind==='text'?esc(x.text):'[图片]')+'</div>').join('');}async function send(){const v=document.getElementById('t').value;if(!v)return;await fetch('api/clip',{method:'POST',headers:hdr,body:v});document.getElementById('t').value='';load();}async function pull(){const r=await fetch('api/clip?raw=1',{headers:hdr});if(r.ok){const s=await r.text();navigator.clipboard&&navigator.clipboard.writeText(s);alert('已获取: '+s.slice(0,60));}}load();new EventSource('api/events?token='+encodeURIComponent(tok)+'&device=mobile-web&platform=web').addEventListener('clip',load);</script></body></html>";
    }
}
