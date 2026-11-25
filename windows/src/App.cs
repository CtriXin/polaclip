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
    /// Ties everything together: tray icon, the pointer poller that drives the zipper gesture, the edge handles,
    /// the Polaroid drawer, the clipboard watcher and the CrossSync engine.
    sealed class Controller
    {
        const int MaxHistory = 30;

        readonly List<ClipItem> history = new List<ClipItem>();        // newest first, memory only
        readonly List<EdgeHandleWindow> handles = new List<EdgeHandleWindow>();
        readonly DrawerWindow drawer = new DrawerWindow();
        readonly OtpToast toast = new OtpToast();
        readonly CapsuleToast capsule = new CapsuleToast();
        readonly ClipboardWatcher watcher;
        readonly ZipperGesture zipper = new ZipperGesture(new ZipperConfig());
        readonly DispatcherTimer poll = new DispatcherTimer(DispatcherPriority.Render);
        readonly Stopwatch clock = Stopwatch.StartNew();
        readonly Forms.NotifyIcon tray = new Forms.NotifyIcon();
        readonly DispatcherTimer otpBurn = new DispatcherTimer();
        readonly CrossSync sync = CrossSync.Instance;

        EdgeConfig cfg = EdgeConfig.Load();
        List<EdgeZone> zones = new List<EdgeZone>();
        EdgeZone candidate, active;
        bool adjust;
        int tickCount;
        string otpCode;
        bool otpCopied;
        Forms.ToolStripMenuItem pinItem, edgeItem, loginItem;
        System.Drawing.Icon badgedIcon;
        bool trayBadge;

        public System.Drawing.Icon TrayIcon { get; private set; }

        public Controller()
        {
            try { TrayIcon = System.Drawing.Icon.ExtractAssociatedIcon(System.Reflection.Assembly.GetEntryAssembly().Location); }
            catch (Exception) { TrayIcon = System.Drawing.SystemIcons.Application; }

            drawer.GetHistory = () => history;
            drawer.GetDevices = () => sync.OnlineDevices.Where(d => !IsSelf(d)).ToList();
            drawer.CopyItem = CopyToClipboard;
            drawer.SendItem = SendItem;
            drawer.DropExternal = HandleExternalDrop;
            drawer.FindItem = id => history.FirstOrDefault(i => i.Id == id);
            drawer.OpenSettings = () => SettingsWindow.ShowSingleton(this, 0);
            drawer.PinnedChanged = on => { if (pinItem != null) pinItem.Checked = on; };

            watcher = new ClipboardWatcher(ToggleDrawer);
            watcher.OnText = text => Dispatch(() => HandleLocalText(text));
            watcher.OnImage = png => Dispatch(() => HandleLocalImage(png));

            // Startup, on the UI thread: wipe stale temp images and wrap a legacy plaintext token in DPAPI.
            SyncTemp.Store.Clean();
            sync.MigrateTokenOnStartup();
            sync.OnRemote = c => Dispatch(() => HandleRemote(c));
            sync.Changed += delegate { Dispatch(drawer.Refresh); };
            // The host disconnected this device: sync is already stopped (no auto-reconnect). Say so discreetly — the
            // status is also in Settings -> 跨设备同步. BreathOnly / Silent show nothing on screen.
            sync.OnRevoked = status => Dispatch(() =>
            {
                if (Privacy.Mode == SyncFeedbackMode.Capsule)
                    capsule.Present(PreferredZone(), SyncProtocol.RevokedStatus, 2600);
            });
            sync.StartIfEnabled();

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

            poll.Interval = TimeSpan.FromMilliseconds(1000.0 / 60);
            poll.Tick += delegate { Tick(); };
            poll.Start();

            Microsoft.Win32.SystemEvents.DisplaySettingsChanged += delegate { Dispatch(RebuildHandles); };

            if (!Settings.Get("welcomed"))
            {
                Settings.Set("welcomed", true);
                SetUpFirstRun();
            }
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
            sync.Stop();
            watcher.Dispose();
            foreach (var h in handles) h.Close();
            drawer.Close(true);
            toast.Dismiss();
            capsule.Dismiss();
            SyncTemp.Store.Clean();
            tray.Visible = false;
            tray.Dispose();
        }

        // ------------------------------------------------------------------ first run

        void SetUpFirstRun()
        {
            After(1.0, delegate
            {
                tray.BalloonTipTitle = "PolaClip";
                tray.BalloonTipText = "把鼠标贴到屏幕左边缘的细条上，自上而下轻拉一下，拍立得抽屉就会滑出。也可按 Ctrl+Alt+P。";
                tray.ShowBalloonTip(6000);
                OpenAtDefaultZone();
            });
        }

        static void After(double seconds, Action action)
        {
            var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
            t.Tick += delegate { t.Stop(); action(); };
            t.Start();
        }

        // ------------------------------------------------------------------ edge handles + zipper

        public void ApplyEdgeConfig(EdgeConfig next)
        {
            cfg = next;
            RebuildHandles();
        }

        public void SetAdjustMode(bool on)
        {
            adjust = on;
            foreach (var h in handles) h.AdjustMode = on;
        }

        void RebuildHandles()
        {
            cfg = EdgeConfig.Load();
            foreach (var h in handles) h.Close();
            handles.Clear();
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

            EdgeZone hover = null;
            foreach (var z in zones)
                if (z.Hit.Contains(p.X, p.Y)) { hover = z; break; }
            if (hover != null && IsFullscreenApp(hover.Screen)) hover = null;

            // While a button is held inside a zone, let a possible OLE drag land on the handle (external-drag peek).
            foreach (var h in handles) h.SetHitTestable(down && h.Zone == hover);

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
            foreach (var h in handles) h.SetUnread(false);
            SetTrayBadge(false);
            drawer.OpenAt(zone, peek);
        }

        void OnExternalDrag(EdgeZone zone)
        {
            if (!drawer.IsOpen) OpenDrawer(zone, true);
        }

        /// Hotkey / tray: open on the screen under the pointer, docked to the configured side.
        void OpenAtDefaultZone()
        {
            var screen = Screens.UnderPointer();
            var side = cfg.Side == "right" ? EdgeSide.Right : EdgeSide.Left;
            OpenDrawer(cfg.MakeZone(screen, side, Screens.ScaleOf(screen)), false);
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

        // ------------------------------------------------------------------ clipboard in / out

        EdgeZone PreferredZone()
        {
            if (zones.Count > 0) return zones[0];
            var screen = Forms.Screen.PrimaryScreen;
            return cfg.MakeZone(screen, cfg.Side == "right" ? EdgeSide.Right : EdgeSide.Left, Screens.ScaleOf(screen));
        }

        void AddHistory(ClipItem item)
        {
            history.Insert(0, item);
            while (history.Count > MaxHistory) history.RemoveAt(history.Count - 1);
            drawer.Refresh();
        }

        void HandleLocalText(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return;
            var top = history.FirstOrDefault();
            if (top == null || !(top.IsLocal && top.Kind == ClipKind.Text && top.Text == text))
            {
                AddHistory(new ClipItem
                {
                    Kind = ClipKind.Text, Text = text, IsLocal = true, Device = sync.DeviceName, DeviceId = sync.DeviceId,
                    Platform = "windows", Secret = SecretDetector.LooksSecret(text)
                });
            }
            sync.PushText(text);
        }

        void HandleLocalImage(byte[] png)
        {
            AddHistory(new ClipItem { Kind = ClipKind.Image, Png = png, IsLocal = true, Device = sync.DeviceName, DeviceId = sync.DeviceId, Platform = "windows" });
            sync.PushImage(png);
            FeedbackLocalCapture();
        }

        // ------------------------------------------------------------------ discreet feedback (never opens the drawer)

        /// A screenshot / copied picture was taken in: the strip absorbs it with a 0.8 s pulse, plus (default tier)
        /// the "已收入拍立贴" capsule. No thumbnail, no text, no focus change.
        void FeedbackLocalCapture()
        {
            var mode = Privacy.Mode;
            if (mode == SyncFeedbackMode.Silent) return;
            foreach (var h in handles) h.PulseAbsorb();
            if (mode == SyncFeedbackMode.Capsule && !drawer.IsOpen)
                capsule.Present(PreferredZone(), Feedback.LocalCapsule, Feedback.LocalCapsuleMs);
        }

        /// Something arrived from another device: the 3 pt dot and the tray dot breathe; the default tier adds a
        /// sanitized capsule (device name + a fixed phrase only). The drawer is never opened by an arrival.
        void FeedbackRemoteArrival(string device, bool photo)
        {
            var mode = Privacy.Mode;
            if (mode == SyncFeedbackMode.Silent) return;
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

        /// The tray icon with a small blue dot. One HICON for the whole process lifetime (created once, on demand).
        static System.Drawing.Icon MakeBadgedIcon(System.Drawing.Icon baseIcon)
        {
            using (var bmp = new System.Drawing.Bitmap(baseIcon.ToBitmap()))
            using (var g = System.Drawing.Graphics.FromImage(bmp))
            {
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                int d = Math.Max(6, bmp.Width * 11 / 32);
                var r = new System.Drawing.Rectangle(bmp.Width - d - 1, bmp.Height - d - 1, d, d);
                using (var ring = new System.Drawing.SolidBrush(System.Drawing.Color.White)) g.FillEllipse(ring, r.X - 1, r.Y - 1, r.Width + 2, r.Height + 2);
                using (var fill = new System.Drawing.SolidBrush(System.Drawing.Color.FromArgb(0x2F, 0x6F, 0xEB))) g.FillEllipse(fill, r);
                return System.Drawing.Icon.FromHandle(bmp.GetHicon());
            }
        }

        void HandleRemote(RemoteClip c)
        {
            if (c.Kind == "otp") { HandleOtp(c); return; }

            var item = new ClipItem { Device = c.Device, DeviceId = c.DeviceId, Platform = c.Platform };
            if (c.Kind == "image" && c.Png != null) { item.Kind = ClipKind.Image; item.Png = c.Png; }
            else { item.Kind = ClipKind.Text; item.Text = c.Text ?? ""; item.Secret = SecretDetector.LooksSecret(item.Text); }
            AddHistory(item);

            // Real file for outbound drags, in the bounded SyncTemp LRU (never prematurely deleted while pinned).
            if (item.Kind == ClipKind.Image)
                try { SyncTemp.Store.Put(item.TempName, item.Png); } catch (Exception ex) { Trace.Write("synctemp put failed: " + ex.Message); }

            // P0 "non-clobbering": by default a remote clip only lands in the drawer; the local clipboard is left alone.
            if (!Settings.Get("sync.nonClobber", true)) WriteClipboard(item);

            // Zero auto-popup (DESIGN_SPEC §5): the drawer stays shut — only the discreet cues above fire.
            FeedbackRemoteArrival(item.Device, item.Kind == ClipKind.Image);
        }

        void WriteClipboard(ClipItem item)
        {
            ClipboardWatcher.IgnoreNext();
            try
            {
                if (item.Kind == ClipKind.Text) Clipboard.SetText(item.Text);
                else
                {
                    var bi = new BitmapImage();
                    bi.BeginInit();
                    bi.CacheOption = BitmapCacheOption.OnLoad;
                    bi.StreamSource = new MemoryStream(item.Png);
                    bi.EndInit();
                    bi.Freeze();
                    Clipboard.SetImage(bi);
                }
            }
            catch (Exception ex) { Trace.Write("clipboard write failed: " + ex.Message); }
        }

        void CopyToClipboard(ClipItem item)
        {
            WriteClipboard(item);
        }

        void SendItem(ClipItem item, RemoteDevice dev)
        {
            string tid = dev == null ? "" : (dev.Id ?? "");
            string tname = dev == null ? "" : (dev.Name ?? "");
            if (item.Kind == ClipKind.Text) sync.PushText(item.Text, tid, tname);
            else sync.PushImage(item.Png, tid, tname);
        }

        /// A file / image / text dragged in from another app: peek-drop to everyone, or to the port it landed on.
        void HandleExternalDrop(IDataObject data, RemoteDevice dev)
        {
            string tid = dev == null ? sync.StickyTargetId : (dev.Id ?? "");
            string tname = dev == null ? sync.StickyTargetName : (dev.Name ?? "");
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
                            sync.PushImage(png, tid, tname);
                        }
                    return;
                }
                if (data.GetDataPresent(DataFormats.UnicodeText))
                {
                    string text = data.GetData(DataFormats.UnicodeText) as string;
                    if (!string.IsNullOrWhiteSpace(text))
                    {
                        AddHistory(new ClipItem { Kind = ClipKind.Text, Text = text, IsLocal = true, Device = sync.DeviceName, DeviceId = sync.DeviceId, Platform = "windows", Secret = SecretDetector.LooksSecret(text) });
                        sync.PushText(text, tid, tname);
                    }
                    return;
                }
                var bmp = data.GetData(DataFormats.Bitmap) as BitmapSource;
                if (bmp != null)
                {
                    byte[] png = ClipboardWatcher.EncodePng(bmp);
                    AddHistory(new ClipItem { Kind = ClipKind.Image, Png = png, IsLocal = true, Device = sync.DeviceName, DeviceId = sync.DeviceId, Platform = "windows" });
                    sync.PushImage(png, tid, tname);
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

        // ------------------------------------------------------------------ OTP: auto-copy, toast, 60 s burn (never in history)

        void HandleOtp(RemoteClip c)
        {
            string code = (c.Text ?? "").Trim();
            if (code.Length == 0) return;
            int ttl = Feedback.OtpSeconds(c.TtlSeconds);
            bool auto = Settings.Get("otp.autoCopy", true);
            // Without auto-copy the toast is the only way to use the code: no toast tier → nothing to act on, so drop it.
            if (!auto && Privacy.Mode != SyncFeedbackMode.Capsule) return;

            otpBurn.Stop();
            otpCode = code;
            otpCopied = false;
            if (auto) otpCopied = CopyOtp(code);

            // The code itself never goes into history. The cue depends on the privacy tier:
            //   Capsule → toast with a sentence (digits only if opted in), BreathOnly → dots only, Silent → nothing.
            var mode = Privacy.Mode;
            if (mode == SyncFeedbackMode.Capsule)
            {
                toast.Present(PreferredZone(), code, c.Device, ttl, otpCopied, Privacy.ShowPlaintextOtpInToast);
                Sounds.Tink();
            }
            else
            {
                toast.Dismiss();
                if (mode == SyncFeedbackMode.BreathOnly && !drawer.IsOpen)
                {
                    foreach (var h in handles) h.SetUnread(true);
                    SetTrayBadge(true);
                }
            }
            otpBurn.Interval = TimeSpan.FromSeconds(ttl);
            otpBurn.Start();
        }

        static bool CopyOtp(string code)
        {
            ClipboardWatcher.IgnoreNext();
            try
            {
                var data = new DataObject();
                data.SetText(code, TextDataFormat.UnicodeText);
                // keep it out of Windows clipboard history / cloud clipboard / other clipboard managers
                data.SetData("ExcludeClipboardContentFromMonitorProcessing", new MemoryStream(new byte[] { 1, 0, 0, 0 }));
                data.SetData("CanIncludeInClipboardHistory", new MemoryStream(new byte[] { 0, 0, 0, 0 }));
                data.SetData("CanUploadToCloudClipboard", new MemoryStream(new byte[] { 0, 0, 0, 0 }));
                Clipboard.SetDataObject(data, true);
                return true;
            }
            catch (Exception ex) { Trace.Write("otp copy failed: " + ex.Message); return false; }
        }

        /// Time is up (or the toast was clicked): wipe the code from the clipboard if it is still the one we put there.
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

        // ------------------------------------------------------------------ tray

        void SetUpTray()
        {
            tray.Icon = TrayIcon;
            tray.Text = "PolaClip";
            tray.Visible = true;
            tray.MouseClick += (s, e) => { if (e.Button == Forms.MouseButtons.Left) ToggleDrawer(); };

            var menu = new Forms.ContextMenuStrip();
            Action<string, Action> add = (text, act) => menu.Items.Add(text, null, delegate { act(); });
            add("打开 / 收起抽屉   Ctrl+Alt+P", ToggleDrawer);
            pinItem = new Forms.ToolStripMenuItem("锁钉常驻（Pin）") { CheckOnClick = false };
            pinItem.Click += delegate { Dispatch(() => { if (!drawer.IsOpen) OpenAtDefaultZone(); drawer.TogglePinned(); }); };
            menu.Items.Add(pinItem);
            menu.Items.Add(new Forms.ToolStripSeparator());
            add("设置…（侧边触发 / 偏好）", () => Dispatch(() => SettingsWindow.ShowSingleton(this, 0)));
            add("跨设备同步 / 配对…", () => Dispatch(() => SettingsWindow.ShowSingleton(this, 1)));
            edgeItem = new Forms.ToolStripMenuItem("启用侧边触发条") { Checked = Settings.Get("edge.enabled", true) };
            edgeItem.Click += delegate
            {
                bool on = !Settings.Get("edge.enabled", true);
                Settings.Set("edge.enabled", on);
                Dispatch(RebuildHandles);
            };
            menu.Items.Add(edgeItem);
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
            };
            menu.Items.Add(new Forms.ToolStripSeparator());
            add("退出 PolaClip", () => Application.Current.Shutdown());
            tray.ContextMenuStrip = menu;
        }
    }

    static class Program
    {
        [STAThread]
        static void Main()
        {
            bool first;
            // Own mutex name: Clipline / Pegline can run at the same time.
            using (var mutex = new Mutex(true, @"Global\PolaClipSingleInstance", out first))
            {
                if (!first) return;
                Screens.Init();
                var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                // A slip in one gesture must not take the whole app down.
                app.DispatcherUnhandledException += (s, e) => { Log(e.Exception); e.Handled = true; };
                AppDomain.CurrentDomain.UnhandledException += (s, e) => Log(e.ExceptionObject as Exception);
                Controller controller = null;
                app.Startup += delegate { controller = new Controller(); };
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
