using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace PolaClip
{
    /// The floating Polaroid side drawer: online device ports on top, a stream of film prints below.
    /// Never takes focus (WS_EX_NOACTIVATE), so the app you were typing in keeps its caret.
    sealed class DrawerWindow : ScreenWindow
    {
        public const double WidthDip = 372;
        const double MarginDip = 10;
        const double ShadowPad = 18;

        // ---- wiring supplied by the controller ----
        public Func<IList<ClipItem>> GetHistory;
        public Func<IList<RemoteDevice>> GetDevices;
        public Action<ClipItem> CopyItem;
        public Action<ClipItem, RemoteDevice> SendItem;                 // device == null → everyone
        public Action<IDataObject, RemoteDevice> DropExternal;          // external drag landed on the drawer / a port
        public Func<long, ClipItem> FindItem;
        public Action OpenSettings;
        public Action<bool> PinnedChanged;

        Theme theme = Theme.Current();
        readonly Border panel = new Border();
        readonly Grid layout = new Grid();
        readonly StackPanel ports = new StackPanel { Orientation = Orientation.Horizontal };
        readonly StackPanel portsHost = new StackPanel { Margin = new Thickness(14, 2, 14, 4) };
        readonly StackPanel stream = new StackPanel();
        readonly ScrollViewer scroller = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        readonly Border dropOverlay = new Border { Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        readonly TextBlock dropText = new TextBlock();
        readonly TextBlock targetHint = new TextBlock { FontSize = 11, Visibility = Visibility.Collapsed };
        readonly TextBlock pinGlyph = new TextBlock();
        readonly ScaleTransform panelScale = new ScaleTransform(1, 1);
        readonly TranslateTransform panelShift = new TranslateTransform();
        readonly DispatcherTimer closeTimer = new DispatcherTimer();
        readonly DropShadowEffect shadow = new DropShadowEffect { Color = Colors.Black, ShadowDepth = 4, Direction = 270 };
        CardFactory cards;
        IntPtr hwnd;

        public bool IsOpen { get; private set; }
        public bool Pinned { get; private set; }
        public EdgeZone Zone { get; private set; }
        /// Pointer left the drawer's safe zone at this time (null while inside).
        DateTime? leftAt;
        bool dragging;
        bool visited;
        DateTime openedAt;
        bool escWasDown;
        string filterKey = "";
        int animToken;

        public DrawerWindow()
        {
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            ShowActivated = false;
            Topmost = true;
            AllowDrop = true;
            Focusable = false;
            Title = "PolaClip";

            panel.RenderTransformOrigin = new Point(0, 0.5);
            var tg = new TransformGroup();
            tg.Children.Add(panelScale);
            tg.Children.Add(panelShift);
            panel.RenderTransform = tg;
            panel.Margin = new Thickness(ShadowPad);
            panel.Effect = shadow;
            panel.ClipToBounds = false;

            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            layout.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var inner = new Grid();
            inner.Children.Add(layout);
            inner.Children.Add(dropOverlay);
            panel.Child = inner;
            Content = new Grid { Children = { panel } };

            portsHost.Children.Add(new ScrollViewer { HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, Content = ports });
            portsHost.Children.Add(targetHint);
            closeTimer.Tick += delegate { closeTimer.Stop(); if (!Pinned && !dragging) Close(false); };

            DragEnter += OnWindowDrag;
            DragOver += OnWindowDrag;
            DragLeave += delegate { dropOverlay.Visibility = Visibility.Collapsed; };
            Drop += (s, e) =>
            {
                dropOverlay.Visibility = Visibility.Collapsed;
                if (e.Data.GetDataPresent("PolaClipItem")) { e.Handled = true; return; }
                e.Handled = true;
                if (DropExternal != null) DropExternal(e.Data, null);
            };
            ApplyTheme();
        }

        // ------------------------------------------------------------------ window plumbing

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            hwnd = new WindowInteropHelper(this).Handle;
            Native.SetExStyle(hwnd, Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW, true);
            HwndSource.FromHwnd(hwnd).AddHook(delegate (IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled)
            {
                if (msg == Native.WM_MOUSEACTIVATE) { handled = true; return new IntPtr(Native.MA_NOACTIVATE); }
                return IntPtr.Zero;
            });
        }

        void ApplyTheme()
        {
            theme = Theme.Current();
            panel.Background = new LinearGradientBrush(theme.Panel, Color.FromArgb(theme.Panel.A, (byte)Math.Max(0, theme.Panel.R - 10), (byte)Math.Max(0, theme.Panel.G - 10), (byte)Math.Max(0, theme.Panel.B - 8)), 90);
            panel.BorderBrush = new SolidColorBrush(theme.PanelEdge);
            panel.BorderThickness = new Thickness(1);
            shadow.Opacity = theme.Dark ? 0.7 : 0.35;
            cards = new CardFactory(theme, OnCopyCard, OnCardSendMenu, OnDragState);
        }

        // ------------------------------------------------------------------ open / close

        /// Reveal the drawer on the zone's screen, docked to its edge and centered on the trigger strip.
        public void OpenAt(EdgeZone zone, bool peek)
        {
            if (IsOpen) { closeTimer.Stop(); leftAt = null; Rebuild(); return; }
            Zone = zone;
            ApplyTheme();
            Rebuild();

            double scale = zone.Scale;
            var wa = zone.Screen.WorkingArea;
            double heightDip = Math.Min(780, wa.Height / scale - 2 * MarginDip + 2 * ShadowPad);
            heightDip = Math.Max(420, heightDip);
            int wPx = (int)Math.Round((WidthDip + 2 * ShadowPad) * scale);
            int hPx = (int)Math.Round(heightDip * scale);
            int mPx = (int)Math.Round((MarginDip - ShadowPad) * scale);
            int x = zone.Side == EdgeSide.Left ? wa.Left + mPx : wa.Right - wPx - mPx;
            int centerY = zone.Hit.Top + zone.Hit.Height / 2;
            int y = Math.Max(wa.Top, Math.Min(wa.Bottom - hPx, centerY - hPx / 2));
            panel.RenderTransformOrigin = new Point(zone.Side == EdgeSide.Left ? 0 : 1, 0.5);
            Place(new System.Drawing.Rectangle(x, y, wPx, hPx));
            panel.Opacity = 0;
            if (!IsVisible) Show();
            Native.SetWindowPos(hwnd, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
            IsOpen = true;
            leftAt = null;
            visited = false;
            openedAt = DateTime.UtcNow;
            AnimateOpen(zone.Side);
            Sounds.Pop();
        }

        public void Close(bool immediate)
        {
            if (!IsOpen) return;
            closeTimer.Stop();
            IsOpen = false;
            leftAt = null;
            dropOverlay.Visibility = Visibility.Collapsed;
            if (immediate) { animToken++; Hide(); return; }
            AnimateClose(Zone == null ? EdgeSide.Left : Zone.Side);
        }

        public void TogglePinned()
        {
            SetPinned(!Pinned);
        }

        public void SetPinned(bool on)
        {
            Pinned = on;
            pinGlyph.Opacity = on ? 1.0 : 0.45;
            pinGlyph.Foreground = new SolidColorBrush(on ? Color.FromRgb(0x2F, 0x6F, 0xEB) : theme.Muted);
            if (on) closeTimer.Stop();
            var h = PinnedChanged;
            if (h != null) h(on);
        }

        void AnimateOpen(EdgeSide side)
        {
            int token = ++animToken;
            double dir = side == EdgeSide.Left ? -1 : 1;
            var start = DateTime.UtcNow;
            EventHandler tick = null;
            tick = delegate
            {
                if (token != animToken) { CompositionTarget.Rendering -= tick; return; }
                double t = Math.Min(1, (DateTime.UtcNow - start).TotalMilliseconds / 220.0);
                double p = EaseOutBack(t, 0.6);               // ~3% overshoot, then settles
                double c = Math.Max(0, Math.Min(1, t));
                panel.CornerRadius = new CornerRadius(2 + 24 * Math.Min(1, p));    // 2 dip edge strip → 26 dip floating panel
                panelScale.ScaleX = 0.90 + 0.10 * p;
                panelScale.ScaleY = 0.97 + 0.03 * p;
                panelShift.X = dir * 34 * (1 - p);
                panel.Opacity = Math.Min(1, c * 3);
                shadow.BlurRadius = 4 + 20 * c;
                if (t >= 1)
                {
                    CompositionTarget.Rendering -= tick;
                    panel.CornerRadius = new CornerRadius(26);
                    panelScale.ScaleX = panelScale.ScaleY = 1;
                    panelShift.X = 0;
                    panel.Opacity = 1;
                }
            };
            CompositionTarget.Rendering += tick;
        }

        void AnimateClose(EdgeSide side)
        {
            int token = ++animToken;
            double dir = side == EdgeSide.Left ? -1 : 1;
            var start = DateTime.UtcNow;
            EventHandler tick = null;
            tick = delegate
            {
                if (token != animToken) { CompositionTarget.Rendering -= tick; return; }
                double t = Math.Min(1, (DateTime.UtcNow - start).TotalMilliseconds / 160.0);
                double p = t * t;
                panelScale.ScaleX = 1 - 0.08 * p;
                panelShift.X = dir * 30 * p;
                panel.Opacity = 1 - p;
                panel.CornerRadius = new CornerRadius(26 - 20 * p);
                if (t >= 1)
                {
                    CompositionTarget.Rendering -= tick;
                    Hide();
                }
            };
            CompositionTarget.Rendering += tick;
        }

        static double EaseOutBack(double t, double c1)
        {
            double c3 = c1 + 1;
            double u = t - 1;
            return 1 + c3 * u * u * u + c1 * u * u;
        }

        // ------------------------------------------------------------------ pointer-driven dismissal

        /// Called at ~30 Hz by the controller. Handles Esc and "pointer left the drawer for a while".
        public void Tick(Native.POINT cursor)
        {
            if (!IsOpen) return;
            bool esc = (Native.GetAsyncKeyState(0x1B) & 0x8000) != 0;
            if (esc && !escWasDown) { escWasDown = true; Close(false); return; }
            escWasDown = esc;
            if (Pinned || dragging) { leftAt = null; return; }

            // 48 px safety buffer around the drawer, then a 700 ms grace period; moving back cancels
            int pad = (int)Math.Round(48 * Scale);
            var r = PixelBounds;
            r.Inflate(pad, pad);
            bool inside = r.Contains(cursor.X, cursor.Y);
            if (inside) { leftAt = null; visited = true; return; }
            // opened by shortcut / tray: stays until the pointer has visited it and left (or 5 s pass untouched)
            if (!visited) { if ((DateTime.UtcNow - openedAt).TotalSeconds > 5) Close(false); return; }
            if (leftAt == null) leftAt = DateTime.UtcNow;
            else if ((DateTime.UtcNow - leftAt.Value).TotalMilliseconds >= 700) Close(false);
        }

        // ------------------------------------------------------------------ content

        public void Refresh()
        {
            if (IsOpen) Rebuild();
        }

        void Rebuild()
        {
            layout.Children.Clear();
            var header = BuildHeader();
            Grid.SetRow(header, 0);
            layout.Children.Add(header);

            var devs = GetDevices == null ? new List<RemoteDevice>() : GetDevices().ToList();
            if (filterKey.Length > 0 && !devs.Any(d => d.Key == filterKey)) filterKey = "";
            BuildPorts(devs);
            string tn = Sticky(devs);
            targetHint.Text = tn == null ? "" : "➤ " + Loc.L("Sending only to ", "Enviando solo a ", "定向发送中：仅发给 ") + tn + Loc.L(" (right-click the port to cancel)", " (clic derecho para cancelar)", "（右键该设备口取消）");
            targetHint.Foreground = new SolidColorBrush(Color.FromRgb(0xD9, 0x77, 0x06));
            targetHint.Visibility = tn == null ? Visibility.Collapsed : Visibility.Visible;
            targetHint.Margin = new Thickness(2, 5, 0, 0);
            Grid.SetRow(portsHost, 1);
            layout.Children.Add(portsHost);

            stream.Children.Clear();
            var items = (GetHistory == null ? new List<ClipItem>() : GetHistory().ToList())
                .Where(i => filterKey.Length == 0 || i.DeviceKey == filterKey).ToList();
            if (items.Count == 0) stream.Children.Add(BuildEmpty());
            for (int i = 0; i < items.Count; i++)
                stream.Children.Add(cards.Build(items[i], i, true));
            if (scroller.Content != stream) scroller.Content = stream;
            scroller.Margin = new Thickness(0, 4, 0, 6);
            Grid.SetRow(scroller, 2);
            layout.Children.Add(scroller);

            var foot = new TextBlock
            {
                Text = Loc.L("Click copies  ·  drag out to any app  ·  drop on a port to send there", "Clic copia · arrastra a cualquier app", "点按复制  ·  拖到任意应用  ·  拖到设备口定向发送"),
                FontSize = 10.5, Foreground = new SolidColorBrush(theme.Muted), Margin = new Thickness(16, 2, 16, 12), TextTrimming = TextTrimming.CharacterEllipsis
            };
            Grid.SetRow(foot, 3);
            layout.Children.Add(foot);
        }

        string Sticky(List<RemoteDevice> devs)
        {
            var sync = CrossSync.Instance;
            if (string.IsNullOrEmpty(sync.StickyTargetId) && string.IsNullOrEmpty(sync.StickyTargetName)) return null;
            foreach (var d in devs) if (IsSticky(d)) return d.Name;
            return null;
        }

        static bool IsSticky(RemoteDevice d)
        {
            var sync = CrossSync.Instance;
            if (!string.IsNullOrEmpty(sync.StickyTargetId)) return string.Equals(sync.StickyTargetId, d.Id, StringComparison.OrdinalIgnoreCase);
            return !string.IsNullOrEmpty(sync.StickyTargetName) && string.Equals(sync.StickyTargetName, d.Name, StringComparison.OrdinalIgnoreCase);
        }

        FrameworkElement BuildHeader()
        {
            var g = new Grid { Margin = new Thickness(18, 16, 14, 6) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            // the 3 dip viewfinder dot of the trigger strip grows into the brand mark
            var brand = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            brand.Children.Add(new Ellipse { Width = 11, Height = 11, Fill = new LinearGradientBrush(Color.FromRgb(0xFF, 0xB8, 0x4D), Color.FromRgb(0xE5, 0x5B, 0x3C), 90), Margin = new Thickness(0, 2, 8, 0) });
            brand.Children.Add(new TextBlock { Text = "PolaClip", FontFamily = new FontFamily("Georgia"), FontWeight = FontWeights.Bold, FontSize = 19, Foreground = new SolidColorBrush(theme.Ink) });
            var sync = CrossSync.Instance;
            string st = sync.Enabled ? sync.StatusSummary : Loc.L("Sync off", "Sin sincronizar", "未开启同步");
            brand.Children.Add(new TextBlock { Text = "  " + st, FontSize = 11, Foreground = new SolidColorBrush(sync.State == SyncState.Connected ? Color.FromRgb(0x2E, 0xA0, 0x43) : theme.Muted), VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 3) });
            g.Children.Add(brand);

            var tools = new StackPanel { Orientation = Orientation.Horizontal };
            pinGlyph.Text = "📌";
            pinGlyph.FontSize = 15;
            pinGlyph.Opacity = Pinned ? 1.0 : 0.45;
            var pinBtn = ToolButton(pinGlyph, Loc.L("Keep open", "Fijar", "锁钉常驻（Pin）"));
            pinBtn.MouseLeftButtonUp += delegate { TogglePinned(); };
            tools.Children.Add(pinBtn);
            var gear = new TextBlock { Text = "⚙", FontSize = 17, Foreground = new SolidColorBrush(theme.Muted) };
            var gearBtn = ToolButton(gear, Loc.L("Settings", "Ajustes", "设置"));
            gearBtn.MouseLeftButtonUp += delegate { if (OpenSettings != null) OpenSettings(); };
            tools.Children.Add(gearBtn);
            Grid.SetColumn(tools, 1);
            g.Children.Add(tools);
            return g;
        }

        Border ToolButton(UIElement glyph, string tip)
        {
            var b = new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Background = Brushes.Transparent, Cursor = Cursors.Hand, ToolTip = tip, Margin = new Thickness(2, 0, 0, 0) };
            var host = new Grid();
            host.Children.Add(glyph);
            if (glyph is FrameworkElement) { ((FrameworkElement)glyph).HorizontalAlignment = HorizontalAlignment.Center; ((FrameworkElement)glyph).VerticalAlignment = VerticalAlignment.Center; }
            b.Child = host;
            var hover = new SolidColorBrush(Color.FromArgb(theme.Dark ? (byte)0x30 : (byte)0x22, 0x80, 0x80, 0x80));
            b.MouseEnter += delegate { b.Background = hover; };
            b.MouseLeave += delegate { b.Background = Brushes.Transparent; };
            return b;
        }

        // ---- device ports ----

        void BuildPorts(List<RemoteDevice> devs)
        {
            ports.Children.Clear();
            ports.Children.Add(MakePort(Loc.L("All", "Todos", "全部"), null, filterKey.Length == 0, false));
            foreach (var d in devs)
                ports.Children.Add(MakePort(DeviceStyle.Glyph(d.Platform, d.Name) + " " + d.Name, d, d.Key == filterKey, IsSticky(d)));
            if (devs.Count == 0)
                ports.Children.Add(new TextBlock { Text = Loc.L("  no other devices online", "  sin otros dispositivos", "  暂无其他在线设备"), FontSize = 11.5, Foreground = new SolidColorBrush(theme.Muted), VerticalAlignment = VerticalAlignment.Center });
        }

        FrameworkElement MakePort(string label, RemoteDevice dev, bool selected, bool target)
        {
            Color accent = dev == null ? Color.FromRgb(0x6B, 0x72, 0x80) : DeviceStyle.Strip(dev.Platform, dev.Name);
            if (accent == Colors.White) accent = Color.FromRgb(0x9C, 0xA3, 0xAF);
            var text = new TextBlock { Text = (target ? "➤ " : "") + label, FontSize = 12.5, FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal, Foreground = selected ? Brushes.White : new SolidColorBrush(theme.Ink) };
            var chip = new Border
            {
                CornerRadius = new CornerRadius(15), Padding = new Thickness(12, 5, 12, 5), Margin = new Thickness(0, 0, 7, 0), Cursor = Cursors.Hand, AllowDrop = true,
                Background = selected ? new SolidColorBrush(Darken(accent)) : new SolidColorBrush(theme.Paper),
                BorderBrush = new SolidColorBrush(target ? Color.FromRgb(0xD9, 0x77, 0x06) : accent), BorderThickness = new Thickness(target ? 2 : 1),
                Child = text
            };
            chip.MouseLeftButtonUp += delegate
            {
                filterKey = dev == null || dev.Key == filterKey ? "" : dev.Key;
                Rebuild();
            };
            if (dev != null)
            {
                chip.MouseRightButtonUp += delegate
                {
                    var sync = CrossSync.Instance;
                    if (IsSticky(dev)) { sync.StickyTargetId = ""; sync.StickyTargetName = ""; }
                    else { sync.StickyTargetId = dev.Id ?? ""; sync.StickyTargetName = dev.Name ?? ""; }
                    Rebuild();
                };
                var baseBg = chip.Background;
                chip.DragEnter += (s, e) => { chip.Background = new SolidColorBrush(Color.FromArgb(0x55, accent.R, accent.G, accent.B)); e.Effects = DragDropEffects.Copy; e.Handled = true; };
                chip.DragOver += (s, e) => { e.Effects = DragDropEffects.Copy; e.Handled = true; };
                chip.DragLeave += (s, e) => { chip.Background = baseBg; e.Handled = true; };
                chip.Drop += (s, e) =>
                {
                    e.Handled = true;
                    chip.Background = baseBg;
                    // dropping a print on a device port sends it to that device only
                    if (e.Data.GetDataPresent("PolaClipItem"))
                    {
                        long id;
                        string raw = e.Data.GetData("PolaClipItem") as string;
                        if (long.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out id) && FindItem != null)
                        {
                            var item = FindItem(id);
                            if (item != null && SendItem != null) SendItem(item, dev);
                        }
                    }
                    else if (DropExternal != null) DropExternal(e.Data, dev);
                };
            }
            return chip;
        }

        static Color Darken(Color c)
        {
            return Color.FromRgb((byte)(c.R * 0.62), (byte)(c.G * 0.62), (byte)(c.B * 0.62));
        }

        FrameworkElement BuildEmpty()
        {
            var sp = new StackPanel { Margin = new Thickness(24, 40, 24, 30), HorizontalAlignment = HorizontalAlignment.Center };
            sp.Children.Add(new TextBlock { Text = "📷", FontSize = 34, HorizontalAlignment = HorizontalAlignment.Center, Opacity = 0.7 });
            sp.Children.Add(new TextBlock
            {
                Text = filterKey.Length == 0 ? Loc.L("No prints yet — copy something.", "Aún no hay fotos: copia algo.", "还没有照片，复制点什么吧")
                                              : Loc.L("Nothing from this device yet.", "Nada de este dispositivo.", "这台设备还没有新照片"),
                FontFamily = new FontFamily("Segoe Print, Ink Free, Segoe UI"), FontSize = 13, Foreground = new SolidColorBrush(theme.Muted), Margin = new Thickness(0, 8, 0, 0), TextAlignment = TextAlignment.Center
            });
            return sp;
        }

        // ------------------------------------------------------------------ drag & drop onto the drawer

        void OnWindowDrag(object sender, DragEventArgs e)
        {
            if (e.Data.GetDataPresent("PolaClipItem")) { e.Effects = DragDropEffects.None; e.Handled = true; return; }
            e.Effects = DragDropEffects.Copy;
            e.Handled = true;
            var sync = CrossSync.Instance;
            string tn = Sticky(GetDevices == null ? new List<RemoteDevice>() : GetDevices().ToList());
            dropText.Text = "⇩  " + Loc.L("Release to send to ", "Suelta para enviar a ", "松手即发送到 ") + (tn ?? Loc.L("all devices", "todos", "全部设备"));
            dropText.FontSize = 16; dropText.FontWeight = FontWeights.SemiBold; dropText.Foreground = new SolidColorBrush(theme.Ink);
            dropText.HorizontalAlignment = HorizontalAlignment.Center; dropText.VerticalAlignment = VerticalAlignment.Center;
            dropOverlay.Background = new SolidColorBrush(Color.FromArgb(0xCC, theme.Paper.R, theme.Paper.G, theme.Paper.B));
            dropOverlay.BorderBrush = new SolidColorBrush(Color.FromRgb(0x2F, 0x6F, 0xEB));
            dropOverlay.BorderThickness = new Thickness(2);
            dropOverlay.CornerRadius = new CornerRadius(26);
            dropOverlay.Child = dropText;
            dropOverlay.Visibility = Visibility.Visible;
        }

        // ------------------------------------------------------------------ card callbacks

        void OnCopyCard(ClipItem item, FrameworkElement card)
        {
            if (CopyItem != null) CopyItem(item);
            CardFactory.FlashStamp(card);
            Sounds.Tink();
            if (!Pinned)
            {
                // 800 ms later the drawer tucks away; another click inside that window restarts the clock (rapid multi-copy)
                closeTimer.Stop();
                closeTimer.Interval = TimeSpan.FromMilliseconds(800);
                closeTimer.Start();
            }
        }

        void OnCardSendMenu(ClipItem item)
        {
            var menu = new ContextMenu();
            var all = new MenuItem { Header = Loc.L("Send to all devices", "Enviar a todos", "发送给所有设备") };
            all.Click += delegate { if (SendItem != null) SendItem(item, null); };
            menu.Items.Add(all);
            var devs = GetDevices == null ? new List<RemoteDevice>() : GetDevices().ToList();
            foreach (var d in devs)
            {
                var dev = d;
                var mi = new MenuItem { Header = "➤ " + Loc.L("Only to ", "Solo a ", "仅发送给 ") + DeviceStyle.Glyph(d.Platform, d.Name) + " " + d.Name };
                mi.Click += delegate { if (SendItem != null) SendItem(item, dev); };
                menu.Items.Add(mi);
            }
            closeTimer.Stop();
            menu.Closed += delegate { };
            menu.IsOpen = true;
        }

        void OnDragState(bool on)
        {
            dragging = on;
            if (on) { closeTimer.Stop(); leftAt = null; }
        }
    }
}
