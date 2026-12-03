using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace PolaClip
{
    /// Ties everything together: tray icon, 60fps top-center / side dwell & zipper triggers,
    /// floating Polaroid tray, Pinboard persistent groups, restrained top glow, clipboard watcher and CrossSync.
    sealed class Controller
    {
        const int MaxHistory = 60;
        static readonly TimeSpan CacheCleanupThrottle = TimeSpan.FromMinutes(15);

        readonly List<ClipItem> history = new List<ClipItem>();
        readonly List<EdgeHandleWindow> handles = new List<EdgeHandleWindow>();
        readonly DrawerWindow drawer = new DrawerWindow();
        readonly TopGlowManager topGlow = new TopGlowManager();
        readonly CaptureOverlayWindow captureOverlay = new CaptureOverlayWindow();
        readonly OtpToast toast = new OtpToast();
        readonly CapsuleToast capsule = new CapsuleToast();
        string lastCaptureKey;
        double lastCaptureSec;
        readonly PinboardStore pinboard = new PinboardStore(new PinboardVaultV2(PinboardVaultV2.DefaultPath));
        readonly ClipboardWatcher watcher;
        readonly ZipperGesture zipper = new ZipperGesture(new ZipperConfig());
        readonly DispatcherTimer poll = new DispatcherTimer(DispatcherPriority.Render);
        readonly Stopwatch clock = Stopwatch.StartNew();
        readonly Forms.NotifyIcon tray = new Forms.NotifyIcon();
        readonly DispatcherTimer otpBurn = new DispatcherTimer();
        readonly DispatcherTimer cacheCleanupTimer = new DispatcherTimer(DispatcherPriority.Background);
        readonly DispatcherTimer updateCheckTimer = new DispatcherTimer(DispatcherPriority.Background);
        readonly CrossSync sync = CrossSync.Instance;
        readonly CustomTriggerSettings customTriggers = CustomTriggerSettings.Load(new AppSettingsStore());
        readonly ScreenCornerDetector cornerDetector;
        readonly MiddleLongPressDetector middleLongPress = new MiddleLongPressDetector();
        readonly InputTriggerHooks inputHooks;

        EdgeConfig cfg = EdgeConfig.Load();
        List<EdgeZone> zones = new List<EdgeZone>();
        EdgeZone candidate, active;
        EdgeZone dwellZone;
        double dwellStartMs;
        bool dwellBlocked;
        bool adjust;
        int tickCount;
        string otpCode;
        bool otpCopied;
        Forms.ToolStripMenuItem pinItem, edgeItem, captureItem, loginItem, updateItem;
        System.Drawing.Icon badgedIcon;
        bool trayBadge;
        TimeSpan lastCacheCleanup;
        double bottomEdgeStartMs;
        bool bottomEdgeFired;
        readonly Dictionary<string, double> recentRemoteKeys = new Dictionary<string, double>();
        const double RemoteKeySuppressSeconds = 30.0;

        public System.Drawing.Icon TrayIcon { get; private set; }
        public PinboardStore Pinboard { get { return pinboard; } }

        public Controller()
        {
            try
            {
                string exePath = System.Reflection.Assembly.GetEntryAssembly().Location;
                string icoPath = Path.Combine(Path.GetDirectoryName(exePath) ?? "", "PolaClip.ico");
                if (File.Exists(icoPath))
                    TrayIcon = new System.Drawing.Icon(icoPath, Forms.SystemInformation.SmallIconSize);
                else
                    TrayIcon = System.Drawing.Icon.ExtractAssociatedIcon(exePath);
            }
            catch (Exception) { TrayIcon = System.Drawing.SystemIcons.Application; }

            drawer.GetHistory = () => history;
            drawer.ClearRecent = ClearRecentHistory;
            drawer.GetDevices = () => sync.OnlineDevices.Where(d => !IsSelf(d)).ToList();
            drawer.GetPinboard = () => pinboard;
            drawer.GetConfig = () => cfg;
            drawer.ApplyConfig = ApplyEdgeConfig;
            drawer.CopyItem = CopyToClipboard;
            drawer.SendItem = SendItem;
            drawer.DropExternal = HandleExternalDrop;
            drawer.FindItem = id => history.FirstOrDefault(i => i.Id == id);
            drawer.OpenSettings = () => SettingsWindow.ShowSingleton(this, 0);
            drawer.OpenUpdateWindow = () => UpdateWindow.ShowSingleton(this, !AppUpdaterHost.Shared.HasUpdate);
            drawer.PinnedChanged = on => { if (pinItem != null) pinItem.Checked = on; };
            drawer.RemoveHistoryItem = item => { if (item != null) { history.RemoveAll(x => x.Id == item.Id); drawer.Refresh(); } };
            drawer.ShowToast = msg => capsule.Present(PreferredZone(), msg, 2600);
            drawer.OnOcrRecognized = HandleOcrText;
            pinboard.Changed += delegate { Dispatch(drawer.Refresh); };
            string retentionPolicy = Settings.GetString("pinboard.retention");
            string retentionVersion = Settings.GetString("pinboard.appVersion") ?? "";
            sync.PinSyncRetentionPaused = PinboardRetention.ShouldClear(retentionPolicy, retentionVersion, AppVersionInfo.Version);
            ApplyPinboardRetention();
            sync.LoadPinReplica(pinboard.SyncSnapshot());
            sync.BindPinReplicaEvents(pinboard);
            pinboard.Changed += () =>
            {
                if (!pinboard.IsLocked) sync.PinStoreChanged(pinboard.SyncSnapshot());
            };
            sync.OnPinState = snapshot =>
            {
                string error;
                if (!pinboard.ReplaceWithReplica(snapshot, false, out error))
                    Trace.Write("pinsync vault: " + error);
            };

            watcher = new ClipboardWatcher(ToggleDrawer, CaptureInteractiveScreenshot, customTriggers);
            cornerDetector = new ScreenCornerDetector(customTriggers.CornerDwellMs);
            inputHooks = new InputTriggerHooks(clock, delegate { Dispatch(ToggleDrawer); });
            inputHooks.SetModifier(customTriggers.DoubleTap);
            inputHooks.SetMouseButton(customTriggers.MouseButton);
            watcher.OnText = text => Dispatch(() => HandleLocalText(text));
            watcher.OnImage = png => Dispatch(() => HandleLocalImage(png));

            TempSession.Shared.IncomingText = (text, name, platform) => Dispatch(() =>
            {
                var item = new ClipItem
                {
                    Kind = ClipKind.Text,
                    Text = text,
                    Device = "🤝 临时 · " + name,
                    Platform = platform,
                    IsLocal = false,
                    Secret = false
                };
                AddHistory(item);
                FeedbackRemoteArrival(item.Device, false);
            });
            TempSession.Shared.IncomingImage = (png, name, platform, mime) => Dispatch(() =>
            {
                var item = new ClipItem
                {
                    Kind = ClipKind.Image,
                    Png = png,
                    Device = "🤝 临时 · " + name,
                    Platform = platform,
                    IsLocal = false,
                    Secret = false
                };
                AddHistory(item);
                FeedbackRemoteArrival(item.Device, true);
            });

            RunCacheCleanup();
            sync.OnRemote = c => Dispatch(() => HandleRemote(c));
            sync.Changed += delegate { Dispatch(drawer.Refresh); };
            sync.OnRevoked = status => Dispatch(() =>
            {
                if (Privacy.Mode == SyncFeedbackMode.Capsule)
                    capsule.Present(PreferredZone(), status, 2600);
                else if (Privacy.Mode == SyncFeedbackMode.BreathOnly)
                    topGlow.Trigger(Privacy.GlowScreens, cfg.GlowBarWidthDip, cfg.GlowLineWidthDip, cfg.TopCenterPct);
            });
            sync.OnNotice = msg => Dispatch(() =>
            {
                if (Privacy.Mode != SyncFeedbackMode.Silent)
                    capsule.Present(PreferredZone(), msg, 2600);
            });
            sync.StartIfEnabled();
            // §15.3: a v2 pairing was wiped on startup — tell the user once (no content in the notice).
            if (!string.IsNullOrEmpty(sync.UpgradeNotice))
            {
                string up = sync.UpgradeNotice;
                Dispatch(() => capsule.Present(PreferredZone(), up, 4200));
            }

            zipper.StateChanged += OnZipperState;
            toast.Burned += BurnOtp;
            toast.CopyRequested += delegate
            {
                if (otpCode == null) return;
                otpCopied = CopyOtp(otpCode);
                if (otpCopied) toast.MarkCopied();
            };
            otpBurn.Tick += delegate { otpBurn.Stop(); BurnOtp(); };

            SetUpTray();
            RebuildHandles();

            GuideLaunchAction automaticGuide = GuidePersistence.EvaluateLaunch();

            poll.Interval = TimeSpan.FromMilliseconds(1000.0 / 60);
            poll.Tick += delegate { Tick(); };
            poll.Start();

            Microsoft.Win32.SystemEvents.DisplaySettingsChanged += delegate { Dispatch(RebuildHandles); };

            if (!Settings.Get("welcomed"))
            {
                Settings.Set("welcomed", true);
                if (automaticGuide == GuideLaunchAction.None) SetUpFirstRun();
            }
            After(0.35, delegate { ShowAutomaticGuide(automaticGuide); });

            cacheCleanupTimer.Interval = TimeSpan.FromHours(6);
            cacheCleanupTimer.Tick += MaybeRunCacheCleanup;
            cacheCleanupTimer.Start();
            Application.Current.Activated += MaybeRunCacheCleanup;

            AppUpdaterHost.Shared.StateChanged += OnUpdaterStateChanged;
            After(15.0, delegate { AppUpdaterHost.Shared.CheckForUpdatesAsync(false); });
            updateCheckTimer.Interval = TimeSpan.FromHours(4);
            updateCheckTimer.Tick += delegate { AppUpdaterHost.Shared.CheckForUpdatesAsync(false); };
            updateCheckTimer.Start();
        }

        void OnUpdaterStateChanged(object sender, EventArgs e)
        {
            Dispatch(delegate
            {
                drawer.Refresh();
                RefreshUpdateMenuItem();
            });
        }

        void RefreshUpdateMenuItem()
        {
            if (updateItem == null) return;
            var u = AppUpdaterHost.Shared;
            if (u.IsReadyToInstall) updateItem.Text = "↑ 新版本已就绪，重启并更新…";
            else if (u.HasUpdate) updateItem.Text = "↑ 发现新版本，查看更新…";
            else updateItem.Text = "检查软件更新…";
        }

        void ShowAutomaticGuide(GuideLaunchAction action)
        {
            if (action == GuideLaunchAction.Onboarding) OnboardingGuideWindow.ShowAutomatic(this);
            else if (action == GuideLaunchAction.WhatsNew) WhatsNewWindow.Show(this, false);
        }

        static void Dispatch(Action a)
        {
            var app = Application.Current;
            if (app == null) return;
            app.Dispatcher.BeginInvoke(a);
        }

        bool IsSelf(RemoteDevice d)
        {
            if (!string.IsNullOrEmpty(d.Id)) return string.Equals(d.Id, sync.DeviceId, StringComparison.OrdinalIgnoreCase);
            return string.Equals(d.Name, sync.DeviceName, StringComparison.OrdinalIgnoreCase);
        }

        public void Shutdown()
        {
            poll.Stop();
            cacheCleanupTimer.Stop();
            updateCheckTimer.Stop();
            AppUpdaterHost.Shared.StateChanged -= OnUpdaterStateChanged;
            Application.Current.Activated -= MaybeRunCacheCleanup;
            sync.Stop();
            watcher.Dispose();
            inputHooks.Dispose();
            foreach (var h in handles) h.Close();
            drawer.Close(true);
            topGlow.Shutdown();
            captureOverlay.Cancel();
            captureOverlay.Close();
            toast.Dismiss();
            capsule.Dismiss();
            SyncTemp.Store.Clean();
            tray.Visible = false;
            tray.Dispose();
        }

        void SetUpFirstRun()
        {
            After(0.9, delegate
            {
                tray.BalloonTipTitle = "PolaClip 拍立贴";
                tray.BalloonTipText = "把鼠标移到屏幕顶边正中稍停片刻，即可唤出拍立得悬浮暗盒。也可随时按 Ctrl+Alt+P。";
                tray.ShowBalloonTip(5000);
                OpenAtDefaultZone();
            });
        }

        static void After(double seconds, Action action)
        {
            var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
            t.Tick += delegate { t.Stop(); action(); };
            t.Start();
        }

        // ------------------------------------------------------------------ edge handles + top/side dwell + zipper

        public void ApplyEdgeConfig(EdgeConfig next)
        {
            cfg = next;
            RebuildHandles();
            if (drawer != null && drawer.IsOpen) drawer.RefreshTheme();
        }

        public bool ApplyCustomTriggerSettings(CustomTriggerSettings next)
        {
            if (next == null) return false;
            CustomTriggerSettings old = customTriggers;
            if (!inputHooks.SetModifier(next.DoubleTap)) return false;
            if (!inputHooks.SetMouseButton(next.MouseButton))
            {
                inputHooks.SetModifier(old.DoubleTap);
                return false;
            }
            if (!watcher.TrySetHotkey(false, next.DrawerHotkey))
            {
                inputHooks.SetModifier(old.DoubleTap);
                inputHooks.SetMouseButton(old.MouseButton);
                return false;
            }
            if (!watcher.TrySetHotkey(true, next.CaptureHotkey))
            {
                watcher.TrySetHotkey(false, old.DrawerHotkey);
                inputHooks.SetModifier(old.DoubleTap);
                inputHooks.SetMouseButton(old.MouseButton);
                return false;
            }
            customTriggers.DoubleTap = next.DoubleTap;
            customTriggers.MouseButton = next.MouseButton;
            customTriggers.Corners = next.Corners;
            customTriggers.BottomEdge = next.BottomEdge;
            customTriggers.CornerDwellMs = next.CornerDwellMs;
            customTriggers.DrawerHotkey = next.DrawerHotkey;
            customTriggers.CaptureHotkey = next.CaptureHotkey;
            cornerDetector.SetDwell(next.CornerDwellMs);
            next.Save(new AppSettingsStore());
            ResetCustomTriggerDwell();
            return true;
        }

        public CustomTriggerSettings CustomTriggers { get { return customTriggers; } }

        void CaptureInteractiveScreenshot()
        {
            Dispatch(delegate
            {
                if (drawer.IsOpen) drawer.BeginCapture();
                else
                {
                    OpenAtDefaultZone();
                    drawer.BeginCapture();
                }
            });
        }

        public void RefreshAppearance()
        {
            drawer.RefreshTheme();
            foreach (var h in handles) h.RefreshTheme();
        }

        public void SetAdjustMode(bool on)
        {
            adjust = on;
            foreach (var h in handles) h.AdjustMode = on;
        }

        public void PreviewTopGlow()
        {
            topGlow.Trigger(Privacy.GlowScreens, cfg.GlowBarWidthDip, cfg.GlowLineWidthDip, cfg.TopCenterPct);
        }

        public void PreviewScreenshotAnimation()
        {
            var animStyle = Settings.ScreenshotAnimation;
            Sounds.PreviewShutter();
            if (drawer.IsOpen && drawer.IsTopMode)
            {
                drawer.TriggerLensFlash();
                return;
            }
            captureOverlay.PlayDemo(animStyle, Screens.UnderPointer(), cfg, drawer.OpenTrayBoundsPx());
        }

        public void RefreshCaptureProtection()
        {
            try
            {
                ApplyWindowCapture(drawer);
                ApplyWindowCapture(captureOverlay);
                captureOverlay.RefreshCaptureProtection();
                ApplyWindowCapture(toast);
                ApplyWindowCapture(capsule);
                drawer.RefreshCaptureProtection();
                foreach (var h in handles) ApplyWindowCapture(h);
                SettingsWindow.ApplyCaptureProtectionIfOpen();
                if (captureItem != null) captureItem.Checked = Privacy.ExcludeFromCapture;
            }
            catch (Exception) { }
        }

        static void ApplyWindowCapture(Window w)
        {
            if (w == null) return;
            var h = new System.Windows.Interop.WindowInteropHelper(w).Handle;
            if (h != IntPtr.Zero) Native.ExcludeFromCapture(h);
        }

        void RebuildHandles()
        {
            cfg = EdgeConfig.Load();
            foreach (var h in handles) h.Close();
            handles.Clear();
            ResetDwell();
            zones = Settings.Get("edge.enabled", true) ? cfg.Zones() : new List<EdgeZone>();
            foreach (var z in zones)
            {
                var h = new EdgeHandleWindow();
                var zone = z;
                h.Apply(zone);
                h.Show();
                h.AdjustMode = adjust;
                h.ExternalDragEntered += delegate { OnExternalDrag(zone); };
                h.ExternalDrop += data => HandleExternalDrop(data, null);
                handles.Add(h);
            }
            double sc = zones.Count > 0 ? zones[0].Scale : Screens.ScaleOf(Forms.Screen.PrimaryScreen);
            ConfigureZipper(sc);
            if (edgeItem != null) edgeItem.Checked = Settings.Get("edge.enabled", true);
        }

        void ConfigureZipper(double scale)
        {
            var c = zipper.Config;
            c.PullStartPx = 12 * scale;
            c.TriggerPx = cfg.TriggerDip * scale;
            c.ReversePx = 20 * scale;
            c.LateralExitPx = 24 * scale;
            c.FlingSpeed = 900 * scale;
            c.ArmMaxSpeed = 80 * scale;
        }

        EdgeHandleWindow HandleOf(EdgeZone z)
        {
            return z == null ? null : handles.FirstOrDefault(h => h.Zone == z);
        }

        void ResetDwell()
        {
            if (dwellZone != null)
            {
                var h = HandleOf(dwellZone);
                if (h != null) h.SetDwellProgress(0);
            }
            dwellZone = null;
            dwellStartMs = 0;
        }

        void Tick()
        {
            var p = Screens.Cursor();
            if (drawer.IsOpen)
            {
                if ((tickCount++ & 1) == 0) drawer.Tick(p);
                return;
            }

            bool down = (Native.GetAsyncKeyState(Native.VK_LBUTTON) & 0x8000) != 0
                     || (Native.GetAsyncKeyState(Native.VK_RBUTTON) & 0x8000) != 0
                     || (Native.GetAsyncKeyState(Native.VK_MBUTTON) & 0x8000) != 0;

            if (HandleCustomPointerTrigger(p, down)) return;

            EdgeZone hover = null;
            foreach (var z in zones)
                if (z.Hit.Contains(p.X, p.Y)) { hover = z; break; }
            if (hover != null && IsFullscreenApp(hover.Screen)) hover = null;

            foreach (var h in handles) h.SetHitTestable(down && h.Zone == hover);

            // Top-center mode OR side-hover mode: 60fps smooth dwell light ribbon (0.08 -> 1.0 over DwellMs)
            bool useDwell = hover != null && (hover.Side == EdgeSide.Top || cfg.SideMode == SideTriggerMode.Hover);
            if (cfg.Placement == PlacementMode.Top || cfg.SideMode == SideTriggerMode.Hover)
            {
                if (!useDwell || down)
                {
                    if (hover == null) dwellBlocked = false;
                    ResetDwell();
                    return;
                }
                if (dwellBlocked) return;

                double nowMs = clock.Elapsed.TotalMilliseconds;
                if (dwellZone != hover)
                {
                    ResetDwell();
                    dwellZone = hover;
                    dwellStartMs = nowMs;
                }
                double elapsed = nowMs - dwellStartMs;
                double dwellTarget = Math.Max(50, cfg.DwellMs);
                double progress = 0.08 + 0.92 * Math.Min(1.0, elapsed / dwellTarget);
                var h = HandleOf(hover);
                if (h != null) h.SetDwellProgress(progress);

                if (elapsed >= dwellTarget)
                {
                    var triggerZone = hover;
                    dwellBlocked = true;
                    ResetDwell();
                    OpenDrawer(triggerZone, false);
                }
                return;
            }

            // Side zipper pull-down mode
            if (zipper.State == ZipperState.Idle || zipper.State == ZipperState.Cancelled) candidate = hover;
            bool inZone = (zipper.State == ZipperState.Armed || zipper.State == ZipperState.Pulling)
                ? (active != null && active.Hit.Contains(p.X, p.Y))
                : hover != null;
            if (candidate != null) ConfigureZipper(candidate.Scale);
            zipper.Update(clock.Elapsed.TotalMilliseconds, p.X, p.Y, inZone, down);

            if (zipper.State == ZipperState.Pulling)
            {
                var h = HandleOf(active);
                if (h != null) h.SetZipper(ZipperState.Pulling, zipper.Progress);
            }
        }

        bool HandleCustomPointerTrigger(Native.POINT p, bool down)
        {
            if (customTriggers.MouseButton == MouseTriggerOption.MiddleLongPress
                && !drawer.IsOpen && middleLongPress.Update(clock.Elapsed.TotalMilliseconds,
                    (Native.GetAsyncKeyState(Native.VK_MBUTTON) & 0x8000) != 0))
            {
                OpenAtDefaultZone();
                return true;
            }
            var screen = Forms.Screen.FromPoint(new System.Drawing.Point(p.X, p.Y));
            if (screen == null || IsFullscreenApp(screen)) return false;
            var bounds = screen.Bounds;
            var corner = cornerDetector.Update(clock.Elapsed.TotalMilliseconds, bounds,
                new System.Drawing.Point(p.X, p.Y), customTriggers.Corners, !down && !drawer.IsOpen);
            if (corner != ScreenCorner.None)
            {
                OpenAtCorner(screen, corner);
                return true;
            }
            if (!customTriggers.BottomEdge || drawer.IsOpen) return false;
            var rect = BottomEdgeGeometry.TriggerRect(bounds, screen.WorkingArea);
            bool inside = rect.Contains(p.X, p.Y) && !down;
            if (!inside)
            {
                bottomEdgeStartMs = 0;
                bottomEdgeFired = false;
                return false;
            }
            if (bottomEdgeStartMs == 0) bottomEdgeStartMs = clock.Elapsed.TotalMilliseconds;
            if (!bottomEdgeFired && clock.Elapsed.TotalMilliseconds - bottomEdgeStartMs >= cfg.DwellMs)
            {
                bottomEdgeFired = true;
                OpenAtDefaultZone();
                return true;
            }
            return false;
        }

        void ResetCustomTriggerDwell()
        {
            cornerDetector.Update(clock.Elapsed.TotalMilliseconds, new System.Drawing.Rectangle(), new System.Drawing.Point(), ScreenCorner.None, false);
            bottomEdgeStartMs = 0;
            bottomEdgeFired = false;
        }

        void OnZipperState(ZipperState s)
        {
            Trace.Write("zipper " + s);
            if (s == ZipperState.Armed) active = candidate;
            var h = HandleOf(active);
            if (h != null) h.SetZipper(s, zipper.Progress);
            if (s == ZipperState.Triggered)
            {
                var z = active;
                zipper.Reset();
                if (h != null) h.SetZipper(ZipperState.Idle, 0);
                if (z != null) OpenDrawer(z, false);
            }
            else if (s == ZipperState.Cancelled || s == ZipperState.Idle)
            {
                if (h != null) h.SetZipper(ZipperState.Idle, 0);
                if (s == ZipperState.Idle) active = null;
            }
        }

        static bool IsFullscreenApp(Forms.Screen screen)
        {
            try
            {
                IntPtr fg = Native.GetForegroundWindow();
                if (fg == IntPtr.Zero || fg == Native.GetShellWindow() || fg == Native.GetDesktopWindow()) return false;
                string cls = Native.ClassName(fg);
                if (cls == "WorkerW" || cls == "Progman" || cls == "Shell_TrayWnd") return false;
                Native.RECT r;
                if (!Native.GetWindowRect(fg, out r)) return false;
                var b = screen.Bounds;
                return r.Left <= b.Left && r.Top <= b.Top && r.Right >= b.Right && r.Bottom >= b.Bottom;
            }
            catch (Exception) { return false; }
        }

        // ------------------------------------------------------------------ drawer open / close

        void OpenDrawer(EdgeZone zone, bool peek)
        {
            MaybeRunCacheCleanup(this, EventArgs.Empty);
            foreach (var h in handles) h.SetUnread(false);
            SetTrayBadge(false);
            drawer.OpenAt(zone, peek);
        }

        void OnExternalDrag(EdgeZone zone)
        {
            if (!drawer.IsOpen) OpenDrawer(zone, true);
        }

        void OpenAtDefaultZone()
        {
            var screen = Screens.UnderPointer();
            EdgeSide side = cfg.Placement == PlacementMode.Top
                ? EdgeSide.Top
                : (cfg.Placement == PlacementMode.Right ? EdgeSide.Right : EdgeSide.Left);
            OpenDrawer(cfg.MakeZone(screen, side, Screens.ScaleOf(screen)), false);
        }

        void OpenAtCorner(Forms.Screen screen, ScreenCorner corner)
        {
            var targetScreen = screen ?? Screens.UnderPointer();
            EdgeSide side = WindowsTriggerStrategy.IsRightCorner(corner) ? EdgeSide.Right : EdgeSide.Left;
            OpenDrawer(cfg.MakeZone(targetScreen, side, Screens.ScaleOf(targetScreen)), false);
        }

        public int HistoryCount { get { return history.Count; } }
        public int ImageHistoryCount
        {
            get
            {
                int n = 0;
                for (int i = 0; i < history.Count; i++)
                    if (history[i].Kind == ClipKind.Image) n++;
                return n;
            }
        }

        void ToggleDrawer()
        {
            Dispatch(() =>
            {
                if (drawer.IsOpen) drawer.Close(false);
                else OpenAtDefaultZone();
            });
        }

        public void OpenDrawerDemo()
        {
            if (!drawer.IsOpen) OpenAtDefaultZone();
        }

        public void ShowSettings(int tab)
        {
            SettingsWindow.ShowSingleton(this, tab);
        }

#if DEBUG
        /// Live WPF UI smoke test: exercises Drawer (Top x2 + Side x2 + Refresh) and all 4 Settings tabs.
        public string RunUiSelfTest()
        {
            var screen = Forms.Screen.PrimaryScreen;
            double sc = Screens.ScaleOf(screen);
            AddHistory(new ClipItem { Kind = ClipKind.Text, Text = "**Hello** `PolaClip` 测试卡片", IsLocal = true, SourceApp = "SelfTest" });
            AddHistory(new ClipItem { Kind = ClipKind.Text, Text = "sk-proj-1234567890abcdefghijklmnop", IsLocal = true, Secret = true, SourceApp = "SelfTest" });

            var topZone = cfg.MakeZone(screen, EdgeSide.Top, sc);
            drawer.OpenAt(topZone, false);
            drawer.Refresh();
            drawer.Close(true);
            drawer.OpenAt(topZone, false);
            drawer.Refresh();
            drawer.Close(true);

            var leftZone = cfg.MakeZone(screen, EdgeSide.Left, sc);
            drawer.OpenAt(leftZone, false);
            drawer.Refresh();
            drawer.Close(true);

            SettingsWindow.ShowSingleton(this, 0);
            for (int t = 0; t < 4; t++)
                SettingsWindow.ShowSingleton(this, t);
            return "UI_OK: Drawer(Top x2 + Side x1) + Settings(4 tabs) passed with 0 exceptions";
        }
#endif

        // ------------------------------------------------------------------ clipboard in / out

        EdgeZone PreferredZone()
        {
            var screen = Screens.UnderPointer();
            EdgeSide side = cfg.Placement == PlacementMode.Top
                ? EdgeSide.Top
                : (cfg.Placement == PlacementMode.Right ? EdgeSide.Right : EdgeSide.Left);
            return cfg.MakeZone(screen, side, Screens.ScaleOf(screen));
        }

        void AddHistory(ClipItem item)
        {
            HistoryDedup.Promote(history, item, ContentKey, MaxHistory);
            drawer.NotifyNewArrival();
            drawer.Refresh();
        }

        static string ContentKey(ClipItem item)
        {
            if (item == null) return "";
            if (item.Kind == ClipKind.Image)
                return HistoryDedup.ContentKey("image", null, item.Png);
            if (item.Secret)
                return HistoryDedup.ContentKey("secret", item.Text, null);
            if (item.IsLink)
                return HistoryDedup.ContentKey("link", item.Text, null);
            return HistoryDedup.ContentKey("text", item.Text, null);
        }

        void HandleOcrText(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return;
            bool isSecret = SecretDetector.LooksSecret(text) && !Privacy.IsNotSecret(text);
            SecureClipboard.WriteText(text, isSecret, 0);
            var top = history.FirstOrDefault();
            if (top == null || !(top.IsLocal && top.Kind == ClipKind.Text && top.Text == text))
            {
                AddHistory(new ClipItem
                {
                    Kind = ClipKind.Text,
                    Text = text,
                    IsLocal = true,
                    Device = sync.DeviceName,
                    DeviceId = sync.DeviceId,
                    Platform = "windows",
                    SourceApp = "OCR 识别",
                    Secret = isSecret
                });
            }
            if (Privacy.OutboundSyncEnabled && (!isSecret || Privacy.SyncSecrets))
                sync.PushText(text);
        }

        void RecordRemoteKey(string key)
        {
            if (string.IsNullOrEmpty(key)) return;
            double now = clock.Elapsed.TotalSeconds;
            PruneRecentRemoteKeys(now);
            recentRemoteKeys[key] = now + RemoteKeySuppressSeconds;
        }

        bool IsRecentRemoteKey(string key)
        {
            if (string.IsNullOrEmpty(key)) return false;
            double now = clock.Elapsed.TotalSeconds;
            PruneRecentRemoteKeys(now);
            double expiry;
            return recentRemoteKeys.TryGetValue(key, out expiry) && now <= expiry;
        }

        void PruneRecentRemoteKeys(double now)
        {
            if (recentRemoteKeys.Count == 0) return;
            List<string> stale = null;
            foreach (var kv in recentRemoteKeys)
            {
                if (kv.Value < now)
                {
                    if (stale == null) stale = new List<string>();
                    stale.Add(kv.Key);
                }
            }
            if (stale != null)
            {
                for (int i = 0; i < stale.Count; i++) recentRemoteKeys.Remove(stale[i]);
            }
        }

        void HandleLocalText(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return;
            string appName = Native.ForegroundProcessName();
            if (Privacy.IsProcessExcluded(appName)) return;
            bool isSecret = SecretDetector.LooksSecret(text) && !Privacy.IsNotSecret(text);
            var probe = new ClipItem { Kind = ClipKind.Text, Text = text, Secret = isSecret };
            if (IsRecentRemoteKey(ContentKey(probe))) return;
            TempSession.Shared.SendText(text, false);
            var top = history.FirstOrDefault();
            if (top == null || !(top.IsLocal && top.Kind == ClipKind.Text && top.Text == text))
            {
                AddHistory(new ClipItem
                {
                    Kind = ClipKind.Text,
                    Text = text,
                    IsLocal = true,
                    Device = sync.DeviceName,
                    DeviceId = sync.DeviceId,
                    Platform = "windows",
                    SourceApp = appName,
                    Secret = isSecret
                });
            }
            // Falbe audit #4: secrets are NOT synced across devices unless user explicitly enabled SyncSecrets
            if (Privacy.OutboundSyncEnabled && (!isSecret || Privacy.SyncSecrets))
                sync.PushText(text);

            if (Privacy.GlowOnLocalText)
                FeedbackLocalCapture(false);
        }

        void HandleLocalImage(byte[] png)
        {
            string appName = Native.ForegroundProcessName();
            if (Privacy.IsProcessExcluded(appName)) return;
            string imgKey = HistoryDedup.ContentKey("image", null, png);
            if (IsRecentRemoteKey(imgKey)) return;
            TempSession.Shared.SendImage(png, "image/png", false);
            var item = new ClipItem
            {
                Kind = ClipKind.Image,
                Png = png,
                IsLocal = true,
                Device = sync.DeviceName,
                DeviceId = sync.DeviceId,
                Platform = "windows",
                SourceApp = appName
            };
            string key = ContentKey(item);
            double nowSec = clock.Elapsed.TotalSeconds;
            bool dedup = CaptureAnimationMath.ShouldDedup(lastCaptureKey, lastCaptureSec, key, nowSec);
            if (!dedup)
            {
                lastCaptureKey = key;
                lastCaptureSec = nowSec;
                Sounds.PlayShutter();
                var animStyle = Settings.ScreenshotAnimation;
                if (animStyle != ScreenshotAnimationStyle.Off)
                {
                    // Align with macOS 3b76824: when top tray is already open, flash the real tray lens instead of stacking an overlay.
                    if (drawer.IsOpen && drawer.IsTopMode)
                        drawer.TriggerLensFlash();
                    else
                        captureOverlay.Play(png, animStyle, Screens.UnderPointer(), cfg, drawer.OpenTrayBoundsPx());
                }
            }
            AddHistory(item);
            drawer.NotifyLocalImageCaptured();
            // Falbe audit #6: local screenshots stay local by default unless SyncScreenshots is enabled
            if (Privacy.OutboundSyncEnabled && Privacy.SyncScreenshots)
                sync.PushImage(png);

            if (Privacy.GlowOnLocalImage)
                FeedbackLocalCapture(true);
        }

        // ------------------------------------------------------------------ restrained feedback (top-edge glow default)

        void FeedbackLocalCapture(bool showCapsuleIfEnabled)
        {
            var mode = Privacy.Mode;
            if (mode == SyncFeedbackMode.Silent) return;
            topGlow.Trigger(Privacy.GlowScreens, cfg.GlowBarWidthDip, cfg.GlowLineWidthDip, cfg.TopCenterPct);
            foreach (var h in handles) h.PulseAbsorb();
            if (showCapsuleIfEnabled && mode == SyncFeedbackMode.Capsule && !drawer.IsOpen)
                capsule.Present(PreferredZone(), Feedback.LocalCapsule, Feedback.LocalCapsuleMs);
        }

        void FeedbackRemoteArrival(string device, bool photo)
        {
            var mode = Privacy.Mode;
            if (mode == SyncFeedbackMode.Silent) return;
            if (Privacy.GlowOnRemoteArrival)
                topGlow.Trigger(Privacy.GlowScreens, cfg.GlowBarWidthDip, cfg.GlowLineWidthDip, cfg.TopCenterPct);
            if (!drawer.IsOpen)
            {
                foreach (var h in handles) h.SetUnread(true);
                SetTrayBadge(true);
            }
            if (mode == SyncFeedbackMode.Capsule && !drawer.IsOpen)
                capsule.Present(PreferredZone(), Feedback.RemoteCapsule(device, photo), Feedback.RemoteCapsuleMs);
        }

        void SetTrayBadge(bool on)
        {
            if (trayBadge == on) return;
            trayBadge = on;
            try
            {
                if (on && badgedIcon == null) badgedIcon = MakeBadgedIcon(TrayIcon);
                tray.Icon = on && badgedIcon != null ? badgedIcon : TrayIcon;
                tray.Text = on ? "PolaClip · 有新内容" : "PolaClip";
            }
            catch (Exception ex) { Trace.Write("tray badge failed: " + ex.Message); }
        }

        static System.Drawing.Icon MakeBadgedIcon(System.Drawing.Icon baseIcon)
        {
            using (var bmp = new System.Drawing.Bitmap(baseIcon.ToBitmap()))
            using (var g = System.Drawing.Graphics.FromImage(bmp))
            {
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                int d = Math.Max(6, bmp.Width * 11 / 32);
                var r = new System.Drawing.Rectangle(bmp.Width - d - 1, bmp.Height - d - 1, d, d);
                using (var ring = new System.Drawing.SolidBrush(System.Drawing.Color.White)) g.FillEllipse(ring, r.X - 1, r.Y - 1, r.Width + 2, r.Height + 2);
                using (var fill = new System.Drawing.SolidBrush(System.Drawing.Color.FromArgb(0xFF, 0x5A, 0x36))) g.FillEllipse(fill, r);
                return System.Drawing.Icon.FromHandle(bmp.GetHicon());
            }
        }

        void HandleRemote(RemoteClip c)
        {
            if (c.Kind == "otp") { HandleOtp(c); return; }

            var item = new ClipItem { Device = c.Device, DeviceId = c.DeviceId, Platform = c.Platform };
            if (c.Kind == "image" && c.Png != null) { item.Kind = ClipKind.Image; item.Png = c.Png; }
            else { item.Kind = ClipKind.Text; item.Text = c.Text ?? ""; item.Secret = SecretDetector.LooksSecret(item.Text); }
            RecordRemoteKey(ContentKey(item));
            AddHistory(item);

            if (item.Kind == ClipKind.Image)
                try { SyncTemp.Store.Put(item.TempName, item.Png); } catch (Exception ex) { Trace.Write("synctemp put failed: " + ex.Message); }

            if (!Settings.Get("sync.nonClobber", true)) WriteClipboard(item, false);
            FeedbackRemoteArrival(item.Device, item.Kind == ClipKind.Image);
        }

        /// Vault v2 retention policy (Settings tab 3「常驻库保留策略」):
        /// keep (default) | clearOnLaunch | clearOnUpgrade. A locked vault is never touched.
        void ApplyPinboardRetention()
        {
            try
            {
                string policy = Settings.GetString("pinboard.retention");
                string lastVersion = Settings.GetString("pinboard.appVersion") ?? "";
                if (PinboardRetention.ShouldClear(policy, lastVersion, AppVersionInfo.Version))
                {
                    if (pinboard.WipeContents()) Dispatch(() => capsule.Present(PreferredZone(), "已按保留策略清空本机常驻库", 2600));
                }
                Settings.SetString("pinboard.appVersion", AppVersionInfo.Version);
            }
            catch (Exception ex) { Trace.Write("pinboard retention failed: " + ex.Message); }
        }

        /// Falbe audit #3: remote clips and secrets ALWAYS carry the 3 Windows privacy exclusion formats.
        /// Secrets additionally burn after 60s (cleared only if the clipboard still matches) — a
        /// concealed copy is terminal: the watcher's IgnoreNext + exclusion flags mean it is
        /// NEVER re-captured or pushed to outbound sync.
        void WriteClipboard(ClipItem item, bool stripMarkdown)
        {
            bool concealed = ClipboardPrivacy.ShouldConceal(item.IsLocal, item.Secret);
            if (item.Kind == ClipKind.Text)
            {
                string payload = (stripMarkdown && !item.Secret) ? MarkdownStripper.Strip(item.Text) : item.Text;
                int burn = item.Secret ? SecretCopyPolicy.BurnSeconds : 0;
                if (SecureClipboard.WriteText(payload, concealed, burn) && item.Secret)
                    capsule.Present(PreferredZone(), SecretCopyPolicy.CopiedToast(item.Title), 2200);
            }
            else
            {
                SecureClipboard.WriteImage(item.Png, concealed);
            }
        }

        public void ClearRecentHistory()
        {
            history.Clear();
            drawer.ResetRecentSelection();
        }

        void MaybeRunCacheCleanup(object sender, EventArgs e)
        {
            if (clock.Elapsed - lastCacheCleanup >= CacheCleanupThrottle) RunCacheCleanup();
        }

        public void RunCacheCleanup()
        {
            lastCacheCleanup = clock.Elapsed;
            DateTime now = DateTime.UtcNow;
            int days = Settings.CacheRetentionDays;
            TimeSpan retention = TimeSpan.FromDays(days);
            int expired = history.RemoveAll(item => !item.IsPinnedEntry && now - item.At.ToUniversalTime() > retention);
            if (expired > 0) drawer.ResetRecentSelection();

            var activePaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var item in history)
                if (item.Kind == ClipKind.Image) activePaths.Add(Path.Combine(SyncTemp.Store.Dir, item.TempName));
            SyncTemp.Store.RunAutomaticCleanup(activePaths, days, now);
        }

        void CopyToClipboard(ClipItem item, bool stripMarkdown)
        {
            WriteClipboard(item, stripMarkdown);
        }

        void SendItem(ClipItem item, RemoteDevice dev)
        {
            string tid = dev == null ? "" : (dev.Id ?? "");
            string tname = dev == null ? "" : (dev.Name ?? "");
            if (item.Kind == ClipKind.Text) sync.PushText(item.Text, tid, tname);
            else sync.PushImage(item.Png, tid, tname);
        }

        void HandleExternalDrop(IDataObject data, RemoteDevice dev)
        {
            try
            {
                if (data.GetDataPresent(DataFormats.FileDrop))
                {
                    var files = data.GetData(DataFormats.FileDrop) as string[];
                    if (files != null)
                        foreach (var f in files)
                        {
                            byte[] png = TryLoadImageFile(f);
                            if (png == null) continue;
                            AddHistory(new ClipItem { Kind = ClipKind.Image, Png = png, IsLocal = true, Device = sync.DeviceName, DeviceId = sync.DeviceId, Platform = "windows" });
                            // Falbe re-review #4: when dev == null, route through sync.PushImage(png) so offline sticky target stages & notifies!
                            if (dev == null) sync.PushImage(png);
                            else sync.PushImage(png, dev.Id ?? "", dev.Name ?? "");
                        }
                    return;
                }
                if (data.GetDataPresent(DataFormats.UnicodeText))
                {
                    string text = data.GetData(DataFormats.UnicodeText) as string;
                    if (!string.IsNullOrWhiteSpace(text))
                    {
                        AddHistory(new ClipItem { Kind = ClipKind.Text, Text = text, IsLocal = true, Device = sync.DeviceName, DeviceId = sync.DeviceId, Platform = "windows", Secret = SecretDetector.LooksSecret(text) });
                        if (dev == null) sync.PushText(text);
                        else sync.PushText(text, dev.Id ?? "", dev.Name ?? "");
                    }
                    return;
                }
                var bmp = data.GetData(DataFormats.Bitmap) as BitmapSource;
                if (bmp != null)
                {
                    byte[] png = ClipboardWatcher.EncodePng(bmp);
                    AddHistory(new ClipItem { Kind = ClipKind.Image, Png = png, IsLocal = true, Device = sync.DeviceName, DeviceId = sync.DeviceId, Platform = "windows" });
                    if (dev == null) sync.PushImage(png);
                    else sync.PushImage(png, dev.Id ?? "", dev.Name ?? "");
                }
            }
            catch (Exception ex) { Trace.Write("drop failed: " + ex.Message); }
        }

        static byte[] TryLoadImageFile(string path)
        {
            try
            {
                string ext = (Path.GetExtension(path) ?? "").ToLowerInvariant();
                if (ext != ".png" && ext != ".jpg" && ext != ".jpeg" && ext != ".bmp" && ext != ".gif" && ext != ".tif" && ext != ".tiff") return null;
                var fi = new FileInfo(path);
                if (!fi.Exists || fi.Length > 10 * 1024 * 1024) return null;
                if (ext == ".png") return File.ReadAllBytes(path);
                var dec = BitmapDecoder.Create(new Uri(path), BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                return ClipboardWatcher.EncodePng(dec.Frames[0]);
            }
            catch (Exception) { return null; }
        }

        // ------------------------------------------------------------------ OTP: concealed auto-copy, 60s burn

        void HandleOtp(RemoteClip c)
        {
            string code = (c.Text ?? "").Trim();
            if (code.Length == 0) return;
            int ttl = Feedback.OtpSeconds(c.TtlSeconds);
            bool auto = Settings.Get("otp.autoCopy", true);
            if (!auto && Privacy.Mode != SyncFeedbackMode.Capsule) return;

            otpBurn.Stop();
            otpCode = code;
            otpCopied = false;
            if (auto) otpCopied = CopyOtp(code);

            var mode = Privacy.Mode;
            if (mode == SyncFeedbackMode.Capsule)
            {
                toast.Present(PreferredZone(), code, c.Device, ttl, otpCopied, Privacy.ShowPlaintextOtpInToast);
                topGlow.Trigger(Privacy.GlowScreens, cfg.GlowBarWidthDip, cfg.GlowLineWidthDip, cfg.TopCenterPct);
            }
            else
            {
                toast.Dismiss();
                if (mode == SyncFeedbackMode.BreathOnly)
                {
                    topGlow.Trigger(Privacy.GlowScreens, cfg.GlowBarWidthDip, cfg.GlowLineWidthDip, cfg.TopCenterPct);
                    if (!drawer.IsOpen)
                    {
                        foreach (var h in handles) h.SetUnread(true);
                        SetTrayBadge(true);
                    }
                }
            }
            otpBurn.Interval = TimeSpan.FromSeconds(ttl);
            otpBurn.Start();
        }

        static bool CopyOtp(string code)
        {
            return SecureClipboard.WriteText(code, true, 0);
        }

        void BurnOtp()
        {
            otpBurn.Stop();
            string code = otpCode;
            otpCode = null;
            toast.Dismiss();
            if (code == null || !otpCopied) return;
            try
            {
                if (Clipboard.ContainsText() && Clipboard.GetText() == code)
                {
                    ClipboardWatcher.IgnoreNext();
                    Clipboard.Clear();
                }
            }
            catch (Exception) { }
            otpCopied = false;
        }

        // ------------------------------------------------------------------ tray menu

        void SetUpTray()
        {
            tray.Icon = TrayIcon;
            tray.Text = "PolaClip 拍立贴 " + AppVersionInfo.VersionDisplay;
            tray.Visible = true;
            tray.MouseClick += (s, e) => { if (e.Button == Forms.MouseButtons.Left) ToggleDrawer(); };

            var menu = new Forms.ContextMenuStrip();
            Action<string, Action> add = (text, act) => menu.Items.Add(text, null, delegate { act(); });
            add("打开 / 收起拍立得暗盒   Ctrl+Alt+P", ToggleDrawer);
            pinItem = new Forms.ToolStripMenuItem("锁钉常驻（Pin）") { CheckOnClick = false };
            pinItem.Click += delegate { Dispatch(() => { if (!drawer.IsOpen) OpenAtDefaultZone(); drawer.TogglePinned(); }); };
            menu.Items.Add(pinItem);
            menu.Items.Add(new Forms.ToolStripSeparator());
            add("设置…（外观 / 触发 / 隐私）", () => Dispatch(() => SettingsWindow.ShowSingleton(this, 0)));
            add("跨设备 E2EE 同步 / 配对…", () => Dispatch(() => SettingsWindow.ShowSingleton(this, 2)));
            add("重新观看引导教程", () => Dispatch(() => OnboardingGuideWindow.ShowManual(this, 0)));
            add("查看本版更新亮点", () => Dispatch(() => WhatsNewWindow.Show(this, true)));
            updateItem = new Forms.ToolStripMenuItem("检查软件更新…");
            updateItem.Click += delegate { Dispatch(() => UpdateWindow.ShowSingleton(this, !AppUpdaterHost.Shared.HasUpdate)); };
            menu.Items.Add(updateItem);
            var outboundItem = new Forms.ToolStripMenuItem("将本机复制同步到其他设备");
            outboundItem.Click += delegate { Privacy.OutboundSyncEnabled = !Privacy.OutboundSyncEnabled; outboundItem.Checked = Privacy.OutboundSyncEnabled; };
            menu.Items.Add(outboundItem);
            edgeItem = new Forms.ToolStripMenuItem("启用边缘触发条") { Checked = Settings.Get("edge.enabled", true) };
            edgeItem.Click += delegate
            {
                bool on = !Settings.Get("edge.enabled", true);
                Settings.Set("edge.enabled", on);
                Dispatch(RebuildHandles);
            };
            menu.Items.Add(edgeItem);
            captureItem = new Forms.ToolStripMenuItem("防投屏隐藏窗口（会议投屏时开启）") { Checked = Privacy.ExcludeFromCapture };
            captureItem.Click += delegate
            {
                Privacy.ExcludeFromCapture = !Privacy.ExcludeFromCapture;
                Dispatch(RefreshCaptureProtection);
            };
            menu.Items.Add(captureItem);
            loginItem = new Forms.ToolStripMenuItem("开机自动启动");
            loginItem.Click += delegate
            {
                try { Settings.OpensAtLogin = !Settings.OpensAtLogin; } catch (Exception) { }
                loginItem.Checked = Settings.OpensAtLogin;
            };
            menu.Items.Add(loginItem);
            menu.Opening += delegate
            {
                try { loginItem.Checked = Settings.OpensAtLogin; } catch (Exception) { }
                pinItem.Checked = drawer.Pinned;
                edgeItem.Checked = Settings.Get("edge.enabled", true);
                captureItem.Checked = Privacy.ExcludeFromCapture;
                outboundItem.Checked = Privacy.OutboundSyncEnabled;
                RefreshUpdateMenuItem();
            };
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add(new Forms.ToolStripMenuItem("PolaClip " + AppVersionInfo.VersionDisplay) { Enabled = false });
            add("退出 PolaClip", () => Application.Current.Shutdown());
            tray.ContextMenuStrip = menu;
        }
    }

    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            // Self-test CLI hook for real Windows CNG bcrypt.dll AES-256-GCM verification
            if (args != null && args.Length > 0 && args[0] == "--selftest-crypto")
            {
                string detail;
                bool ok = V3SelfTest.Run(out detail);
                try { File.WriteAllText(Path.Combine(Path.GetTempPath(), "polaclip-selftest.txt"), (ok ? "PASS: " : "FAIL: ") + detail); }
                catch (Exception) { }
                Environment.Exit(ok ? 0 : 1);
                return;
            }

            if (args != null && args.Length >= 2 && args[0] == "--dump-ui")
            {
                string outDir = args[1];
                Screens.Init();
                var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                int exitCode = 1;
                app.Startup += delegate
                {
                    Controller c = null;
                    try
                    {
                        c = new Controller();
                        SettingsWindow.DumpAuditScreenshots(c, outDir);
                        exitCode = 0;
                    }
                    catch (Exception ex)
                    {
                        try { Directory.CreateDirectory(outDir); File.WriteAllText(Path.Combine(outDir, "error.txt"), ex.ToString()); } catch (Exception) { }
                        exitCode = 1;
                    }
                    finally
                    {
                        if (c != null) try { c.Shutdown(); } catch (Exception) { }
                        app.Shutdown(exitCode);
                    }
                };
                app.Run();
                Environment.Exit(exitCode);
                return;
            }

#if DEBUG
            if (args != null && args.Length > 0 && args[0] == "--selftest-ui")
            {
                Screens.Init();
                var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                string result = "FAIL: did not run";
                app.DispatcherUnhandledException += (s, e) => { result = "FAIL_DISPATCHER: " + e.Exception; e.Handled = true; app.Shutdown(1); };
                app.Startup += delegate
                {
                    Controller c = null;
                    try
                    {
                        c = new Controller();
                        result = c.RunUiSelfTest();
                        File.WriteAllText(Path.Combine(Path.GetTempPath(), "polaclip-uiselftest.txt"), result);
                        c.Shutdown();
                        app.Shutdown(0);
                    }
                    catch (Exception ex)
                    {
                        result = "FAIL: " + ex;
                        try { File.WriteAllText(Path.Combine(Path.GetTempPath(), "polaclip-uiselftest.txt"), result); } catch (Exception) { }
                        if (c != null) try { c.Shutdown(); } catch (Exception) { }
                        app.Shutdown(1);
                    }
                };
                int code = app.Run();
                Environment.Exit(code);
                return;
            }

#endif
            bool openSettingsOnStart = args != null && args.Any(a => string.Equals(a, "--settings", StringComparison.OrdinalIgnoreCase));
            bool first;
            // Falbe audit #6: session-scoped Local\ mutex
            using (var mutex = new Mutex(true, @"Local\PolaClipSingleInstance", out first))
            {
                if (!first) return;
                Screens.Init();
                var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                app.DispatcherUnhandledException += (s, e) => { Log(e.Exception); e.Handled = true; };
                AppDomain.CurrentDomain.UnhandledException += (s, e) => Log(e.ExceptionObject as Exception);
                Controller controller = null;
                app.Startup += delegate
                {
                    try
                    {
                        controller = new Controller();
                        if (openSettingsOnStart) controller.ShowSettings(0);
                    }
                    catch (Exception ex)
                    {
                        Log(ex);
                        try
                        {
                            MessageBox.Show("PolaClip 启动失败：\n" + ex.Message + "\n\n详细日志已写入：%APPDATA%\\PolaClip\\error.log",
                                "PolaClip 启动失败", MessageBoxButton.OK, MessageBoxImage.Error);
                        }
                        catch (Exception) { }
                        app.Shutdown(1);
                    }
                };
                app.Exit += delegate { if (controller != null) controller.Shutdown(); };
                app.Run();
            }
        }

        static void Log(Exception e)
        {
            try
            {
                Directory.CreateDirectory(Settings.Dir);
                File.AppendAllText(Path.Combine(Settings.Dir, "error.log"), DateTime.Now.ToString("s") + " " + e + Environment.NewLine);
            }
            catch (Exception) { }
        }
    }
}
