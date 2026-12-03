using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.IO;
using System.Threading;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace PolaClip
{
    sealed class HoverPreviewWindow : Window
    {
        readonly Border body = new Border();
        readonly StackPanel stack = new StackPanel();
        readonly TranslateTransform shift = new TranslateTransform(0, 0);
        int showGen;

        public HoverPreviewWindow()
        {
            WindowStyle = WindowStyle.None; AllowsTransparency = true; Topmost = true; ShowInTaskbar = false;
            ShowActivated = false; Focusable = false; IsHitTestVisible = false; Background = Brushes.Transparent;
            SizeToContent = SizeToContent.WidthAndHeight; MaxWidth = 460; MaxHeight = 380;
            body.Padding = new Thickness(12, 11, 12, 10);
            body.CornerRadius = new CornerRadius(10);
            body.Margin = new Thickness(10);
            body.RenderTransform = shift;
            body.Effect = new DropShadowEffect { Color = Colors.Black, BlurRadius = 18, ShadowDepth = 5, Direction = 270, Opacity = 0.24 };
            body.Child = stack;
            Content = body;
        }
        protected override void OnSourceInitialized(EventArgs e) { base.OnSourceInitialized(e); Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle); }
        public SizeD PrepareAndMeasure(ClipItem item, bool stripMarkdown)
        {
            stack.Children.Clear();
            Theme t = Theme.Current();
            body.Background = new SolidColorBrush(t.Paper);
            body.BorderBrush = new SolidColorBrush(t.PaperEdge);
            body.BorderThickness = new Thickness(1);
            string metaSize = "";
            if (item != null && item.Kind == ClipKind.Image && item.Png != null)
            {
                try
                {
                    var bi = new BitmapImage();
                    bi.BeginInit();
                    bi.CacheOption = BitmapCacheOption.OnLoad;
                    bi.StreamSource = new MemoryStream(item.Png);
                    bi.EndInit();
                    bi.Freeze();
                    metaSize = bi.PixelWidth + "×" + bi.PixelHeight + " · " + Math.Max(1, item.Png.Length / 1024) + " KB";
                    stack.Children.Add(new Image { Source = bi, MaxWidth = 420, MaxHeight = 290, Stretch = Stretch.Uniform });
                }
                catch (Exception) { }
            }
            else
            {
                string rawText = item == null ? "" : (item.Secret ? "CONFIDENTIAL · ••••••••••••" : (item.Text ?? ""));
                string text = (item != null && !item.Secret && stripMarkdown) ? MarkdownStripper.Strip(rawText) : rawText;
                metaSize = item != null && item.Secret ? "密钥 · 已遮挡" : text.Length.ToString("N0", CultureInfo.InvariantCulture) + " 字" + (stripMarkdown ? " · 已去 MD" : "");
                if (text.Length > 1200) text = text.Substring(0, 1200) + "…";
                stack.Children.Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, MaxWidth = 420, Foreground = new SolidColorBrush(t.Ink), FontFamily = ModernTheme.UiFont, FontSize = 12.8, LineHeight = 19 });
            }
            if (item != null)
            {
                string who = item.IsPinnedEntry
                    ? (string.IsNullOrEmpty(item.PinGroup) ? "常驻" : item.PinGroup)
                    : (item.IsLocal ? (string.IsNullOrEmpty(item.SourceApp) ? "本机" : item.SourceApp) : (string.IsNullOrEmpty(item.Device) ? "其他设备" : item.Device));
                stack.Children.Add(new Border
                {
                    Height = 0.75,
                    Background = ModernTheme.B(t.Rule),
                    Margin = new Thickness(0, 8, 0, 6)
                });
                var foot = new TextBlock
                {
                    Text = who + "  ·  " + item.At.ToString("HH:mm", CultureInfo.InvariantCulture) + (metaSize.Length > 0 ? "  ·  " + metaSize : ""),
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 10.5,
                    Foreground = ModernTheme.B(t.Muted)
                };
                stack.Children.Add(foot);
            }
            body.Measure(new Size(MaxWidth, MaxHeight));
            double w = Math.Max(140, Math.Min(MaxWidth, Math.Ceiling(body.DesiredSize.Width)));
            double h = Math.Max(56, Math.Min(MaxHeight, Math.Ceiling(body.DesiredSize.Height)));
            return new SizeD(w, h);
        }
        public SizeD PrepareAndMeasure(ClipItem item)
        {
            return PrepareAndMeasure(item, false);
        }
        public void PresentAtDip(Point screenDip)
        {
            int gen = ++showGen;
            UpdateLayout();
            Left = screenDip.X - 10;
            Top = screenDip.Y - 10;
            if (!IsVisible)
            {
                body.Opacity = 0;
                shift.Y = -5;
                Show();
            }
            Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle);
            var ease = new System.Windows.Media.Animation.CubicEase { EasingMode = System.Windows.Media.Animation.EasingMode.EaseOut };
            body.BeginAnimation(UIElement.OpacityProperty, new System.Windows.Media.Animation.DoubleAnimation(1.0, TimeSpan.FromMilliseconds(140)) { EasingFunction = ease });
            shift.BeginAnimation(TranslateTransform.YProperty, new System.Windows.Media.Animation.DoubleAnimation(0.0, TimeSpan.FromMilliseconds(140)) { EasingFunction = ease });
            if (gen != showGen) return;
        }
        public void Present(ClipItem item, Point screenDip)
        {
            PrepareAndMeasure(item, false);
            PresentAtDip(screenDip);
        }
        public void Dismiss()
        {
            int gen = ++showGen;
            if (!IsVisible) return;
            var anim = new System.Windows.Media.Animation.DoubleAnimation(0.0, TimeSpan.FromMilliseconds(95));
            anim.Completed += delegate { if (gen == showGen) Hide(); };
            body.BeginAnimation(UIElement.OpacityProperty, anim);
        }
        public void RefreshCaptureProtection() { if (IsVisible) Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle); }
    }

    /// Floating Polaroid tray (Top-center horizontal strip by default, or Left/Right side vertical drawer).
    /// Never activates or steals keyboard focus (WS_EX_NOACTIVATE), and is excluded from screen capture.
    sealed class DrawerWindow : ScreenWindow
    {
        public const double SideWidthDip = 376;
        const double GripWidthDip = 112.0;
        const double MarginDip = 10;
        const double ShadowPad = 18;

        // ---- callbacks wired by Controller ----
        public Func<IList<ClipItem>> GetHistory;
        public Func<IList<RemoteDevice>> GetDevices;
        public Func<PinboardStore> GetPinboard;
        public Func<EdgeConfig> GetConfig;
        public Action<EdgeConfig> ApplyConfig;
        StickyDropDockWindow stickyDock;
        bool stripHasCards;
        public Action ClearRecent;
        public Action<ClipItem, bool> CopyItem;                        // bool = stripMarkdown
        public Action<ClipItem, RemoteDevice> SendItem;                // device == null -> everyone
        public Action<IDataObject, RemoteDevice> DropExternal;
        public Func<long, ClipItem> FindItem;
        public Action OpenSettings;
        public Action OpenUpdateWindow;
        public Action<bool> PinnedChanged;
        public Action<ClipItem> RemoveHistoryItem;
        public Action<string> ShowToast;
        public Action<string> OnOcrRecognized;

        Theme theme = Theme.Current();
        ModernTheme mt = ModernTheme.Current();
        readonly Border panel = new Border();
        readonly Border topGlassRim = new Border { Height = 1, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false, Margin = new Thickness(18, 0, 18, 0) };
        readonly Border topGlassSheen = new Border { Height = 12, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false, CornerRadius = new CornerRadius(22, 22, 0, 0) };
        readonly Grid layout = new Grid();
        readonly ScrollViewer scroller = new ScrollViewer();
        readonly Border dropOverlay = new Border { Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        readonly TextBlock dropText = new TextBlock();
        readonly ScaleTransform panelScale = new ScaleTransform(1, 1);
        readonly TranslateTransform panelShift = new TranslateTransform();
        readonly DispatcherTimer closeTimer = new DispatcherTimer();
        readonly DispatcherTimer hoverTimer = new DispatcherTimer();
        readonly HoverPreviewWindow hoverPreview = new HoverPreviewWindow();
        readonly CardSelectionState selection = new CardSelectionState();
        readonly HashSet<long> recognizingIds = new HashSet<long>();
        readonly Dictionary<long, bool> markdownStripOverrides = new Dictionary<long, bool>();
        readonly Dictionary<long, int> prevSlotById = new Dictionary<long, int>();
        string prevSlotShelf = "";
        bool selectionMode;
        bool restorePinnedAfterSnip;
        EdgeZone restorePinnedZone;
        DispatcherTimer snipRestoreFallback;
        ClipItem hoverItem;
        FrameworkElement hoverCard;
        readonly DropShadowEffect shadow = new DropShadowEffect { Color = Colors.Black, ShadowDepth = 6, Direction = 270 };

        Border leftPageBtn, rightPageBtn, backToStartBtn;
        readonly Image chassisImage = new Image { IsHitTestVisible = false, Stretch = Stretch.Fill, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom };
        readonly Grid chassisCrop = new Grid { ClipToBounds = true, IsHitTestVisible = false };
        bool chassisFlashPulse;
        DispatcherTimer chassisFlashTimer;
        int unseenArrivalsWhileScrolled;
        double lastCardsOccupiedWidth;
        int lastVisibleItemCount;
        CardFactory cards;
        IntPtr hwnd;

        public bool IsOpen { get; private set; }
        public bool Pinned { get; private set; }
        public EdgeZone Zone { get; private set; }

        DateTime? leftAt;
        bool dragging;
        bool visited;
        bool menuOpen;
        DateTime openedAt;
        bool escWasDown;
        bool lbtnWasDown;
        string activeShelf = PinboardStore.RecentTabName;  // "最近" or Pinboard group name
        string filterDeviceKey = "";
        string filterKind = "all";                         // all | text | image | link | secret
        int animToken;
        // Smooth horizontal scrolling: wheel/page input moves an eased target offset.
        double scrollTarget = double.NaN;
        bool scrollAnimRunning;
        EventHandler scrollTick;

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

            var tg = new TransformGroup();
            tg.Children.Add(panelScale);
            tg.Children.Add(panelShift);
            panel.RenderTransform = tg;
            panel.Margin = new Thickness(ShadowPad);
            panel.Effect = shadow;
            panel.ClipToBounds = false;

            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            layout.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var inner = new Grid();
            inner.Children.Add(topGlassSheen);
            inner.Children.Add(topGlassRim);
            chassisCrop.Children.Add(chassisImage);
            RenderOptions.SetBitmapScalingMode(chassisImage, BitmapScalingMode.HighQuality);
            chassisCrop.SizeChanged += delegate { RefreshChassisArtwork(); };
            inner.Children.Add(chassisCrop);
            inner.Children.Add(layout);
            inner.Children.Add(dropOverlay);
            panel.Child = inner;
            Content = new Grid { Children = { panel } };

            PreviewMouseDown += delegate
            {
                hoverTimer.Stop();
                hoverPreview.Dismiss();
            };

            scroller.PreviewMouseWheel += OnScrollerMouseWheel;
            scroller.ScrollChanged += delegate
            {
                UpdatePageButtons();
                if (scroller.HorizontalOffset <= 12 && unseenArrivalsWhileScrolled > 0)
                {
                    unseenArrivalsWhileScrolled = 0;
                    Rebuild();
                }
            };

            closeTimer.Tick += delegate { closeTimer.Stop(); if (!Pinned && !dragging && !menuOpen) Close(false); };
            hoverTimer.Tick += delegate
            {
                hoverTimer.Stop();
                if (hoverItem != null && hoverCard != null && IsOpen && !dragging && !menuOpen)
                {
                    Point p = hoverCard.PointToScreen(new Point(hoverCard.ActualWidth / 2, hoverCard.ActualHeight));
                    double scale = (Zone == null || Zone.Scale <= 0) ? 1.0 : Zone.Scale;
                    var wa = Zone == null
                        ? new RectD(0, 0, SystemParameters.PrimaryScreenWidth, SystemParameters.PrimaryScreenHeight)
                        : new RectD(Zone.Screen.WorkingArea.Left / scale, Zone.Screen.WorkingArea.Top / scale,
                                    Zone.Screen.WorkingArea.Width / scale, Zone.Screen.WorkingArea.Height / scale);
                    var panelFrame = new RectD(Left + ShadowPad, Top + ShadowPad,
                        Math.Max(0, ActualWidth - ShadowPad * 2), Math.Max(0, ActualHeight - ShadowPad * 2));
                    SizeD previewSize = hoverPreview.PrepareAndMeasure(hoverItem, IsMarkdownStrippedFor(hoverItem));
                    double rawMidX = p.X / scale;
                    double cardMidX = Math.Max(panelFrame.Left, Math.Min(rawMidX, panelFrame.Right));
                    double pointerY = p.Y / scale;
                    RectD frame = IsTopMode
                        ? HoverPreviewGeometry.TopFrame(previewSize, cardMidX, panelFrame.Bottom, wa)
                        : HoverPreviewGeometry.SideFrame(previewSize, panelFrame, Zone.Side == EdgeSide.Left, pointerY, wa);
                    hoverPreview.PresentAtDip(new Point(frame.X, frame.Y));
                }
            };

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

        public bool IsTopMode { get { return Zone != null && Zone.Side == EdgeSide.Top; } }

        public void TriggerLensFlash()
        {
            if (!IsOpen) return;
            chassisFlashPulse = true;
            RefreshChassisArtwork();
            if (chassisFlashTimer == null)
            {
                chassisFlashTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(220) };
                chassisFlashTimer.Tick += delegate
                {
                    chassisFlashTimer.Stop();
                    chassisFlashPulse = false;
                    RefreshChassisArtwork();
                };
            }
            chassisFlashTimer.Stop();
            chassisFlashTimer.Start();
        }

        public void NotifyNewArrival()
        {
            if (IsOpen && IsTopMode && activeShelf == PinboardStore.RecentTabName && scroller.HorizontalOffset > 24.0)
            {
                unseenArrivalsWhileScrolled++;
                Rebuild();
            }
        }

        bool IsGripLeading
        {
            get
            {
                var cfg = GetConfig == null ? null : GetConfig();
                return cfg == null || cfg.GripSide == TrayGripSide.Leading;
            }
        }

        void ToggleGripSide()
        {
            var cfg = GetConfig == null ? EdgeConfig.Load() : GetConfig();
            cfg.GripSide = cfg.GripSide == TrayGripSide.Leading ? TrayGripSide.Trailing : TrayGripSide.Leading;
            cfg.Save();
            if (ApplyConfig != null) ApplyConfig(cfg);
            Rebuild();
            RefreshChassisArtwork();
            if (ShowToast != null) ShowToast(cfg.GripSide == TrayGripSide.Leading ? "功能栏已移至左侧" : "功能栏已移至右侧");
        }

        void RefreshChassisArtwork()
        {
            if (!IsTopMode)
            {
                chassisImage.Visibility = Visibility.Collapsed;
                return;
            }
            double totalW = chassisCrop.ActualWidth;
            double totalH = chassisCrop.ActualHeight;
            if (totalW < 200 || totalH < 120) return;

            const double topBarH = 42.0;
            bool gripLeft = IsGripLeading;
            double bodyW = Math.Max(220.0, totalW - GripWidthDip);
            double bodyH = Math.Max(140.0, totalH - topBarH);

            var pb = GetPinboard == null ? null : GetPinboard();
            var group = pb == null ? null : pb.FindGroup(activeShelf);
            bool isSecretVault = group != null && group.IsSecretGroup;
            double dpiScale = (Zone != null && Zone.Scale > 0) ? Zone.Scale : 1.0;

            chassisImage.Visibility = Visibility.Visible;
            chassisImage.Width = bodyW;
            chassisImage.Height = bodyH;
            chassisImage.HorizontalAlignment = gripLeft ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            chassisImage.Margin = gripLeft
                ? new Thickness(GripWidthDip, topBarH, 0, 0)
                : new Thickness(0, topBarH, GripWidthDip, 0);
            chassisImage.Source = PolaroidChassis.RenderCached(
                bodyW,
                bodyH,
                theme.Dark,
                isSecretVault,
                chassisFlashPulse,
                lastCardsOccupiedWidth,
                true,
                lastVisibleItemCount,
                60,
                dpiScale);
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            hwnd = new WindowInteropHelper(this).Handle;
            Native.SetExStyle(hwnd, Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW, true);
            Native.ExcludeFromCapture(hwnd);
            HwndSource.FromHwnd(hwnd).AddHook(delegate (IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled)
            {
                if (msg == Native.WM_MOUSEACTIVATE) { handled = true; return new IntPtr(Native.MA_NOACTIVATE); }
                return IntPtr.Zero;
            });
        }

        void ApplyTheme()
        {
            theme = Theme.Current();
            mt = ModernTheme.Current();
            // Translucent frosted glass surface matching macOS TopTray + 1px top luminous glass highlight
            Color topBg = theme.Dark ? Color.FromArgb(0xC6, 0x1B, 0x1F, 0x28) : Color.FromArgb(0xCC, 0xF2, 0xF5, 0xF7);
            Color botBg = theme.Dark ? Color.FromArgb(0xD8, 0x13, 0x16, 0x1E) : Color.FromArgb(0xDC, 0xE8, 0xEE, 0xF2);
            panel.Background = new LinearGradientBrush(topBg, botBg, 90);
            panel.BorderBrush = ModernTheme.B(theme.Dark ? Color.FromArgb(0x46, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xD2, 0xFF, 0xFF, 0xFF));
            panel.BorderThickness = new Thickness(1);

            var rimGrad = new LinearGradientBrush { StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5) };
            Color rimPeak = theme.Dark ? Color.FromArgb(0x88, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xFF, 0xFF, 0xFF, 0xFF);
            Color rimEdge = Color.FromArgb(0x00, 0xFF, 0xFF, 0xFF);
            rimGrad.GradientStops.Add(new GradientStop(rimEdge, 0.0));
            rimGrad.GradientStops.Add(new GradientStop(rimPeak, 0.2));
            rimGrad.GradientStops.Add(new GradientStop(rimPeak, 0.8));
            rimGrad.GradientStops.Add(new GradientStop(rimEdge, 1.0));
            topGlassRim.Background = rimGrad;

            topGlassSheen.Background = new LinearGradientBrush(
                Color.FromArgb(theme.Dark ? (byte)0x20 : (byte)0x48, 0xFF, 0xFF, 0xFF),
                Color.FromArgb(0x00, 0xFF, 0xFF, 0xFF), 90);

            shadow.BlurRadius = 16;
            shadow.Opacity = theme.Dark ? 0.42 : 0.16;
            cards = new CardFactory(theme, OnCopyCard, OnCardContextMenu, OnDragState, OnCardHover, OnOcrClick, id => recognizingIds.Contains(id), item => selection.Contains(item.Id), OnCardSelect);
            cards.IsSelectionMode = () => selectionMode || selection.Count > 0;
            cards.OnToggleSelect = OnToggleCardSelect;
            cards.GetDragItems = ResolveDragItems;
            cards.IsMarkdownStripped = IsMarkdownStrippedFor;
            cards.OnToggleMarkdownStrip = OnToggleMarkdownStrip;
            cards.ShowStickyDropDock = ShowStickyDropDock;
            cards.ShowBigBang = OpenBigBang;
            cards.ShowOcrRegions = ShowOcrRegionsForItem;
            cards.OnNotSecret = Rebuild;
        }

        public void RefreshTheme()
        {
            ApplyTheme();
            RefreshChassisArtwork();
            if (IsOpen) Rebuild();
        }

        public System.Drawing.Rectangle? OpenTrayBoundsPx()
        {
            if (!IsOpen || !IsTopMode) return null;
            var r = PixelBounds;
            int padPx = (int)Math.Round(ShadowPad * Scale);
            return new System.Drawing.Rectangle(r.Left + padPx, r.Top + padPx, Math.Max(1, r.Width - padPx * 2), Math.Max(1, r.Height - padPx * 2));
        }

        bool IsMarkdownStrippedFor(ClipItem item)
        {
            if (item == null || item.Kind != ClipKind.Text || item.Secret || !item.LooksMarkdown) return false;
            bool ov;
            if (markdownStripOverrides.TryGetValue(item.Id, out ov)) return ov;
            return Privacy.StripMarkdownByDefault;
        }

        void OnToggleMarkdownStrip(ClipItem item)
        {
            if (item == null || !item.LooksMarkdown) return;
            markdownStripOverrides[item.Id] = !IsMarkdownStrippedFor(item);
            if (hoverItem != null && hoverItem.Id == item.Id && hoverPreview.IsVisible)
            {
                hoverPreview.PrepareAndMeasure(item, IsMarkdownStrippedFor(item));
            }
            Rebuild();
        }

        void OnToggleCardSelect(ClipItem item)
        {
            if (item == null) return;
            var visible = VisibleItems(GetPinboard == null ? null : GetPinboard());
            selection.Toggle(visible.Select(x => x.Id).ToList(), item.Id);
            if (selection.Count > 0) selectionMode = true;
            Rebuild();
        }

        IList<ClipItem> ResolveDragItems(ClipItem dragged)
        {
            if (dragged == null) return new List<ClipItem>();
            if (selection.Count > 1 && selection.Contains(dragged.Id))
            {
                var ids = selection.SelectedIds;
                var visible = VisibleItems(GetPinboard == null ? null : GetPinboard());
                var selectedItems = visible.Where(x => ids.Contains(x.Id)).ToList();
                if (selectedItems.Count > 0) return selectedItems;
            }
            return new List<ClipItem> { dragged };
        }

        void GetCardSizeDip(out double w, out double h)
        {
            var cfg = GetConfig == null ? new EdgeConfig() : GetConfig();
            switch (cfg.CardSize)
            {
                case TrayCardSize.Small: w = 146; h = 172; break;
                case TrayCardSize.Large: w = 196; h = 228; break;
                default: w = 172; h = 200; break;
            }
        }

        // ------------------------------------------------------------------ open / close

        public void OpenAt(EdgeZone zone, bool peek)
        {
            if (IsOpen) { closeTimer.Stop(); leftAt = null; Rebuild(); return; }
            Zone = zone;
            ApplyTheme();

            double scale = zone.Scale;
            var wa = zone.Screen.WorkingArea;
            var bd = zone.Screen.Bounds;

            if (zone.Side == EdgeSide.Top)
            {
                double cw, ch;
                GetCardSizeDip(out cw, out ch);
                var cfg = GetConfig == null ? new EdgeConfig() : GetConfig();
                double screenWDip = wa.Width / scale;
                double ratio = EdgeConfig.Clamp(cfg.TrayWidthPct, 40, 90) / 100.0;
                double trayWDip = Math.Max(460, Math.Min(screenWDip - 32, screenWDip * ratio));
                double trayHDip = ch + 78;
                int wPx = (int)Math.Round((trayWDip + 2 * ShadowPad) * scale);
                int hPx = (int)Math.Round((trayHDip + 2 * ShadowPad) * scale);
                int x = bd.Left + (bd.Width - wPx) / 2;
                int y = bd.Top + (int)Math.Round((8 - ShadowPad) * scale);
                panel.RenderTransformOrigin = new Point(0.5, 0);
                Place(new System.Drawing.Rectangle(x, y, wPx, hPx));
            }
            else
            {
                double heightDip = Math.Min(780, wa.Height / scale - 2 * MarginDip + 2 * ShadowPad);
                heightDip = Math.Max(420, heightDip);
                int wPx = (int)Math.Round((SideWidthDip + 2 * ShadowPad) * scale);
                int hPx = (int)Math.Round(heightDip * scale);
                int mPx = (int)Math.Round((MarginDip - ShadowPad) * scale);
                int x = zone.Side == EdgeSide.Left ? wa.Left + mPx : wa.Right - wPx - mPx;
                int centerY = zone.Hit.Top + zone.Hit.Height / 2;
                int y = Math.Max(wa.Top, Math.Min(wa.Bottom - hPx, centerY - hPx / 2));
                panel.RenderTransformOrigin = new Point(zone.Side == EdgeSide.Left ? 0 : 1, 0.5);
                Place(new System.Drawing.Rectangle(x, y, wPx, hPx));
            }

            Rebuild();
            panel.Opacity = 0;
            if (!IsVisible) Show();
            Native.SetWindowPos(hwnd, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
            IsOpen = true;
            leftAt = null;
            visited = false;
            menuOpen = false;
            openedAt = DateTime.UtcNow;
            lbtnWasDown = (Native.GetAsyncKeyState(Native.VK_LBUTTON) & 0x8000) != 0;
            AnimateOpen(zone.Side);
            Sounds.Pop();
        }

        public void Close(bool immediate)
        {
            if (!IsOpen) return;
            closeTimer.Stop();
            IsOpen = false;
            CloseStickyDropDock();
            leftAt = null;
            menuOpen = false;
            hoverTimer.Stop(); hoverItem = null; hoverCard = null; hoverPreview.Dismiss();
            dropOverlay.Visibility = Visibility.Collapsed;
            if (immediate) { animToken++; Hide(); return; }
            AnimateClose(Zone == null ? EdgeSide.Top : Zone.Side);
        }

        public void TogglePinned() { SetPinned(!Pinned); }

        public void SetPinned(bool on)
        {
            Pinned = on;
            if (on) closeTimer.Stop();
            if (IsOpen) Rebuild();
            var h = PinnedChanged;
            if (h != null) h(on);
        }

        void AnimateOpen(EdgeSide side)
        {
            int token = ++animToken;
            bool top = side == EdgeSide.Top;
            double dirX = side == EdgeSide.Left ? -1 : (side == EdgeSide.Right ? 1 : 0);
            panel.CornerRadius = new CornerRadius(22);
            panel.CacheMode = new BitmapCache { RenderAtScale = 1.0, EnableClearType = true };
            var start = DateTime.UtcNow;
            EventHandler tick = null;
            tick = delegate
            {
                if (token != animToken) { CompositionTarget.Rendering -= tick; panel.CacheMode = null; return; }
                double t = Math.Min(1, (DateTime.UtcNow - start).TotalMilliseconds / 160.0);
                double p = CaptureAnimationMath.EaseOutCubic(t);
                panelScale.ScaleX = top ? (0.985 + 0.015 * p) : (0.97 + 0.03 * p);
                panelScale.ScaleY = top ? (0.975 + 0.025 * p) : (0.988 + 0.012 * p);
                panelShift.X = dirX * 20 * (1 - p);
                panelShift.Y = top ? -14 * (1 - p) : 0;
                panel.Opacity = Math.Min(1, p * 1.45);
                if (t >= 1)
                {
                    CompositionTarget.Rendering -= tick;
                    panelScale.ScaleX = panelScale.ScaleY = 1;
                    panelShift.X = panelShift.Y = 0;
                    panel.Opacity = 1;
                    panel.CacheMode = null;
                }
            };
            CompositionTarget.Rendering += tick;
        }

        void AnimateClose(EdgeSide side)
        {
            int token = ++animToken;
            bool top = side == EdgeSide.Top;
            double dirX = side == EdgeSide.Left ? -1 : (side == EdgeSide.Right ? 1 : 0);
            panel.CacheMode = new BitmapCache { RenderAtScale = 1.0, EnableClearType = true };
            var start = DateTime.UtcNow;
            EventHandler tick = null;
            tick = delegate
            {
                if (token != animToken) { CompositionTarget.Rendering -= tick; panel.CacheMode = null; return; }
                double t = Math.Min(1, (DateTime.UtcNow - start).TotalMilliseconds / 120.0);
                double p = CaptureAnimationMath.EaseInOutCubic(t);
                panelScale.ScaleX = top ? (1 - 0.015 * p) : (1 - 0.03 * p);
                panelScale.ScaleY = top ? (1 - 0.025 * p) : 1;
                panelShift.X = dirX * 16 * p;
                panelShift.Y = top ? -12 * p : 0;
                panel.Opacity = 1 - p;
                if (t >= 1)
                {
                    CompositionTarget.Rendering -= tick;
                    panel.CacheMode = null;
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

        // ------------------------------------------------------------------ pointer dismissal

        public void Tick(Native.POINT cursor)
        {
            if (!IsOpen) return;
            bool esc = (Native.GetAsyncKeyState(Native.VK_ESCAPE) & 0x8000) != 0;
            if (esc && !escWasDown) { escWasDown = true; Close(false); return; }
            escWasDown = esc;

            if (Pinned || dragging || menuOpen) { leftAt = null; return; }

            // Outside click -> 0 ms instant close
            bool lbtn = (Native.GetAsyncKeyState(Native.VK_LBUTTON) & 0x8000) != 0;
            if (lbtn && !lbtnWasDown && !PixelBounds.Contains(cursor.X, cursor.Y))
            {
                lbtnWasDown = true;
                Close(false);
                return;
            }
            lbtnWasDown = lbtn;

            int pad = (int)Math.Round((IsTopMode ? 28 : 48) * Scale);
            var r = PixelBounds;
            r.Inflate(pad, pad);
            bool inside = r.Contains(cursor.X, cursor.Y);
            if (inside) { leftAt = null; visited = true; return; }

            if (!visited) { if ((DateTime.UtcNow - openedAt).TotalSeconds > 5.5) Close(false); return; }
            double graceMs = IsTopMode ? 260 : 700;
            if (leftAt == null) leftAt = DateTime.UtcNow;
            else if ((DateTime.UtcNow - leftAt.Value).TotalMilliseconds >= graceMs) Close(false);
        }

        // ------------------------------------------------------------------ content rendering

        public void Refresh()
        {
            if (IsOpen) Rebuild();
        }

        public void RefreshCaptureProtection() { hoverPreview.RefreshCaptureProtection(); if (hwnd != IntPtr.Zero) Native.ExcludeFromCapture(hwnd); }

        void Rebuild()
        {
            layout.Children.Clear();
            bool top = IsTopMode;
            var devs = GetDevices == null ? new List<RemoteDevice>() : GetDevices().ToList();
            if (filterDeviceKey.Length > 0 && !devs.Any(d => d.Key == filterDeviceKey)) filterDeviceKey = "";

            var pinboard = GetPinboard == null ? null : GetPinboard();
            if (activeShelf != PinboardStore.RecentTabName && (pinboard == null || pinboard.FindGroup(activeShelf) == null))
                activeShelf = PinboardStore.RecentTabName;

            if (top)
            {
                var topBar = BuildTopTrayBar(devs, pinboard);
                Grid.SetRow(topBar, 0);
                layout.Children.Add(topBar);

                // Hairline divider
                var sep = new Border { Height = 0.75, Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x18, 0x00, 0x00, 0x00)), Margin = new Thickness(14, 0, 14, 0) };
                Grid.SetRow(sep, 1);
                layout.Children.Add(sep);

                var stripHost = BuildHorizontalStrip(pinboard);
                var grip = BuildCameraControlGrip(pinboard);
                bool gripLeft = IsGripLeading;
                var topBody = new Grid();
                var divider = new Border
                {
                    Width = 0.75,
                    Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x20, 0x00, 0x00, 0x00)),
                    HorizontalAlignment = HorizontalAlignment.Right
                };
                if (gripLeft)
                {
                    topBody.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(GripWidthDip) });
                    topBody.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    Grid.SetColumn(grip, 0);
                    Grid.SetColumn(divider, 0);
                    Grid.SetColumn(stripHost, 1);
                    topBody.Children.Add(grip);
                    topBody.Children.Add(divider);
                    topBody.Children.Add(stripHost);
                }
                else
                {
                    topBody.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    topBody.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(GripWidthDip) });
                    Grid.SetColumn(stripHost, 0);
                    Grid.SetColumn(divider, 0);
                    Grid.SetColumn(grip, 1);
                    topBody.Children.Add(stripHost);
                    topBody.Children.Add(divider);
                    topBody.Children.Add(grip);
                }
                Grid.SetRow(topBody, 3);
                layout.Children.Add(topBody);
            }
            else
            {
                var sideHeader = BuildSideHeader(devs, pinboard);
                Grid.SetRow(sideHeader, 0);
                layout.Children.Add(sideHeader);

                var sep = new Border { Height = 0.75, Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x18, 0x00, 0x00, 0x00)), Margin = new Thickness(14, 4, 14, 2) };
                Grid.SetRow(sep, 1);
                layout.Children.Add(sep);

                if (selectionMode || selection.Count > 0)
                {
                    var selBar = BuildSelectionActionBar(pinboard);
                    Grid.SetRow(selBar, 2);
                    layout.Children.Add(selBar);
                }

                var vStream = BuildVerticalStream(pinboard);
                Grid.SetRow(vStream, 3);
                layout.Children.Add(vStream);

                var foot = new TextBlock
                {
                    Text = "点按复制  ·  悬停左上角可单选/多选  ·  拖到设备口定向发送",
                    FontFamily = ModernTheme.UiFont, FontSize = 10.5, Foreground = ModernTheme.B(theme.Muted),
                    Margin = new Thickness(16, 4, 16, 10), TextTrimming = TextTrimming.CharacterEllipsis
                };
                Grid.SetRow(foot, 4);
                layout.Children.Add(foot);
            }
        }

        FrameworkElement BuildInlineTopSelectionStrip(PinboardStore pinboard)
        {
            var visible = VisibleItems(pinboard);
            var row = new DockPanel { VerticalAlignment = VerticalAlignment.Center };
            var actions = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(actions, Dock.Right);

            Func<string, bool, Action, Border> makePill = (text, primary, onClick) =>
            {
                var bg = primary ? theme.Brand : (theme.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x16, 0x00, 0x00, 0x00));
                var fg = primary ? AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark) : theme.Ink;
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(11),
                    Padding = new Thickness(9, 3, 9, 3),
                    Margin = new Thickness(4, 0, 0, 0),
                    Background = ModernTheme.B(bg),
                    Cursor = Cursors.Hand,
                    Child = new TextBlock { Text = text, FontFamily = ModernTheme.UiFont, FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(fg) }
                };
                pill.MouseLeftButtonUp += delegate { if (onClick != null) onClick(); };
                return pill;
            };

            if (selection.Count > 0)
            {
                actions.Children.Add(makePill("批量复制", true, BatchCopySelection));
                actions.Children.Add(makePill("发送全部设备", false, BatchSendSelection));
                actions.Children.Add(makePill(activeShelf == PinboardStore.RecentTabName ? "删除" : "移出", false, () => BatchRemoveSelection(pinboard)));
            }
            if (visible.Count > 0 && selection.Count < visible.Count)
            {
                actions.Children.Add(makePill("全选", false, delegate
                {
                    selection.SelectAll(visible.Select(x => x.Id).ToList());
                    selectionMode = true;
                    Rebuild();
                }));
            }
            actions.Children.Add(makePill("完成", false, delegate
            {
                selection.Clear();
                selectionMode = false;
                Rebuild();
            }));
            row.Children.Add(actions);

            row.Children.Add(new TextBlock
            {
                Text = selection.Count > 0
                    ? ("已选 " + selection.Count + " 项 · 可直接拖拽任一选中卡片批量发微信")
                    : "选择模式：点击卡片或左上角圆圈可单选 / 多选",
                FontFamily = ModernTheme.UiFont,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(selection.Count > 0 ? theme.Brand : theme.Muted),
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            return row;
        }

        FrameworkElement BuildSelectionActionBar(PinboardStore pinboard)
        {
            var visible = VisibleItems(pinboard);
            var bar = new DockPanel { Margin = new Thickness(16, 5, 16, 3) };
            var actions = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(actions, Dock.Right);

            Func<string, bool, Action, Border> makePill = (text, primary, onClick) =>
            {
                var bg = primary ? theme.Brand : (theme.Dark ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x14, 0x00, 0x00, 0x00));
                var fg = primary ? AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark) : theme.Ink;
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(9, 3, 9, 3),
                    Margin = new Thickness(5, 0, 0, 0),
                    Background = ModernTheme.B(bg),
                    Cursor = Cursors.Hand,
                    Child = new TextBlock { Text = text, FontFamily = ModernTheme.UiFont, FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(fg) }
                };
                pill.MouseLeftButtonUp += delegate { if (onClick != null) onClick(); };
                return pill;
            };

            if (selection.Count > 0)
            {
                actions.Children.Add(makePill("批量复制", true, BatchCopySelection));
                actions.Children.Add(makePill("发送全部设备", false, BatchSendSelection));
                actions.Children.Add(makePill(activeShelf == PinboardStore.RecentTabName ? "删除" : "移出分组", false, () => BatchRemoveSelection(pinboard)));
            }
            if (visible.Count > 0 && selection.Count < visible.Count)
            {
                actions.Children.Add(makePill("全选", false, delegate
                {
                    selection.SelectAll(visible.Select(x => x.Id).ToList());
                    selectionMode = true;
                    Rebuild();
                }));
            }
            actions.Children.Add(makePill("完成", false, delegate
            {
                selection.Clear();
                selectionMode = false;
                Rebuild();
            }));
            bar.Children.Add(actions);

            var label = new TextBlock
            {
                Text = selection.Count > 0 ? ("已选 " + selection.Count + " 项") : "选择模式：点击卡片或左上角圆圈进行单选 / 多选",
                FontFamily = ModernTheme.UiFont,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(selection.Count > 0 ? theme.Brand : theme.Muted),
                VerticalAlignment = VerticalAlignment.Center
            };
            bar.Children.Add(label);
            return new Border
            {
                Background = ModernTheme.B(Color.FromArgb(theme.Dark ? (byte)0x18 : (byte)0x10, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                BorderBrush = ModernTheme.B(Color.FromArgb(0x28, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                BorderThickness = new Thickness(0, 0, 0, 0.75),
                Child = bar
            };
        }

        void BatchSendSelection()
        {
            var ids = selection.SelectedIds;
            var items = VisibleItems(GetPinboard == null ? null : GetPinboard()).Where(x => ids.Contains(x.Id)).ToList();
            if (SendItem != null)
            {
                foreach (var it in items) SendItem(it, null);
            }
            int n = items.Count;
            selection.Clear();
            selectionMode = false;
            Rebuild();
            if (ShowToast != null && n > 0) ShowToast("已批量发送 " + n + " 项");
        }

        void BatchRemoveSelection(PinboardStore pinboard)
        {
            var ids = selection.SelectedIds;
            var items = VisibleItems(pinboard).Where(x => ids.Contains(x.Id)).ToList();
            foreach (var it in items)
            {
                if (it.IsPinnedEntry && pinboard != null) pinboard.RemoveItem(it.PinnedId);
                else if (RemoveHistoryItem != null) RemoveHistoryItem(it);
            }
            int n = items.Count;
            selection.Clear();
            selectionMode = false;
            Rebuild();
            if (ShowToast != null && n > 0) ShowToast("已移除 " + n + " 项");
        }

        static Canvas BuildMacroLens()
        {
            var canvas = new Canvas { IsHitTestVisible = false, Opacity = 0.34 };
            var etch = new SolidColorBrush(Color.FromArgb(120, 145, 138, 132));
            var coreFill = new SolidColorBrush(Color.FromArgb(38, 145, 138, 132));

            // Ribbed vertical Fresnel flash bar aligned vertically with lens optical center
            var ribs = new Grid { Margin = new Thickness(4, 5, 4, 5) };
            for (int r = 0; r < 4; r++)
            {
                ribs.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var bar = new Border { Width = 1.2, Background = new SolidColorBrush(Color.FromArgb(80, 145, 138, 132)), CornerRadius = new CornerRadius(0.6), HorizontalAlignment = HorizontalAlignment.Center };
                Grid.SetColumn(bar, r);
                ribs.Children.Add(bar);
            }
            var flash = new Border
            {
                Tag = "flash",
                CornerRadius = new CornerRadius(5),
                BorderBrush = etch,
                BorderThickness = new Thickness(1),
                Background = new SolidColorBrush(Color.FromArgb(20, 145, 138, 132)),
                Child = ribs
            };
            canvas.Children.Add(flash);

            // Concentric macro lens barrels + dashed ring + matte center core
            var lensGroup = new Grid { Tag = "lens" };
            for (int i = 0; i < 4; i++)
            {
                var el = new Ellipse
                {
                    Stroke = etch,
                    StrokeThickness = i == 2 ? 1.2 : 1.0,
                    Fill = i == 2 ? coreFill : Brushes.Transparent
                };
                if (i == 1) el.StrokeDashArray = new DoubleCollection(new[] { 4.0, 4.0 });
                lensGroup.Children.Add(el);
            }
            canvas.Children.Add(lensGroup);

            UpdateMacroLensGeometry(canvas, 680, 228);
            return canvas;
        }

        static void UpdateMacroLensGeometry(Canvas canvas, double containerWidth, double containerHeight)
        {
            double w = containerWidth > 200 ? containerWidth : 680;
            double h = containerHeight > 120 ? containerHeight : 228;
            double bodyW = Math.Max(220, w - 116);
            double diam = Math.Round(h * 1.18);
            double topCrop = -Math.Round(diam * 0.20);
            double rightPad = Math.Max(74, Math.Round(h * 0.36));
            double lensLeft = bodyW - rightPad - diam;
            double lensCenterY = 24 + diam / 2.0 + topCrop;

            foreach (UIElement child in canvas.Children)
            {
                var fe = child as FrameworkElement;
                if (fe == null) continue;
                string tag = fe.Tag as string;
                if (tag == "lens")
                {
                    var lens = (Grid)fe;
                    lens.Width = diam;
                    lens.Height = diam;
                    Canvas.SetLeft(lens, lensLeft);
                    Canvas.SetTop(lens, lensCenterY - diam / 2.0);
                    double[] ratios = new[] { 1.0, 0.727, 0.386, 0.20 };
                    for (int i = 0; i < ratios.Length && i < lens.Children.Count; i++)
                    {
                        var el = lens.Children[i] as Ellipse;
                        if (el != null)
                        {
                            double d = Math.Round(diam * ratios[i]);
                            el.Width = d;
                            el.Height = d;
                        }
                    }
                }
                else if (tag == "flash")
                {
                    double fw = Math.Max(22, Math.Round(h * 0.125));
                    double fh = Math.Max(78, Math.Round(h * 0.44));
                    fe.Width = fw;
                    fe.Height = fh;
                    Canvas.SetLeft(fe, Math.Max(20, lensLeft - fw - 26));
                    Canvas.SetTop(fe, lensCenterY - fh / 2.0);
                }
            }
        }

        FrameworkElement BuildCameraControlGrip(PinboardStore pinboard)
        {
            var root = new Grid { Width = GripWidthDip, Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x0C, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x0A, 0x00, 0x00, 0x00)) };
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var gripMenu = new ContextMenu();
            gripMenu.Opened += delegate { menuOpen = true; };
            gripMenu.Closed += delegate { menuOpen = false; };
            var swapItem = new MenuItem { Header = IsGripLeading ? "将功能栏移到右侧（经典）" : "将功能栏移到左侧（推荐 · 近首卡）" };
            swapItem.Click += delegate { ToggleGripSide(); };
            gripMenu.Items.Add(swapItem);
            root.ContextMenu = gripMenu;
            var shelves = new StackPanel { Margin = new Thickness(8, 8, 8, 6) };
            shelves.Children.Add(MakeGripShelf("clock", "最近", Feedback.AccentHex(AccentPalette.CurrentTheme, theme.Dark), activeShelf == PinboardStore.RecentTabName, null, delegate
            {
                activeShelf = PinboardStore.RecentTabName;
                selection.Clear();
                selectionMode = false;
                Rebuild();
            }));
            if (pinboard != null)
            {
                foreach (var g in pinboard.Groups)
                {
                    var group = g;
                    string iconKind = group.IsSecretGroup ? "key" : (group.IsBuiltIn ? "star" : "dot");
                    shelves.Children.Add(MakeGripShelf(iconKind, group.Name, group.ColorHex, activeShelf == group.Name, pinboard.CountIn(group.Name), delegate
                    {
                        activeShelf = group.Name;
                        selection.Clear();
                        selectionMode = false;
                        Rebuild();
                    }));
                }
                var add = new Border
                {
                    Height = 27, CornerRadius = new CornerRadius(8),
                    BorderBrush = ModernTheme.B(theme.Dark ? Color.FromArgb(0x45, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x42, 0x00, 0x00, 0x00)),
                    BorderThickness = new Thickness(1),
                    Margin = new Thickness(0, 2, 0, 0),
                    Cursor = Cursors.Hand,
                    Child = new TextBlock { Text = "+ 新建", FontFamily = ModernTheme.UiFont, FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(theme.Muted), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                };
                add.MouseLeftButtonUp += delegate { PromptNewGroup(pinboard); };
                shelves.Children.Add(add);
            }
            var shelfScroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Content = shelves };
            mt.ApplyModernScrollBar(shelfScroll);
            Grid.SetRow(shelfScroll, 0);
            root.Children.Add(shelfScroll);
            var sep = new Border { Height = 0.75, Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x20, 0x00, 0x00, 0x00)), Margin = new Thickness(8, 0, 8, 0), VerticalAlignment = VerticalAlignment.Top };
            Grid.SetRow(sep, 1);
            root.Children.Add(sep);
            var shot = new Grid { Height = 58, Margin = new Thickness(6, 0, 6, 4), Cursor = Cursors.Hand, Background = Brushes.Transparent, ToolTip = "快门截图（右键功能栏可切换左/右侧）" };
            var shotRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            var shutterStops = AccentPalette.ShutterGradient(AccentPalette.CurrentTheme);
            var coreBrush = new RadialGradientBrush { Center = new Point(0.32, 0.28), GradientOrigin = new Point(0.32, 0.28), RadiusX = 0.78, RadiusY = 0.78 };
            coreBrush.GradientStops.Add(new GradientStop(shutterStops[0], 0));
            coreBrush.GradientStops.Add(new GradientStop(shutterStops[1], 0.55));
            coreBrush.GradientStops.Add(new GradientStop(shutterStops[2], 1));
            var coreScale = new ScaleTransform(1.0, 1.0);
            var coreDot = new Border
            {
                Width = 24, Height = 24, CornerRadius = new CornerRadius(12),
                Background = coreBrush,
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = coreScale
            };
            var outer = new Border
            {
                Width = 36, Height = 36, CornerRadius = new CornerRadius(18),
                Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x16, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x88, 0xFF, 0xFF, 0xFF)),
                BorderBrush = ModernTheme.B(theme.Dark ? Color.FromArgb(0x60, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x30, 0x00, 0x00, 0x00)),
                BorderThickness = new Thickness(1.1),
                Child = coreDot
            };
            shot.MouseEnter += delegate { coreScale.ScaleX = 1.07; coreScale.ScaleY = 1.07; };
            shot.MouseLeave += delegate { coreScale.ScaleX = 1.0; coreScale.ScaleY = 1.0; };
            shot.MouseLeftButtonDown += delegate { coreScale.ScaleX = 0.90; coreScale.ScaleY = 0.90; };
            shotRow.Children.Add(outer);
            var shotText = new StackPanel { Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            shotText.Children.Add(new TextBlock { Text = "截屏", FontFamily = ModernTheme.UiFont, FontSize = 10.5, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(theme.Ink) });
            int count = VisibleItems(pinboard).Count;
            shotText.Children.Add(new TextBlock { Text = count.ToString("00", CultureInfo.InvariantCulture) + "/60", FontFamily = ModernTheme.MonoFont, FontSize = 8.5, Foreground = ModernTheme.B(theme.Muted) });
            shotRow.Children.Add(shotText);
            shot.Children.Add(shotRow);
            shot.MouseLeftButtonUp += delegate { coreScale.ScaleX = 1.0; coreScale.ScaleY = 1.0; CaptureInteractiveScreenshot(); };
            Grid.SetRow(shot, 1);
            root.Children.Add(shot);
            return root;
        }

        Border MakeGripShelf(string iconKind, string label, string colorHex, bool selected, int? count, Action onClick)
        {
            Color accent = ModernTheme.ParseHex(colorHex, mt.Brand);
            Color fgColor = selected ? AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark) : theme.Ink;
            Color iconColor = selected ? fgColor : accent;
            var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(BuildShelfVectorIcon(iconKind, iconColor));
            row.Children.Add(new TextBlock { Text = label, FontFamily = ModernTheme.UiFont, FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(fgColor), TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 54, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, 0, 0, 0) });
            if (count.HasValue) row.Children.Add(new TextBlock { Text = count.Value.ToString(CultureInfo.InvariantCulture), FontFamily = ModernTheme.MonoFont, FontSize = 8.5, Foreground = ModernTheme.B(selected ? fgColor : theme.Muted), Margin = new Thickness(3, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
            var pill = new Border { Height = 27, CornerRadius = new CornerRadius(8), Padding = new Thickness(7, 0, 5, 0), Margin = new Thickness(0, 0, 0, 4), Background = selected ? ModernTheme.B(accent) : ModernTheme.B(theme.Dark ? Color.FromArgb(0x18, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x0E, 0x00, 0x00, 0x00)), Cursor = Cursors.Hand, Child = row };
            pill.MouseLeftButtonUp += delegate { if (onClick != null) onClick(); };
            return pill;
        }

        FrameworkElement BuildShelfVectorIcon(string kind, Color color)
        {
            var box = new Grid { Width = 12, Height = 12, VerticalAlignment = VerticalAlignment.Center };
            if (kind == "clock")
            {
                box.Children.Add(new System.Windows.Shapes.Path { Data = Geometry.Parse("M6,1 A5,5 0 1 0 6,11 A5,5 0 1 0 6,1 M6,3.2 L6,6 L8.1,7.3"), Stroke = ModernTheme.B(color), StrokeThickness = 1.25, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
            }
            else if (kind == "star")
            {
                box.Children.Add(new System.Windows.Shapes.Path { Data = Geometry.Parse("M6,1.2 L7.4,4.2 L10.7,4.6 L8.2,6.8 L8.9,10.1 L6,8.4 L3.1,10.1 L3.8,6.8 L1.3,4.6 L4.6,4.2 Z"), Fill = ModernTheme.B(color) });
            }
            else if (kind == "key")
            {
                box.Children.Add(new System.Windows.Shapes.Path { Data = Geometry.Parse("M4.2,2 A2.4,2.4 0 1 0 4.2,6.8 A2.4,2.4 0 1 0 4.2,2 M6.2,5.6 L10.6,10 M8.2,7.6 L9.6,6.2 M9.4,8.8 L10.8,7.4"), Stroke = ModernTheme.B(color), StrokeThickness = 1.2, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
            }
            else
            {
                box.Children.Add(new Ellipse { Width = 6, Height = 6, Fill = ModernTheme.B(color) });
            }
            return box;
        }

        // ---- Top Tray Header Bar (mirrors macOS screenshot) ----

        FrameworkElement BuildTopTrayBar(List<RemoteDevice> devs, PinboardStore pinboard)
        {
            var bar = new Grid { Margin = new Thickness(14, 10, 14, 8) };
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // brand
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) }); // device ports
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // kind + sync + pin + gear

            // Left: Brand Polaroid icon
            var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            left.Children.Add(BuildBrandGlyph());
            left.Children.Add(new Border
            {
                Width = 1, Height = 16, Margin = new Thickness(8, 0, 8, 0),
                Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x24, 0x00, 0x00, 0x00))
            });
            bar.Children.Add(left);

            // Middle: inline Selection Action Bar when selecting (zero vertical card shift!), else Device ports
            FrameworkElement mid;
            if (selectionMode || selection.Count > 0)
            {
                mid = BuildInlineTopSelectionStrip(pinboard);
            }
            else
            {
                var sv = new ScrollViewer
                {
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                    VerticalAlignment = VerticalAlignment.Center,
                    Content = BuildDevicePortsPanel(devs)
                };
                WireHorizontalWheel(sv);
                mid = sv;
            }
            Grid.SetColumn(mid, 1);
            bar.Children.Add(mid);

            // Right: Unseen arrivals pill (strictly when scrolled deep & new clips arrive), kind filter, tools
            var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
            if (activeShelf == PinboardStore.RecentTabName && unseenArrivalsWhileScrolled > 0)
            {
                var unseenPill = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(8, 3, 8, 3),
                    Margin = new Thickness(0, 0, 6, 0),
                    Background = ModernTheme.B(theme.Brand),
                    Cursor = Cursors.Hand,
                    VerticalAlignment = VerticalAlignment.Center,
                    ToolTip = "有 " + unseenArrivalsWhileScrolled + " 条新内容到达，点击回到最新",
                    Child = new TextBlock
                    {
                        Text = "↑ +" + unseenArrivalsWhileScrolled.ToString(CultureInfo.InvariantCulture) + " 新内容",
                        FontFamily = ModernTheme.UiFont,
                        FontSize = 10.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ModernTheme.B(AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark))
                    }
                };
                unseenPill.MouseLeftButtonUp += delegate { ScrollBackToStart(); };
                right.Children.Add(unseenPill);
            }
            if (activeShelf == PinboardStore.RecentTabName)
                right.Children.Add(BuildKindPill());
            IList<ClipItem> recent = GetHistory == null ? new List<ClipItem>() : GetHistory();
            if (activeShelf == PinboardStore.RecentTabName && recent.Count > 0)
                right.Children.Add(MakeIconButton("trash", "清空最近", false, delegate
                {
                    if (ClearRecent != null) SettingsWindow.ConfirmClearRecent(this, ClearRecent);
                }));
            right.Children.Add(MakeIconButton("temp", "临时互联", TempSession.Shared.Active, OpenTempSessionWindow));
            right.Children.Add(MakeIconButton("select", selectionMode ? "退出多选" : "单选 / 批量选择", selectionMode || selection.Count > 0, delegate
            {
                if (selectionMode || selection.Count > 0) { selectionMode = false; selection.Clear(); }
                else { selectionMode = true; }
                Rebuild();
            }));
            right.Children.Add(MakeIconButton("pin", Pinned ? "已锁钉：暗盒常驻" : "锁钉：保持暗盒展开", Pinned, () => TogglePinned()));
            right.Children.Add(MakeUpdateTopBarControl());
            right.Children.Add(MakeSettingsIconButton());
            Grid.SetColumn(right, 2);
            bar.Children.Add(right);
            return bar;
        }

        FrameworkElement BuildSideHeader(List<RemoteDevice> devs, PinboardStore pinboard)
        {
            var stack = new StackPanel { Margin = new Thickness(14, 12, 12, 4) };
            var row1 = new Grid();
            row1.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row1.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var brand = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            brand.Children.Add(BuildBrandGlyph());
            brand.Children.Add(new TextBlock { Text = "PolaClip", FontFamily = ModernTheme.UiFont, FontWeight = FontWeights.Bold, FontSize = 15.5, Foreground = ModernTheme.B(theme.Ink), VerticalAlignment = VerticalAlignment.Center });
            var sync = CrossSync.Instance;
            string st = sync.Enabled ? sync.StatusSummary : "未同步";
            brand.Children.Add(new TextBlock
            {
                Text = "  " + st, FontFamily = ModernTheme.UiFont, FontSize = 11,
                Foreground = ModernTheme.B(sync.State == SyncState.Connected ? mt.Success : theme.Muted),
                VerticalAlignment = VerticalAlignment.Center
            });
            row1.Children.Add(brand);

            var tools = new StackPanel { Orientation = Orientation.Horizontal };
            tools.Children.Add(MakeShutterButton());
            tools.Children.Add(MakeIconButton("temp", "临时互联", TempSession.Shared.Active, OpenTempSessionWindow));
            tools.Children.Add(MakeIconButton("select", selectionMode ? "退出多选" : "单选 / 批量选择", selectionMode || selection.Count > 0, delegate
            {
                if (selectionMode || selection.Count > 0) { selectionMode = false; selection.Clear(); }
                else { selectionMode = true; }
                Rebuild();
            }));
            tools.Children.Add(MakeIconButton("pin", "锁钉常驻", Pinned, () => TogglePinned()));
            tools.Children.Add(MakeUpdateTopBarControl());
            tools.Children.Add(MakeSettingsIconButton());
            Grid.SetColumn(tools, 1);
            row1.Children.Add(tools);
            stack.Children.Add(row1);

            var shelfScroll = new ScrollViewer
            {
                HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
                VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Margin = new Thickness(0, 8, 0, 4),
                Content = BuildShelfTabs(pinboard)
            };
            WireHorizontalWheel(shelfScroll);
            stack.Children.Add(shelfScroll);

            var portsScroll = new ScrollViewer
            {
                HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
                VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Margin = new Thickness(0, 2, 0, 2),
                Content = BuildDevicePortsPanel(devs)
            };
            WireHorizontalWheel(portsScroll);
            stack.Children.Add(portsScroll);
            return stack;
        }

        /// Quiet topbar update indicator matching macOS: subtle ✓ when up-to-date, vermilion pill when update available or ready.
        FrameworkElement MakeUpdateTopBarControl()
        {
            var u = AppUpdaterHost.Shared;
            string label = u.TopBarLabel;
            bool highlight = u.State == AppUpdateState.ReadyToInstall || u.State == AppUpdateState.Available;
            if (!string.IsNullOrEmpty(label))
            {
                Color bg = highlight ? theme.Brand : (theme.Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x12, 0x00, 0x00, 0x00));
                Color fg = highlight ? AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark) : theme.Ink;
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(7, 3, 7, 3),
                    Margin = new Thickness(4, 0, 0, 0),
                    Background = ModernTheme.B(bg),
                    Cursor = Cursors.Hand,
                    VerticalAlignment = VerticalAlignment.Center,
                    ToolTip = u.IsReadyToInstall ? "新版本已校验就绪，点击重启并更新" : "发现新版本，点击查看更新详情",
                    Child = new TextBlock
                    {
                        Text = label,
                        FontFamily = ModernTheme.UiFont,
                        FontSize = 10.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ModernTheme.B(fg)
                    }
                };
                pill.MouseLeftButtonUp += delegate
                {
                    if (OpenUpdateWindow != null) OpenUpdateWindow();
                };
                return pill;
            }
            var quiet = new Border
            {
                Width = 24,
                Height = 24,
                CornerRadius = new CornerRadius(7),
                Margin = new Thickness(3, 0, 0, 0),
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center,
                ToolTip = "当前已是最新版本（点击检查软件更新）",
                Child = new TextBlock
                {
                    Text = "✓",
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(theme.Muted),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };
            quiet.MouseEnter += delegate { quiet.Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x1A, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x10, 0x00, 0x00, 0x00)); };
            quiet.MouseLeave += delegate { quiet.Background = Brushes.Transparent; };
            quiet.MouseLeftButtonUp += delegate
            {
                if (OpenUpdateWindow != null) OpenUpdateWindow();
            };
            return quiet;
        }

        /// Vermilion circular shutter button with crisp outer camera ring: closes the tray and invokes native Windows crosshair snip (Win+Shift+S).
        FrameworkElement MakeShutterButton()
        {
            var outer = new Border
            {
                Width = 22, Height = 22,
                CornerRadius = new CornerRadius(11),
                Background = Brushes.Transparent,
                BorderBrush = ModernTheme.B(theme.Dark ? Color.FromArgb(0x9E, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x7A, 0x1C, 0x1E, 0x24)),
                BorderThickness = new Thickness(1.6),
                Margin = new Thickness(4, 0, 4, 0),
                Cursor = Cursors.Hand,
                ToolTip = "快门截图（呼出系统框选截屏，松手自动入盒并同步）",
                Child = new Ellipse
                {
                    Width = 12, Height = 12,
                    Fill = ModernTheme.B(theme.Brand)
                }
            };
            outer.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                CaptureInteractiveScreenshot();
            };
            return outer;
        }

        void OpenTempSessionWindow()
        {
            var window = new TempSessionWindow();
            window.Owner = this;
            window.ShowDialog();
        }

        void CaptureInteractiveScreenshot()
        {
            restorePinnedAfterSnip = Pinned;
            restorePinnedZone = Zone;
            if (snipRestoreFallback != null) { snipRestoreFallback.Stop(); snipRestoreFallback = null; }
            Close(false);
            var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(160) };
            t.Tick += delegate
            {
                t.Stop();
                try
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-screenclip:") { UseShellExecute = true });
                }
                catch (Exception)
                {
                    RestorePinnedAfterSnipIfNeeded();
                    return;
                }
                if (restorePinnedAfterSnip)
                {
                    // Cancel-safe fallback: if user presses Esc in Snipping Tool, restore pinned tray once focus settles.
                    snipRestoreFallback = new DispatcherTimer { Interval = TimeSpan.FromSeconds(18) };
                    snipRestoreFallback.Tick += delegate
                    {
                        if (snipRestoreFallback != null) { snipRestoreFallback.Stop(); snipRestoreFallback = null; }
                        RestorePinnedAfterSnipIfNeeded();
                    };
                    snipRestoreFallback.Start();
                }
            };
            t.Start();
        }

        public void BeginCapture()
        {
            CaptureInteractiveScreenshot();
        }

        public void NotifyLocalImageCaptured()
        {
            if (snipRestoreFallback != null) { snipRestoreFallback.Stop(); snipRestoreFallback = null; }
            RestorePinnedAfterSnipIfNeeded();
        }

        void RestorePinnedAfterSnipIfNeeded()
        {
            if (!restorePinnedAfterSnip) return;
            var z = restorePinnedZone ?? Zone;
            restorePinnedAfterSnip = false;
            restorePinnedZone = null;
            if (Pinned && !IsOpen && z != null)
            {
                OpenAt(z, false);
            }
        }

        /// Horizontal pill strips: let a plain mouse wheel pan them left/right.
        static void WireHorizontalWheel(ScrollViewer sv)
        {
            sv.PreviewMouseWheel += (s, e) =>
            {
                if (sv.ScrollableWidth <= 0) return;
                e.Handled = true;
                sv.ScrollToHorizontalOffset(Math.Max(0, Math.Min(sv.ScrollableWidth, sv.HorizontalOffset - e.Delta * 0.7)));
            };
        }

        /// Matches macOS BrandMark: two overlapping Polaroids (muted back outline + warm paper front + #3D8FFF photo window).
        UIElement BuildBrandGlyph()
        {
            var c = new Canvas
            {
                Width = 18, Height = 18,
                Margin = new Thickness(0, 0, 8, 0),
                VerticalAlignment = VerticalAlignment.Center,
                SnapsToDevicePixels = true
            };
            var back = new Rectangle
            {
                Width = 11.2, Height = 13.0, RadiusX = 2, RadiusY = 2,
                Stroke = ModernTheme.B(theme.Muted), StrokeThickness = 1.2, Fill = Brushes.Transparent
            };
            Canvas.SetLeft(back, 5.4);
            Canvas.SetTop(back, 0.4);
            c.Children.Add(back);

            var front = new Rectangle
            {
                Width = 11.2, Height = 13.6, RadiusX = 2, RadiusY = 2,
                Fill = ModernTheme.B(Color.FromRgb(0xF9, 0xF6, 0xF0)),
                Stroke = ModernTheme.B(theme.Ink), StrokeThickness = 1.3
            };
            Canvas.SetLeft(front, 1.4);
            Canvas.SetTop(front, 3.6);
            c.Children.Add(front);

            var photo = new Rectangle
            {
                Width = 6.8, Height = 8.0, RadiusX = 0.8, RadiusY = 0.8,
                Fill = ModernTheme.B(theme.Brand)
            };
            Canvas.SetLeft(photo, 3.6);
            Canvas.SetTop(photo, 5.8);
            c.Children.Add(photo);
            return c;
        }

        StackPanel BuildShelfTabs(PinboardStore pinboard)
        {
            var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(MakeShelfPill("◷", PinboardStore.RecentTabName, "#FF5A36", activeShelf == PinboardStore.RecentTabName, () =>
            {
                activeShelf = PinboardStore.RecentTabName;
                Rebuild();
            }));

            if (pinboard != null)
            {
                foreach (var g in pinboard.Groups)
                {
                    var captured = g;
                    string icon = g.Name == PinboardStore.CommonGroupName ? "★" : (g.IsSecretGroup ? "🔑" : "●");
                    sp.Children.Add(MakeShelfPill(icon, g.Name, g.ColorHex, activeShelf == g.Name, () =>
                    {
                        activeShelf = captured.Name;
                        Rebuild();
                    }));
                }

                // "+" button to create a new custom Pinboard group
                var plus = new Border
                {
                    MinWidth = 54, Height = 24, CornerRadius = new CornerRadius(12),
                    Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x18, 0x00, 0x00, 0x00)),
                    Margin = new Thickness(3, 0, 0, 0),
                    Cursor = Cursors.Hand,
                    ToolTip = "新建常驻分组",
                    Child = new TextBlock { Text = "+ 新建", FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(theme.Ink), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, -1, 0, 0) }
                };
                plus.MouseLeftButtonUp += delegate { PromptNewGroup(pinboard); };
                sp.Children.Add(plus);
            }
            return sp;
        }

        Border MakeShelfPill(string icon, string label, string colorHex, bool selected, Action onClick)
        {
            Color accent = ModernTheme.ParseHex(colorHex, mt.Brand);
            var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(new TextBlock
            {
                Text = icon, FontSize = 11, Margin = new Thickness(0, 0, 4, 0),
                Foreground = selected ? Brushes.White : ModernTheme.B(accent),
                VerticalAlignment = VerticalAlignment.Center
            });
            row.Children.Add(new TextBlock
            {
                Text = label, FontFamily = ModernTheme.UiFont, FontSize = 12,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = selected ? Brushes.White : ModernTheme.B(theme.Ink),
                VerticalAlignment = VerticalAlignment.Center
            });

            var pill = new Border
            {
                CornerRadius = new CornerRadius(13),
                Padding = new Thickness(10, 4, 10, 4),
                Margin = new Thickness(0, 0, 5, 0),
                Background = selected ? ModernTheme.B(mt.Brand) : ModernTheme.B(theme.Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x14, 0x00, 0x00, 0x00)),
                Cursor = Cursors.Hand,
                Child = row
            };
            pill.MouseLeftButtonUp += delegate { if (onClick != null) onClick(); };
            return pill;
        }

        StackPanel BuildDevicePortsPanel(List<RemoteDevice> devs)
        {
            var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(MakeDevicePort("全部", null, filterDeviceKey.Length == 0, false));
            foreach (var d in devs)
                sp.Children.Add(MakeDevicePort(d.Name, d, d.Key == filterDeviceKey, IsSticky(d)));

            // Falbe audit #6: persistent cancel entry whenever sticky target is active (even if target went offline)
            var sync = CrossSync.Instance;
            if (sync.HasStickyTarget)
            {
                string tLabel = string.IsNullOrEmpty(sync.StickyTargetName) ? sync.StickyTargetId : sync.StickyTargetName;
                var cancel = new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ModernTheme.B(Color.FromArgb(0x2A, 0xF5, 0xA6, 0x23)),
                    BorderBrush = ModernTheme.B(Color.FromRgb(0xD9, 0x77, 0x06)),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(8, 3, 8, 3),
                    Margin = new Thickness(4, 0, 0, 0),
                    Cursor = Cursors.Hand,
                    ToolTip = "当前定向发送到「" + tLabel + "」　·　点击取消，恢复广播给所有设备",
                    Child = new TextBlock
                    {
                        Text = "➤ 定向 " + tLabel + "  ×",
                        FontFamily = ModernTheme.UiFont, FontSize = 11, FontWeight = FontWeights.SemiBold,
                        Foreground = ModernTheme.B(Color.FromRgb(0xD9, 0x77, 0x06)),
                        MaxWidth = 190,
                        TextTrimming = TextTrimming.CharacterEllipsis
                    }
                };
                cancel.MouseLeftButtonUp += delegate { sync.ClearStickyTarget(); Rebuild(); };
                sp.Children.Add(cancel);
            }
            return sp;
        }

        FrameworkElement MakeSettingsIconButton()
        {
            int unread = Privacy.UnreadUpdateBadgeCount;
            var tip = unread > 0 ? "设置（有 " + unread + " 项新改动）" : "设置";
            var btn = MakeIconButton("gear", tip, false, () => { if (OpenSettings != null) OpenSettings(); });
            if (unread <= 0) return btn;
            var host = new Grid { VerticalAlignment = VerticalAlignment.Center };
            host.Children.Add(btn);
            host.Children.Add(new Ellipse
            {
                Width = 6.5, Height = 6.5,
                Fill = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 2, 2, 0),
                IsHitTestVisible = false
            });
            return host;
        }

        Border MakeDevicePort(string label, RemoteDevice dev, bool selected, bool sticky)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (dev != null)
            {
                var sync = CrossSync.Instance;
                bool hasWarning = !string.IsNullOrEmpty(dev.Id) &&
                    (sync.IncompatiblePinSyncPeers.Contains(dev.Id) || sync.RelayReportedLeft.Contains(dev.Id));
                bool isLan = dev.IsLanDirect || !string.IsNullOrEmpty(dev.LanUrl);
                if (hasWarning)
                {
                    row.Children.Add(new Ellipse
                    {
                        Width = 6, Height = 6, Fill = ModernTheme.B(Color.FromRgb(0xF5, 0x9E, 0x0B)),
                        Margin = new Thickness(0, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center
                    });
                }
                else if (isLan)
                {
                    row.Children.Add(new TextBlock
                    {
                        Text = "⚡", FontSize = 10.5, FontWeight = FontWeights.Bold,
                        Foreground = selected ? Brushes.White : ModernTheme.B(mt.Success),
                        Margin = new Thickness(0, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center
                    });
                }
                else
                {
                    row.Children.Add(new Ellipse
                    {
                        Width = 6, Height = 6, Fill = selected ? Brushes.White : ModernTheme.B(mt.Success),
                        Margin = new Thickness(0, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center
                    });
                }
            }
            row.Children.Add(new TextBlock
            {
                Text = (sticky ? "➤ " : "") + (dev == null ? "▣ " + label : DeviceStyle.Glyph(dev.Platform, dev.Name) + " " + label),
                FontFamily = ModernTheme.UiFont, FontSize = 11.8,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = selected ? Brushes.White : ModernTheme.B(theme.Ink),
                VerticalAlignment = VerticalAlignment.Center,
                MaxWidth = 150,
                TextTrimming = TextTrimming.CharacterEllipsis
            });

            var chip = new Border
            {
                CornerRadius = new CornerRadius(13),
                Padding = new Thickness(10, 4, 10, 4),
                Margin = new Thickness(0, 0, 5, 0),
                Cursor = Cursors.Hand,
                AllowDrop = true,
                Background = selected ? ModernTheme.B(mt.Cobalt) : ModernTheme.B(theme.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x45, 0xFF, 0xFF, 0xFF)),
                BorderBrush = ModernTheme.B(sticky ? Color.FromRgb(0xD9, 0x77, 0x06) : (selected ? mt.Cobalt : theme.PanelEdge)),
                BorderThickness = new Thickness(sticky ? 1.5 : 0.8),
                ToolTip = dev == null ? "显示全部设备内容" : dev.Name + "　·　左键筛选来源 · 右键设为定向发送目标 · 可拖放卡片直发",
                Child = row
            };

            chip.MouseLeftButtonUp += delegate
            {
                filterDeviceKey = dev == null || dev.Key == filterDeviceKey ? "" : dev.Key;
                Rebuild();
            };

            if (dev != null)
            {
                chip.MouseRightButtonUp += delegate
                {
                    var sync = CrossSync.Instance;
                    if (IsSticky(dev)) sync.ClearStickyTarget();
                    else { sync.StickyTargetId = dev.Id ?? ""; sync.StickyTargetName = dev.Name ?? ""; }
                    Rebuild();
                };
                var baseBg = chip.Background;
                chip.DragEnter += (s, e) => { chip.Background = ModernTheme.B(mt.BrandSoft); e.Effects = DragDropEffects.Copy; e.Handled = true; };
                chip.DragOver += (s, e) => { e.Effects = DragDropEffects.Copy; e.Handled = true; };
                chip.DragLeave += (s, e) => { chip.Background = baseBg; e.Handled = true; };
                chip.Drop += (s, e) =>
                {
                    e.Handled = true;
                    chip.Background = baseBg;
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

        Border BuildKindPill()
        {
            string[] keys = new[] { "all", "text", "image", "link", "secret" };
            string[] names = new[] { "全部", "文字", "图片", "链接", "密钥" };
            int cur = Array.IndexOf(keys, filterKind);
            if (cur < 0) cur = 0;

            var pill = new Border
            {
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(9, 4, 9, 4),
                Margin = new Thickness(0, 0, 4, 0),
                Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x16, 0x00, 0x00, 0x00)),
                Cursor = Cursors.Hand,
                Child = new TextBlock { Text = names[cur], FontFamily = ModernTheme.UiFont, FontSize = 11.5, Foreground = ModernTheme.B(theme.Ink) }
            };
            pill.SetValue(ToolTipService.InitialShowDelayProperty, 1200);
            pill.ToolTip = BuildDelayedToolTip("类型筛选");
            pill.MouseLeftButtonUp += delegate
            {
                pill.ToolTip = null;
                filterKind = keys[(cur + 1) % keys.Length];
                Rebuild();
            };
            return pill;
        }

        Border MakeIconButton(string glyph, string tip, bool active, Action onClick)
        {
            FrameworkElement icon = BuildVectorIcon(glyph, active);
            var b = new Border
            {
                Width = 28, Height = 28, CornerRadius = new CornerRadius(14),
                Background = active ? ModernTheme.B(mt.VermilionSoft) : Brushes.Transparent,
                Cursor = Cursors.Hand, Margin = new Thickness(2, 0, 0, 0),
                Child = icon
            };
            b.SetValue(ToolTipService.InitialShowDelayProperty, 1200);
            b.SetValue(ToolTipService.ShowDurationProperty, 12000);
            b.ToolTip = BuildDelayedToolTip(tip);
            var hoverBg = ModernTheme.B(theme.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x18, 0x00, 0x00, 0x00));
            b.MouseEnter += delegate { if (!active) b.Background = hoverBg; };
            b.MouseLeave += delegate { if (!active) b.Background = Brushes.Transparent; };
            b.MouseLeftButtonUp += delegate
            {
                b.ToolTip = null;
                if (onClick != null) onClick();
                b.ToolTip = BuildDelayedToolTip(tip);
            };
            return b;
        }

        FrameworkElement BuildDelayedToolTip(string title)
        {
            string detail = title == "清空最近" ? "清空临时记录，不影响常驻常用与密钥" :
                title == "临时互联" ? "纯内存端到端临时会话，不影响永久同步组" :
                title.IndexOf("选择", StringComparison.Ordinal) >= 0 || title.IndexOf("多选", StringComparison.Ordinal) >= 0 ? "鼠标点击卡片或左上角圆圈，支持单选与批量操作" :
                title.IndexOf("锁钉", StringComparison.Ordinal) >= 0 ? "保持暗盒展开，便于连续复制与截屏后自动恢复" :
                title.StartsWith("设置", StringComparison.Ordinal) ? "打开外观、触发、同步与隐私设置" : title;
            var stack = new StackPanel { Margin = new Thickness(2) };
            stack.Children.Add(new TextBlock { Text = title, FontFamily = ModernTheme.UiFont, FontSize = 11.5, FontWeight = FontWeights.SemiBold });
            stack.Children.Add(new TextBlock { Text = detail, FontFamily = ModernTheme.UiFont, FontSize = 10.5, Margin = new Thickness(0, 2, 0, 0) });
            return stack;
        }

        FrameworkElement BuildVectorIcon(string glyph, bool active)
        {
            Color color = active ? theme.Brand : theme.Muted;
            if (glyph == "trash")
            {
                var p = new System.Windows.Shapes.Path { Data = Geometry.Parse("M3,5 L13,5 M6,5 L6,3 L10,3 L10,5 M4,6 L5,14 L11,14 L12,6 M7,8 L7,12 M9,8 L9,12"), Stroke = ModernTheme.B(color), StrokeThickness = 1.25, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round };
                return CenterIcon(p);
            }
            if (glyph == "pin")
            {
                var p = new System.Windows.Shapes.Path
                {
                    Data = Geometry.Parse("M5.5,2.5 L10.5,2.5 L9.8,6.3 L12.2,8.5 L8.6,8.5 L8,14.2 L7.4,8.5 L3.8,8.5 L6.2,6.3 Z"),
                    Fill = active ? ModernTheme.B(color) : Brushes.Transparent,
                    Stroke = ModernTheme.B(color),
                    StrokeThickness = active ? 0.6 : 1.25,
                    StrokeLineJoin = PenLineJoin.Round,
                    RenderTransform = active ? new RotateTransform(0, 8, 8) : new RotateTransform(35, 8, 8)
                };
                return CenterIcon(p);
            }
            if (glyph == "select")
            {
                var g = new Grid { Width = 16, Height = 16 };
                g.Children.Add(new Ellipse
                {
                    Width = 13, Height = 13,
                    Stroke = ModernTheme.B(color),
                    StrokeThickness = 1.25,
                    Fill = active ? ModernTheme.B(Color.FromArgb(0x22, color.R, color.G, color.B)) : Brushes.Transparent
                });
                g.Children.Add(new System.Windows.Shapes.Path
                {
                    Data = Geometry.Parse("M5.2,8.2 L7.2,10.2 L11.0,6.0"),
                    Stroke = ModernTheme.B(color),
                    StrokeThickness = 1.4,
                    StrokeStartLineCap = PenLineCap.Round,
                    StrokeEndLineCap = PenLineCap.Round,
                    StrokeLineJoin = PenLineJoin.Round
                });
                return g;
            }
            if (glyph == "gear")
            {
                var p = new System.Windows.Shapes.Path { Data = Geometry.Parse("M8,2 L9,3.2 L11,3.1 L11.8,4.8 L13.4,5.5 L13,7.3 L14,8.7 L13,10.1 L13.4,11.9 L11.8,12.6 L11,14.3 L9,14.2 L8,15.4 L7,14.2 L5,14.3 L4.2,12.6 L2.6,11.9 L3,10.1 L2,8.7 L3,7.3 L2.6,5.5 L4.2,4.8 L5,3.1 L7,3.2 Z M8,6 A2,2 0 1 0 8,10 A2,2 0 1 0 8,6"), Fill = ModernTheme.B(color) };
                return CenterIcon(p);
            }
            if (glyph == "temp")
            {
                var p = new System.Windows.Shapes.Path { Data = Geometry.Parse("M5,7 A3,3 0 1 1 11,7 M3,13 C3.5,10.5 5,9.5 8,9.5 C11,9.5 12.5,10.5 13,13 M8,5 L8,9 M6,7 L8,9 L10,7"), Stroke = ModernTheme.B(color), StrokeThickness = 1.25, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round };
                return CenterIcon(p);
            }
            return CenterIcon(new System.Windows.Shapes.Path { Data = Geometry.Parse("M3,8 L13,8"), Stroke = ModernTheme.B(color), StrokeThickness = 1.2 });
        }

        FrameworkElement CenterIcon(FrameworkElement icon)
        {
            var box = new Grid { Width = 16, Height = 16, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            box.Children.Add(icon);
            return box;
        }

        static bool IsSticky(RemoteDevice d)
        {
            var sync = CrossSync.Instance;
            if (!string.IsNullOrEmpty(sync.StickyTargetId)) return string.Equals(sync.StickyTargetId, d.Id, StringComparison.OrdinalIgnoreCase);
            return !string.IsNullOrEmpty(sync.StickyTargetName) && string.Equals(sync.StickyTargetName, d.Name, StringComparison.OrdinalIgnoreCase);
        }

        // ---- Card Lists (Horizontal Tray Strip vs Vertical Side Drawer) ----

        List<ClipItem> VisibleItems(PinboardStore pinboard)
        {
            if (activeShelf != PinboardStore.RecentTabName && pinboard != null)
            {
                var grp = pinboard.FindGroup(activeShelf);
                var pinned = pinboard.ItemsIn(activeShelf);
                var res = new List<ClipItem>();
                for (int i = 0; i < pinned.Count; i++)
                {
                    var p = pinned[i];
                    var dt = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(p.CreatedAtUnix).ToLocalTime();
                    res.Add(new ClipItem
                    {
                        Id = StablePinnedId(p.Id),
                        Kind = ClipKind.Text,
                        Text = p.Text,
                        IsLocal = true,
                        Secret = p.Secret || (grp != null && grp.IsSecretGroup) || SecretDetector.LooksSecret(p.Text),
                        PinnedId = p.Id,
                        Title = p.Title,
                        PinGroup = p.GroupName,
                        PinColorHex = grp == null ? "#FF5A36" : grp.ColorHex,
                        SourceApp = p.Source,
                        At = dt
                    });
                }
                return res;
            }

            var raw = GetHistory == null ? new List<ClipItem>() : GetHistory().ToList();
            var filtered = new List<ClipItem>();
            for (int i = 0; i < raw.Count; i++)
            {
                var it = raw[i];
                if (filterDeviceKey.Length > 0 && it.DeviceKey != filterDeviceKey) continue;
                if (filterKind == "text" && (it.Kind != ClipKind.Text || it.Secret || it.IsLink)) continue;
                if (filterKind == "image" && it.Kind != ClipKind.Image) continue;
                if (filterKind == "link" && !it.IsLink) continue;
                if (filterKind == "secret" && !it.Secret) continue;
                filtered.Add(it);
            }
            return filtered;
        }

        internal static long StablePinnedId(string pinnedId)
        {
            unchecked
            {
                ulong hash = 14695981039346656037UL;
                string value = pinnedId ?? "";
                for (int i = 0; i < value.Length; i++) { hash ^= value[i]; hash *= 1099511628211UL; }
                return -((long)(hash & 0x7FFFFFFFFFFFFFFFUL) + 1L);
            }
        }

        void DetachScroller()
        {
            var prev = scroller.Parent as Panel;
            if (prev != null) prev.Children.Remove(scroller);
        }

        void ScrollBackToStart()
        {
            unseenArrivalsWhileScrolled = 0;
            scrollTarget = 0;
            ScrollHorizontal(-Math.Max(1.0, scroller.HorizontalOffset));
            if (IsOpen) Rebuild();
        }

        FrameworkElement BuildHorizontalStrip(PinboardStore pinboard)
        {
            bool sameShelfForScroll = string.Equals(prevSlotShelf, activeShelf, StringComparison.Ordinal);
            double preservedOffset = sameShelfForScroll ? scroller.HorizontalOffset : 0.0;
            if (!sameShelfForScroll) unseenArrivalsWhileScrolled = 0;
            DetachScroller();
            double cw, ch;
            GetCardSizeDip(out cw, out ch);
            var items = VisibleItems(pinboard);
            lastVisibleItemCount = items.Count;
            double addCardW = (activeShelf != PinboardStore.RecentTabName && pinboard != null) ? (cw + 12.0) : 0.0;
            lastCardsOccupiedWidth = items.Count == 0 && addCardW == 0 ? 0.0 : (16.0 + addCardW + items.Count * (cw + 12.0));
            RefreshChassisArtwork();

            var hStack = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(16, 4, 16, 4)
            };

            if (activeShelf != PinboardStore.RecentTabName && pinboard != null)
            {
                hStack.Children.Add(BuildAddPinnedCard(cw, ch, pinboard));
            }

            if (items.Count == 0 && activeShelf == PinboardStore.RecentTabName)
            {
                hStack.Children.Add(BuildEmpty(true));
            }
            else
            {
                bool sameShelf = string.Equals(prevSlotShelf, activeShelf, StringComparison.Ordinal);
                double stride = cw + 12.0;
                var nextSlots = new Dictionary<long, int>();
                var ease = new System.Windows.Media.Animation.CubicEase { EasingMode = System.Windows.Media.Animation.EasingMode.EaseOut };
                for (int i = 0; i < items.Count; i++)
                {
                    var cardEl = cards.Build(items[i], i, true, cw, ch, true);
                    int oldIdx;
                    if (sameShelf && prevSlotById.TryGetValue(items[i].Id, out oldIdx) && oldIdx != i)
                    {
                        double deltaX = (oldIdx - i) * stride;
                        var shift = new TranslateTransform(deltaX, 0);
                        var tg = cardEl.RenderTransform as TransformGroup;
                        if (tg != null) tg.Children.Add(shift);
                        else cardEl.RenderTransform = shift;
                        shift.BeginAnimation(TranslateTransform.XProperty, new System.Windows.Media.Animation.DoubleAnimation(deltaX, 0, TimeSpan.FromMilliseconds(220)) { EasingFunction = ease });
                    }
                    nextSlots[items[i].Id] = i;
                    hStack.Children.Add(cardEl);
                }
                prevSlotById.Clear();
                foreach (var kv in nextSlots) prevSlotById[kv.Key] = kv.Value;
                prevSlotShelf = activeShelf;
            }

            stripHasCards = items.Count > 0;
            scroller.HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden;
            scroller.VerticalScrollBarVisibility = ScrollBarVisibility.Disabled;
            scroller.Content = hStack;
            scrollTarget = double.NaN;

            var host = new Grid();
            host.Children.Add(scroller);

            leftPageBtn = MakePageButton("‹", HorizontalAlignment.Left, () => ScrollHorizontal(-cw * 2.1));
            backToStartBtn = MakePageButton("⇤", HorizontalAlignment.Left, ScrollBackToStart);
            backToStartBtn.Margin = new Thickness(38, 0, 0, 0);
            backToStartBtn.ToolTip = "回到最新";
            rightPageBtn = MakePageButton("›", HorizontalAlignment.Right, () => ScrollHorizontal(cw * 2.1));
            host.Children.Add(leftPageBtn);
            host.Children.Add(backToStartBtn);
            host.Children.Add(rightPageBtn);

            if (preservedOffset > 24.0)
            {
                double restore = preservedOffset;
                Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(delegate
                {
                    scroller.ScrollToHorizontalOffset(Math.Min(restore, scroller.ScrollableWidth));
                    UpdatePageButtons();
                }));
            }
            else
            {
                Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(UpdatePageButtons));
            }
            return host;
        }

        FrameworkElement BuildVerticalStream(PinboardStore pinboard)
        {
            DetachScroller();
            var items = VisibleItems(pinboard);
            var vStack = new StackPanel { Margin = new Thickness(4, 4, 4, 6) };
            if (activeShelf != PinboardStore.RecentTabName && pinboard != null)
                vStack.Children.Add(BuildAddPinnedCard(320, 56, pinboard));

            if (items.Count == 0 && activeShelf == PinboardStore.RecentTabName)
                vStack.Children.Add(BuildEmpty(false));
            else
            {
                bool sameShelf = string.Equals(prevSlotShelf, activeShelf, StringComparison.Ordinal);
                const double strideY = 196.0;
                var nextSlots = new Dictionary<long, int>();
                var ease = new System.Windows.Media.Animation.CubicEase { EasingMode = System.Windows.Media.Animation.EasingMode.EaseOut };
                for (int i = 0; i < items.Count; i++)
                {
                    var cardEl = cards.Build(items[i], i, false, 330, 180, true);
                    int oldIdx;
                    if (sameShelf && prevSlotById.TryGetValue(items[i].Id, out oldIdx) && oldIdx != i)
                    {
                        double deltaY = (oldIdx - i) * strideY;
                        var shift = new TranslateTransform(0, deltaY);
                        var tg = cardEl.RenderTransform as TransformGroup;
                        if (tg != null) tg.Children.Add(shift);
                        else cardEl.RenderTransform = shift;
                        shift.BeginAnimation(TranslateTransform.YProperty, new System.Windows.Media.Animation.DoubleAnimation(deltaY, 0, TimeSpan.FromMilliseconds(220)) { EasingFunction = ease });
                    }
                    nextSlots[items[i].Id] = i;
                    vStack.Children.Add(cardEl);
                }
                prevSlotById.Clear();
                foreach (var kv in nextSlots) prevSlotById[kv.Key] = kv.Value;
                prevSlotShelf = activeShelf;
            }

            scroller.HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
            scroller.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            scroller.Content = vStack;
            leftPageBtn = rightPageBtn = backToStartBtn = null;
            return scroller;
        }

        Border BuildAddPinnedCard(double w, double h, PinboardStore pinboard)
        {
            var stack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            stack.Children.Add(new TextBlock { Text = "+", FontSize = 24, FontWeight = FontWeights.Light, Foreground = ModernTheme.B(theme.Brand), HorizontalAlignment = HorizontalAlignment.Center });
            stack.Children.Add(new TextBlock { Text = "添加到「" + activeShelf + "」", FontFamily = ModernTheme.UiFont, FontSize = 11.5, Foreground = ModernTheme.B(theme.Muted), Margin = new Thickness(0, 4, 0, 0) });

            var box = new Border
            {
                Width = w, Height = h,
                CornerRadius = new CornerRadius(6),
                Margin = new Thickness(6, 8, 6, 10),
                Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x36, 0xFF, 0xFF, 0xFF)),
                BorderBrush = ModernTheme.B(theme.Brand),
                BorderThickness = new Thickness(1.2),
                Cursor = Cursors.Hand,
                Child = stack
            };
            box.MouseLeftButtonUp += delegate { PromptManualPin(pinboard, activeShelf); };
            return box;
        }

        Border MakePageButton(string glyph, HorizontalAlignment align, Action onClick)
        {
            var b = new Border
            {
                Width = 32, Height = 32, CornerRadius = new CornerRadius(16),
                Background = ModernTheme.B(theme.Dark ? Color.FromArgb(0xCC, 0x26, 0x2A, 0x34) : Color.FromArgb(0xDC, 0xFF, 0xFF, 0xFF)),
                BorderBrush = ModernTheme.B(theme.PanelEdge),
                BorderThickness = new Thickness(1),
                HorizontalAlignment = align,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = align == HorizontalAlignment.Left ? new Thickness(10, 0, 0, 0) : new Thickness(0, 0, 10, 0),
                Cursor = Cursors.Hand,
                Visibility = Visibility.Collapsed,
                Effect = new DropShadowEffect { BlurRadius = 10, ShadowDepth = 2, Opacity = 0.22, Color = Colors.Black },
                Child = new TextBlock
                {
                    Text = glyph, FontSize = 18, FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(theme.Ink),
                    HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, -2, 0, 0)
                }
            };
            b.MouseLeftButtonUp += delegate { if (onClick != null) onClick(); };
            return b;
        }

        void OnScrollerMouseWheel(object sender, MouseWheelEventArgs e)
        {
            if (!IsTopMode) return;
            e.Handled = true;
            ScrollHorizontal(-e.Delta * 0.85);
        }

        /// Eased horizontal scroll: repeated wheel notches accumulate onto one animated target
        /// so the strip glides instead of snapping per notch.
        void ScrollHorizontal(double delta)
        {
            double from = double.IsNaN(scrollTarget) ? scroller.HorizontalOffset : scrollTarget;
            scrollTarget = Math.Max(0, Math.Min(scroller.ScrollableWidth, from + delta));
            if (scrollAnimRunning) return;
            scrollAnimRunning = true;
            scrollTick = delegate
            {
                if (double.IsNaN(scrollTarget))
                {
                    scrollAnimRunning = false;
                    CompositionTarget.Rendering -= scrollTick;
                    return;
                }
                double cur = scroller.HorizontalOffset;
                double next = cur + (scrollTarget - cur) * 0.28;
                if (Math.Abs(scrollTarget - next) < 0.6 || cur == next)
                {
                    scroller.ScrollToHorizontalOffset(scrollTarget);
                    scrollTarget = double.NaN;
                    scrollAnimRunning = false;
                    CompositionTarget.Rendering -= scrollTick;
                    return;
                }
                scroller.ScrollToHorizontalOffset(next);
            };
            CompositionTarget.Rendering += scrollTick;
        }

        void UpdatePageButtons()
        {
            if (leftPageBtn == null || rightPageBtn == null) return;
            bool canLeft = stripHasCards && scroller.HorizontalOffset > 4;
            leftPageBtn.Visibility = canLeft ? Visibility.Visible : Visibility.Collapsed;
            if (backToStartBtn != null)
                backToStartBtn.Visibility = (stripHasCards && scroller.HorizontalOffset > 24) ? Visibility.Visible : Visibility.Collapsed;
            rightPageBtn.Visibility = stripHasCards && (scroller.ScrollableWidth - scroller.HorizontalOffset) > 4 ? Visibility.Visible : Visibility.Collapsed;
        }

        FrameworkElement BuildEmpty(bool horizontal)
        {
            var sp = new StackPanel
            {
                Margin = new Thickness(24, horizontal ? 24 : 44, 24, 24),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            sp.Children.Add(new TextBlock { Text = "📷", FontSize = 28, HorizontalAlignment = HorizontalAlignment.Center, Opacity = 0.7 });
            sp.Children.Add(new TextBlock
            {
                Text = filterDeviceKey.Length == 0 ? "还没有拍立得卡片 — 复制文字或截图即可自动显影" : "该设备暂无同步卡片",
                FontFamily = ModernTheme.UiFont, FontSize = 12.5, Foreground = ModernTheme.B(theme.Muted),
                Margin = new Thickness(0, 8, 0, 0), TextAlignment = TextAlignment.Center
            });
            return sp;
        }

        // ------------------------------------------------------------------ Pinboard prompts

        void RunModalDialog(Action show)
        {
            menuOpen = true;
            closeTimer.Stop();
            bool prevTop = Topmost;
            try
            {
                // Yield topmost while the modal prompt is open so it always rises in front
                // and claims keyboard focus even from a WS_EX_NOACTIVATE drawer.
                Topmost = false;
                if (show != null) show();
            }
            finally
            {
                Topmost = prevTop;
                if (IsOpen && hwnd != IntPtr.Zero)
                {
                    Native.SetWindowPos(hwnd, Native.HWND_TOPMOST, 0, 0, 0, 0,
                        Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
                }
                menuOpen = false;
            }
        }

        void PromptNewGroup(PinboardStore pinboard)
        {
            RunModalDialog(delegate
            {
                string name, unused;
                if (ModernTheme.ShowInputDialog(null, "新建常驻分组", "分组名称（最多 12 字）", "", "例如：地址 / 代码 / 话术", null, null, null, out name, out unused))
                {
                    string color = PinboardStore.PaletteHex[pinboard.Groups.Count % PinboardStore.PaletteHex.Length];
                    var created = pinboard.AddGroup(name, color);
                    if (created != null) { activeShelf = created.Name; Rebuild(); }
                }
            });
        }

        void PromptManualPin(PinboardStore pinboard, string groupName)
        {
            RunModalDialog(delegate
            {
                string title, body;
                if (ModernTheme.ShowInputDialog(null, "添加到「" + groupName + "」", "标题（可留空自动生成）", "", "例如：公司抬头 / SSH 命令", "内容", "", "粘贴或输入要常驻保存的内容…", out title, out body))
                {
                    if (!string.IsNullOrWhiteSpace(body))
                    {
                        var grp = pinboard.FindGroup(groupName);
                        bool secret = (grp != null && grp.IsSecretGroup) || SecretDetector.LooksSecret(body);
                        if (secret)
                        {
                            // Secret remark title prompt: warn it displays in plaintext, block secret material.
                            string suggested = PinboardStore.SuggestedTitle(body, "手动添加", true);
                            if (PinboardStore.ValidateSecretTitle(title, body) == null && !string.IsNullOrEmpty(PinboardStore.CleanTitle(title)))
                                suggested = PinboardStore.CleanTitle(title);
                            string remark;
                            if (!PromptSecretTitle(body, suggested, out remark)) return;
                            title = remark;
                        }
                        pinboard.Pin(body, title, groupName, "手动添加", secret);
                        Rebuild();
                    }
                }
            });
        }

        /// Small clean WPF dialog for a secret remark title (备注名): pre-filled suggestion,
        /// Enter submits, warns it displays in plaintext and blocks any title that IS or
        /// CONTAINS the secret value. Returns false when cancelled.
        bool PromptSecretTitle(string secretText, string suggested, out string title)
        {
            string result = null;
            bool accepted = false;
            var dlg = new Window
            {
                Title = "密钥备注名",
                Width = 400,
                SizeToContent = SizeToContent.Height,
                ResizeMode = ResizeMode.NoResize,
                WindowStartupLocation = WindowStartupLocation.CenterScreen,
                Background = ModernTheme.B(mt.Canvas),
                FontFamily = ModernTheme.UiFont,
                ShowInTaskbar = false,
                Topmost = true
            };

            var root = new StackPanel { Margin = new Thickness(20) };
            root.Children.Add(new TextBlock
            {
                Text = "为这条密钥起一个备注名", FontSize = 14.5, FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary), Margin = new Thickness(0, 0, 0, 10)
            });
            root.Children.Add(new TextBlock
            {
                Text = "⚠ 备注名会明文显示在卡片上，请勿把密钥本身填进去",
                FontSize = 11.5, Foreground = ModernTheme.B(mt.Warning), TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 8)
            });
            TextBox box;
            var input = mt.RoundedInput(out box, "例如：公司邮箱密码 / 生产 API Key", 34);
            box.Text = suggested ?? "";
            input.Margin = new Thickness(0, 0, 0, 6);
            root.Children.Add(input);
            var errBlock = new TextBlock
            {
                FontSize = 11, Foreground = ModernTheme.B(mt.Danger),
                TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10)
            };
            root.Children.Add(errBlock);

            var btns = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            var cancel = mt.SecondaryButton("取消", () => { accepted = false; dlg.Close(); }, 34);
            cancel.Margin = new Thickness(0, 0, 8, 0);
            var ok = mt.PrimaryButton("确定", () => { }, 34);
            Action submit = () =>
            {
                string err = PinboardStore.ValidateSecretTitle(box.Text, secretText);
                if (err != null) { errBlock.Text = err; return; }
                result = PinboardStore.CleanTitle(box.Text);
                accepted = true;
                dlg.Close();
            };
            ok.Click += (s, e) => submit();
            btns.Children.Add(cancel);
            btns.Children.Add(ok);
            root.Children.Add(btns);

            var glassHost = new Border { Child = root };
            dlg.SourceInitialized += delegate { ModernTheme.ApplyGlassBackdrop(dlg, glassHost, mt.Dark); };
            dlg.Content = glassHost;
            dlg.Loaded += delegate { box.Focus(); box.SelectAll(); };
            dlg.KeyDown += (s, e) =>
            {
                if (e.Key == Key.Escape) dlg.Close();
                else if (e.Key == Key.Enter) submit();
            };
            menuOpen = true;
            try { dlg.ShowDialog(); }
            finally { menuOpen = false; }
            title = result;
            return accepted;
        }

        // ------------------------------------------------------------------ Drag & Drop

        void OnWindowDrag(object sender, DragEventArgs e)
        {
            if (e.Data.GetDataPresent("PolaClipItem")) { e.Effects = DragDropEffects.None; e.Handled = true; return; }
            e.Effects = DragDropEffects.Copy;
            e.Handled = true;
            dropText.Text = "⇩  松手放入并同步";
            dropText.FontFamily = ModernTheme.UiFont;
            dropText.FontSize = 14;
            dropText.FontWeight = FontWeights.SemiBold;
            dropText.Foreground = ModernTheme.B(theme.Ink);
            dropText.HorizontalAlignment = HorizontalAlignment.Center;
            dropText.VerticalAlignment = VerticalAlignment.Center;
            dropOverlay.Background = ModernTheme.B(Color.FromArgb(0xD6, theme.Paper.R, theme.Paper.G, theme.Paper.B));
            dropOverlay.BorderBrush = ModernTheme.B(mt.Brand);
            dropOverlay.BorderThickness = new Thickness(2);
            dropOverlay.CornerRadius = new CornerRadius(22);
            dropOverlay.Child = dropText;
            dropOverlay.Visibility = Visibility.Visible;
        }

        // ------------------------------------------------------------------ Card callbacks + Context Menu

        void OnCardHover(ClipItem item, bool entered, FrameworkElement cardEl)
        {
            if (!entered) { hoverTimer.Stop(); hoverItem = null; hoverCard = null; hoverPreview.Dismiss(); return; }
            hoverItem = item; hoverCard = cardEl; hoverTimer.Stop(); hoverTimer.Interval = TimeSpan.FromMilliseconds(400); hoverTimer.Start();
        }

        void OnCardSelect(ClipItem item, bool ctrl, bool shift)
        {
            var visible = VisibleItems(GetPinboard == null ? null : GetPinboard());
            selection.Click(visible.Select(x => x.Id).ToList(), item.Id, ctrl, shift); Rebuild();
        }

        void OnOcrClick(ClipItem item)
        {
            if (item == null || item.Png == null || recognizingIds.Contains(item.Id)) return;
            recognizingIds.Add(item.Id); Rebuild(); if (ShowToast != null) ShowToast("正在离线识别中…（复杂排版偶有误差，建议核对或用「框选」核查）");
            ThreadPool.QueueUserWorkItem(delegate
            {
                try
                {
                    string text = WindowsOcr.Recognize(item.Png);
                    Dispatcher.BeginInvoke(new Action(delegate
                    {
                        recognizingIds.Remove(item.Id); Rebuild();
                        if (string.IsNullOrWhiteSpace(text)) { if (ShowToast != null) ShowToast("未在图片中识别到文字"); return; }
                        if (OnOcrRecognized != null) OnOcrRecognized(text);
                        else SecureClipboard.WriteText(text, SecretDetector.LooksSecret(text) && !Privacy.IsNotSecret(text), 0);
                        string snippet = text.Replace("\r", " ").Replace("\n", " "); if (snippet.Length > 36) snippet = snippet.Substring(0, 36) + "…";
                        if (ShowToast != null) ShowToast("已识别并复制文字（" + text.Length + " 字） " + snippet);
                    }));
                }
                catch (Exception ex) { Dispatcher.BeginInvoke(new Action(delegate { recognizingIds.Remove(item.Id); Rebuild(); if (ShowToast != null) ShowToast("文字识别失败：" + ex.Message); })); }
            });
        }

        void ShowOcrRegions(byte[] png)
        {
            if (png == null || png.Length == 0) return;
            if (!WindowsOcr.IsAvailable)
            {
                if (ShowToast != null) ShowToast(WindowsOcr.MissingLanguageMessage);
                return;
            }
            ImageOcrOverlayWindow.Present(
                png,
                delegate(string text) { OpenBigBang(new ClipItem { Kind = ClipKind.Text, Text = text, IsLocal = true, SourceApp = "OCR 框选" }); },
                delegate(string text)
                {
                    bool secret = SecretDetector.LooksSecret(text) && !Privacy.IsNotSecret(text);
                    SecureClipboard.WriteText(text, secret, secret ? SecretCopyPolicy.BurnSeconds : 0);
                    if (ShowToast != null) ShowToast("已复制 OCR 选区");
                },
                ShowToast);
        }

        void ShowOcrRegionsForItem(ClipItem item)
        {
            if (item != null) ShowOcrRegions(item.Png);
        }

        void OpenBigBang(ClipItem item)
        {
            if (item == null || item.Kind != ClipKind.Text || string.IsNullOrEmpty(item.Text)) return;
            PinDesktopNote(item, StickyNoteMode.Explode);
        }

        void OnCopyCard(ClipItem item, FrameworkElement card)
        {
            bool strip = IsMarkdownStrippedFor(item);
            if (CopyItem != null) CopyItem(item, strip);
            CardFactory.FlashStamp(card);
            Sounds.PlayCopy();
            if (!Pinned)
            {
                closeTimer.Stop();
                closeTimer.Interval = TimeSpan.FromMilliseconds(IsTopMode ? 350 : 800);
                closeTimer.Start();
            }
        }

        void OnCardContextMenu(ClipItem item)
        {
            menuOpen = true;
            closeTimer.Stop();
            var menu = new ContextMenu();
            menu.Closed += delegate { menuOpen = false; };
            var sticky = new MenuItem { Header = "📌 贴到桌面置顶（便利贴）" };
            sticky.Click += delegate { PinDesktopNote(item); };
            menu.Items.Add(sticky);
            if (activeShelf == PinboardStore.RecentTabName && ClearRecent != null)
            {
                var clearRecent = new MenuItem { Header = "清空最近…" };
                clearRecent.Click += delegate { SettingsWindow.ConfirmClearRecent(this, ClearRecent); };
                menu.Items.Add(clearRecent);
            }
            menu.Items.Add(new Separator());

            if (selection.Count > 0)
            {
                var batch = new MenuItem { Header = "批量复制已选 " + selection.Count + " 项" };
                batch.Click += delegate { BatchCopySelection(); };
                menu.Items.Add(batch);
                var clear = new MenuItem { Header = "取消多选" }; clear.Click += delegate { selection.Clear(); Rebuild(); };
                menu.Items.Add(clear); menu.Items.Add(new Separator());
            }

            if (item.Secret && item.PinGroup != PinboardStore.SecretGroupName && SecretDetector.LooksSecret(item.Text))
            {
                var notSecret = new MenuItem { Header = "这不是密码（显示原文）" };
                notSecret.Click += delegate { Privacy.MarkNotSecret(item.Text); Rebuild(); };
                menu.Items.Add(notSecret);
            }

            // Secondary secret action: 3-second plaintext reveal (primary click stays 1-click concealed copy)
            if (item.Secret)
            {
                int seconds = EdgeConfig.Load().SecretRevealSeconds;
                var reveal = new MenuItem { Header = "👁 显影明文 " + (seconds == 0 ? "永久" : seconds + " 秒") };
                reveal.Click += delegate { CardFactory.RevealSecret(item); };
                menu.Items.Add(reveal);
                string otp = Secrets.ExtractOtp(item.Text);
                if (!string.IsNullOrEmpty(otp))
                {
                    var copyOtp = new MenuItem { Header = "复制验证码" };
                    copyOtp.Click += delegate { SecureClipboard.WriteText(otp, true, SecretCopyPolicy.BurnSeconds); };
                    menu.Items.Add(copyOtp);
                }
                string secretValue = Secrets.ExtractSecretValue(item.Text);
                if (!string.IsNullOrEmpty(secretValue))
                {
                    var copySecret = new MenuItem { Header = "仅复制密文" };
                    copySecret.Click += delegate { SecureClipboard.WriteText(secretValue, true, SecretCopyPolicy.BurnSeconds); };
                    menu.Items.Add(copySecret);
                }
                menu.Items.Add(new Separator());
            }

            // Copy options (including Markdown strip!)
            if (item.Kind == ClipKind.Image)
            {
                var copyImage = new MenuItem { Header = "复制图片" }; copyImage.Click += delegate { SecureClipboard.WriteImage(item.Png, false); }; menu.Items.Add(copyImage);
                var ocr = new MenuItem { Header = "识别文字并复制（OCR）" }; ocr.Click += delegate { OnOcrClick(item); }; menu.Items.Add(ocr);
                var save = new MenuItem { Header = "另存为 PNG…" }; save.Click += delegate
                {
                    var dlg = new Microsoft.Win32.SaveFileDialog { Filter = "PNG 图片|*.png", FileName = "polaclip.png" };
                    if (dlg.ShowDialog() == true) File.WriteAllBytes(dlg.FileName, item.Png);
                }; menu.Items.Add(save); menu.Items.Add(new Separator());
            }
            else if (CardActions.IsHttpLink(item.Text))
            {
                var open = new MenuItem { Header = "在浏览器中打开" }; open.Click += delegate { Process.Start(new ProcessStartInfo(item.Text.Trim()) { UseShellExecute = true }); }; menu.Items.Add(open);
                var copyLink = new MenuItem { Header = "复制链接" }; copyLink.Click += delegate { SecureClipboard.WriteText(item.Text.Trim(), false, 0); }; menu.Items.Add(copyLink); menu.Items.Add(new Separator());
            }
            if (item.Kind == ClipKind.Text)
            {
                var explode = new MenuItem { Header = "💥 分词炸开" };
                explode.Click += delegate { OpenBigBang(item); };
                menu.Items.Add(explode);
                var copyRaw = new MenuItem { Header = "复制原文" };
                copyRaw.Click += delegate { if (CopyItem != null) CopyItem(item, false); if (!Pinned) Close(false); };
                menu.Items.Add(copyRaw);

                if (!item.Secret)
                {
                    var copyPlain = new MenuItem { Header = "去 Markdown 标记复制" };
                    copyPlain.Click += delegate { if (CopyItem != null) CopyItem(item, true); if (!Pinned) Close(false); };
                    menu.Items.Add(copyPlain);
                }
                menu.Items.Add(new Separator());
            }

            var pinboard = GetPinboard == null ? null : GetPinboard();
            if (pinboard != null && item.Kind == ClipKind.Text)
            {
                if (!item.IsPinnedEntry)
                {
                    var pinMenu = new MenuItem { Header = "收入常驻分组" };
                    foreach (var g in pinboard.Groups)
                    {
                        var grp = g;
                        var mi = new MenuItem { Header = grp.Name };
                        mi.Click += delegate
                        {
                            string src = item.IsLocal ? item.SourceApp : item.Device;
                            bool secret = item.Secret || grp.IsSecretGroup;
                            if (secret)
                            {
                                string suggested = PinboardStore.SuggestedTitle(item.Text, src, true);
                                string remark;
                                if (!PromptSecretTitle(item.Text, suggested, out remark)) return;
                                pinboard.Pin(item.Text, remark, grp.Name, src, true);
                            }
                            else
                            {
                                pinboard.Pin(item.Text, "", grp.Name, src, false);
                            }
                            Rebuild();
                        };
                        pinMenu.Items.Add(mi);
                    }
                    var newGroup = new MenuItem { Header = "+ 新建分组…" }; newGroup.Click += delegate { PromptNewGroup(pinboard); }; pinMenu.Items.Add(newGroup);
                    menu.Items.Add(pinMenu);
                }
                else
                {
                    var rename = new MenuItem { Header = "重命名标题…" };
                    rename.Click += delegate
                    {
                        RunModalDialog(delegate
                        {
                            string nextTitle, unused;
                            if (ModernTheme.ShowInputDialog(null, "重命名常驻条目", "新标题", item.Title, "输入标题…", null, null, null, out nextTitle, out unused))
                            {
                                pinboard.RenameItem(item.PinnedId, nextTitle);
                                Rebuild();
                            }
                        });
                    };
                    menu.Items.Add(rename);

                    var moveMenu = new MenuItem { Header = "移动到分组" };
                    foreach (var g in pinboard.Groups)
                    {
                        if (g.Name == item.PinGroup) continue;
                        var grp = g;
                        var mi = new MenuItem { Header = grp.Name };
                        mi.Click += delegate { pinboard.MoveItem(item.PinnedId, grp.Name); Rebuild(); };
                        moveMenu.Items.Add(mi);
                    }
                    menu.Items.Add(moveMenu);

                    var remove = new MenuItem { Header = "移出该分组" };
                    remove.Click += delegate { pinboard.RemoveItem(item.PinnedId); Rebuild(); };
                    menu.Items.Add(remove);
                }
                menu.Items.Add(new Separator());
            }

            if (TempSession.Shared.Active && !item.IsPinnedEntry && !item.Secret)
            {
                var temp = new MenuItem { Header = "🤝 发送到临时房间" };
                if (item.Kind == ClipKind.Image)
                    temp.Click += delegate { TempSession.Shared.SendImage(item.Png, "image/png", true); };
                else
                    temp.Click += delegate { TempSession.Shared.SendText(item.Text, true); };
                menu.Items.Add(temp);
                menu.Items.Add(new Separator());
            }

            // Cross-device send options
            var all = new MenuItem { Header = "发送给所有设备" };
            all.Click += delegate { if (SendItem != null) SendItem(item, null); };
            menu.Items.Add(all);

            var devs = GetDevices == null ? new List<RemoteDevice>() : GetDevices().ToList();
            foreach (var d in devs)
            {
                var dev = d;
                var mi = new MenuItem { Header = "➤ 仅发送给 " + DeviceStyle.Glyph(d.Platform, d.Name) + " " + d.Name };
                mi.Click += delegate { if (SendItem != null) SendItem(item, dev); };
                menu.Items.Add(mi);
            }

            if (!item.IsPinnedEntry && activeShelf == PinboardStore.RecentTabName)
            {
                menu.Items.Add(new Separator());
                var removeRecent = new MenuItem { Header = "从历史中移除" };
                removeRecent.Click += delegate { if (RemoveHistoryItem != null) RemoveHistoryItem(item); };
                menu.Items.Add(removeRecent);
            }

            menu.IsOpen = true;
        }

        void BatchCopySelection()
        {
            var ids = selection.SelectedIds;
            var items = VisibleItems(GetPinboard == null ? null : GetPinboard()).Where(x => ids.Contains(x.Id)).ToList();
            var images = items.Where(x => x.Kind == ClipKind.Image && x.Png != null && x.Png.Length > 0).ToList();
            if (images.Count == 1 && items.Count == 1)
            {
                SecureClipboard.WriteImage(images[0].Png, false);
            }
            else if (images.Count > 0)
            {
                var files = new System.Collections.Specialized.StringCollection();
                for (int i = 0; i < images.Count; i++)
                {
                    try { files.Add(SyncTemp.Store.PutPinned(images[i].TempName, images[i].Png, TimeSpan.FromMinutes(10))); }
                    catch (Exception) { }
                }
                SecureClipboard.WriteFileDropList(files);
            }
            else
            {
                SecureClipboard.WriteText(string.Join("\n", items.Where(x => x.Kind == ClipKind.Text).Select(x => IsMarkdownStrippedFor(x) ? MarkdownStripper.Strip(x.Text) : x.Text).ToArray()), false, 0);
            }
            Sounds.PlayCopy();
            int n = selection.Count;
            selection.Clear();
            selectionMode = false;
            Rebuild();
            if (ShowToast != null) ShowToast(images.Count > 1 ? ("已批量复制 " + images.Count + " 张图片（可直接 Ctrl+V 粘贴到微信）") : ("已批量复制 " + n + " 项"));
        }

        public void ResetRecentSelection()
        {
            if (activeShelf == PinboardStore.RecentTabName) selection.Clear();
            Refresh();
        }

        void ShowStickyDropDock(ClipItem item)
        {
            if (!IsOpen || Zone == null) return;
            try
            {
                stickyDock = new StickyDropDockWindow(delegate
                {
                    Dispatcher.BeginInvoke(new Action(delegate { PinDesktopNote(item); }));
                });
                stickyDock.ShowBelow(this, Zone);
            }
            catch (InvalidOperationException) { CloseStickyDropDock(); }
        }

        void CloseStickyDropDock()
        {
            if (stickyDock == null) return;
            stickyDock.Close();
            stickyDock = null;
        }

        void PinDesktopNote(ClipItem item)
        {
            PinDesktopNote(item, StickyNoteMode.Lines);
        }

        void PinDesktopNote(ClipItem item, StickyNoteMode mode)
        {
            if (Zone == null) return;
            var work = Zone.Screen.WorkingArea;
            double scale = Zone.Scale;
            var note = new FloatingStickyNoteWindow(item, theme.Dark, work.Height / scale, work.Width / scale, OnOcrClick, ShowOcrRegions, mode);
            note.Measure(new Size(note.Width, note.MaxHeight));
            double naturalH = Math.Max(note.MinHeight, Math.Min(note.MaxHeight, note.DesiredSize.Height > 0 ? note.DesiredSize.Height : 220));
            var cursor = System.Windows.Forms.Cursor.Position;
            int wPx = (int)Math.Ceiling(note.Width * scale);
            int hPx = (int)Math.Ceiling(naturalH * scale);
            int x = Math.Max(work.Left, Math.Min(work.Right - wPx, cursor.X - wPx / 3));
            int y = Math.Max(work.Top, Math.Min(work.Bottom - hPx, cursor.Y + 14));
            Native.SetWindowPos(new System.Windows.Interop.WindowInteropHelper(note).EnsureHandle(), Native.HWND_TOPMOST,
                x, y, 0, 0, Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
            note.Show();
        }

        void OnDragState(bool on)
        {
            dragging = on;
            if (on) { closeTimer.Stop(); leftAt = null; }
            else CloseStickyDropDock();
        }
    }
}
