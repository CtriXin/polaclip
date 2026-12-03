using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace PolaClip
{
    /// Modern Win11 x Dieter Rams Settings Center with frameless 5-tab segmented icon navigation.
    /// Zero Win98 controls, auto dark/light + DWM rounded chrome + WDA_EXCLUDEFROMCAPTURE.
    sealed class SettingsWindow : Window
    {
        static SettingsWindow current;

        const int PageHome = 0;
        const int PageSkills = 1;
        const int PageAppearance = 2;
        const int PageSync = 3;
        const int PagePinboard = 4;
        const int PageGeneral = 5;
        const int PageAbout = 6;

        readonly Controller ctl;
        readonly CrossSync sync = CrossSync.Instance;
        ModernTheme mt = ModernTheme.Current();
        EdgeConfig cfg;
        CustomTriggerSettings customTriggers;
        bool loading;
        int activeTab;
        int appearanceSubTab;
        int generalSubTab;
        readonly HashSet<string> expandedSkills = new HashSet<string>(StringComparer.Ordinal);
        bool recordingHotkey;
        bool recordingCapture;
        Border recordingPill;

        // Top nav, search & content host
        readonly List<Border> navButtons = new List<Border>();
        readonly List<TextBlock> navLabels = new List<TextBlock>();
        readonly List<Ellipse> navDots = new List<Ellipse>();
        readonly List<Path> navIcons = new List<Path>();
        readonly ContentControl pageHost = new ContentControl();
        TextBox searchBox;
        Button searchClearBtn;
        Border modeBasicBtn;
        Border modeAdvBtn;
        TextBlock modeBasicLbl;
        TextBlock modeAdvLbl;
        Border unreadPill;
        TextBlock unreadPillText;

        // Sync tab live bindings (Protocol v3)
        StackPanel syncRoot;
        string lastShape = "";
        DispatcherTimer syncTicker;
        CheckBox syncEnableToggle;
        CheckBox outboundToggle, pinSecretToggle, syncShotToggle;
        StackPanel pinBulkCard;
        TextBlock pinBulkText;
        Ellipse statusDot;
        TextBlock statusLabel;
        TextBlock transportBadgeText;
        Border transportBadge;
        TextBlock relayStatusText;
        TextBlock noticeText;
        WrapPanel devicesPanel;
        TextBlock feedbackLabel;
        PasswordBox adminTokenBox;
        Expander advExpander;
        TextBox pairBox;
        TextBox lanHostBox;
        StackPanel joinSasPanel;
        TextBlock joinSasText;
        TextBlock joinStatusText;
        Button openPairBtn;
        StackPanel pairPanel;
        TextBlock pairCountdown;
        Border pairShortCodeBox;
        TextBlock pairShortCodeText;
        Button copyShortCodeBtn;
        TextBlock maskedPairingText;
        Button revealPairBtn;
        TextBlock pendingText;
        TextBox sasBox;
        StackPanel sasConfirmationCard;
        TextBlock sasConfirmationText;
        TextBlock pairMessage;
        TextBox relayDefaultBox;
        TextBox deviceBox;
        bool pairingRevealed;
        DispatcherTimer revealTimer;
        string probedRelay;
        bool sasFocusDone;
        bool setupCrossNet;
        bool showPublicRelayTerms = true;
        TextBox selfHostRelayBox;

        static int MapLegacyTab(int tab)
        {
            switch (tab)
            {
                case 0: return PageHome;
                case 1: return PageAppearance;
                case 2: return PageSync;
                case 3: return PagePinboard;
                case 4: return PageGeneral;
                default: return Math.Max(PageHome, Math.Min(PageAbout, tab));
            }
        }

        public static void ShowSingleton(Controller ctl, int tab)
        {
            int mapped = MapLegacyTab(tab);
            if (current != null)
            {
                if (current.WindowState == WindowState.Minimized) current.WindowState = WindowState.Normal;
                if (tab == 1) current.appearanceSubTab = 2;
                if (tab == 4) current.generalSubTab = 1;
                current.SwitchTab(mapped);
                current.Show();
                current.BringToFront();
                return;
            }
            var win = new SettingsWindow(ctl, tab);
            current = win;
            win.Closed += delegate { if (current == win) current = null; };
            win.Show();
            win.BringToFront();
        }

        void BringToFront()
        {
            try
            {
                Topmost = true;
                Activate();
                var h = new WindowInteropHelper(this).Handle;
                if (h != IntPtr.Zero) Native.SetForegroundWindow(h);
                Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(delegate
                {
                    Topmost = false;
                    Activate();
                }));
            }
            catch (Exception) { }
        }

        public static void ApplyCaptureProtectionIfOpen()
        {
            if (current == null) return;
            try { Native.ExcludeFromCapture(new WindowInteropHelper(current).Handle); }
            catch (Exception) { }
        }

        /// Used by --selftest-ui to instantiate and verify every tab cleanly.
        public void SelectTabForTest(int tab) { SwitchTab(tab); }

        /// Silent offscreen 2x PNG audit dump for visual parity verification against macOS screenshots.
        public static void DumpAuditScreenshots(Controller ctl, string outDir)
        {
            System.IO.Directory.CreateDirectory(outDir);

            // 1. Dump PolaroidChassis light & dark on realistic frosted top-tray card backdrop (640x240 @ 2x)
            Action<bool, string> dumpChassis = (dark, name) =>
            {
                var bg = new Border
                {
                    Width = 620,
                    Height = 250,
                    CornerRadius = new CornerRadius(22),
                    Background = ModernTheme.B(dark ? Color.FromArgb(0xEE, 0x1D, 0x1E, 0x22) : Color.FromArgb(0xF6, 0xF7, 0xF7, 0xF9)),
                    BorderBrush = ModernTheme.B(dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x18, 0x00, 0x00, 0x00)),
                    BorderThickness = new Thickness(1),
                    ClipToBounds = true
                };
                var g = new Grid();
                var bmp = PolaroidChassis.RenderCached(620, 210, dark, false, false, 0, true, 0, 60, 2.0);
                var img = new Image { Source = bmp, Width = 620, Height = 210, VerticalAlignment = VerticalAlignment.Bottom, Stretch = Stretch.Fill };
                RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
                g.Children.Add(img);
                bg.Child = g;
                SaveElementPng(bg, 620, 250, System.IO.Path.Combine(outDir, name));
            };
            dumpChassis(false, "chassis-light.png");
            dumpChassis(true, "chassis-dark.png");

            // 2. Dump SettingsWindow Home, Skills (expanded), Appearance (Style + Motion), About
            var win = new SettingsWindow(ctl, 0);
            win.Width = 880;
            win.Height = 720;
            Action<int, int, bool, string> dumpTab = (tab, sub, expandAll, file) =>
            {
                win.appearanceSubTab = sub;
                win.expandedSkills.Clear();
                if (expandAll)
                {
                    win.expandedSkills.Add("sticky");
                    win.expandedSkills.Add("screenshot");
                    win.expandedSkills.Add("shield");
                    win.expandedSkills.Add("markdown");
                }
                win.SwitchTab(tab);
                var fe = win.Content as FrameworkElement;
                if (fe != null) SaveElementPng(fe, 880, 720, System.IO.Path.Combine(outDir, file));
            };
            dumpTab(PageHome, 0, false, "settings-home.png");
            dumpTab(PageSkills, 0, true, "settings-skills.png");
            dumpTab(PageAppearance, 0, false, "settings-appearance-paper.png");
            dumpTab(PageAppearance, 1, false, "settings-appearance-motion.png");
            dumpTab(PageAppearance, 2, false, "settings-appearance-trigger.png");
            dumpTab(PageAbout, 0, false, "settings-about.png");

            // Dump real 2D FBM PaperBurn mid-burn sticky note preview (progress=0.45)
            try
            {
                var sampleCard = new Border
                {
                    Width = 340,
                    Height = 196,
                    CornerRadius = new CornerRadius(14),
                    Background = ModernTheme.B(Color.FromRgb(0xF9, 0xF6, 0xF0)),
                    BorderBrush = ModernTheme.B(Color.FromArgb(0x66, 0xFF, 0x5A, 0x36)),
                    BorderThickness = new Thickness(1.2),
                    Padding = new Thickness(16, 12, 16, 12)
                };
                var sp = new StackPanel();
                sp.Children.Add(new TextBlock { Text = "📌 桌面置顶 · 临时密钥", FontFamily = ModernTheme.UiFont, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(Color.FromRgb(0x6E, 0x6A, 0x64)), Margin = new Thickness(0, 0, 0, 10) });
                sp.Children.Add(new TextBlock { Text = "HOST   relay.polaclip.internal", FontFamily = ModernTheme.MonoFont, FontSize = 13, Foreground = ModernTheme.B(Color.FromRgb(0x26, 0x24, 0x22)), Margin = new Thickness(0, 0, 0, 6) });
                sp.Children.Add(new TextBlock { Text = "TOKEN  pk_live_984a7c2e...", FontFamily = ModernTheme.MonoFont, FontSize = 13, Foreground = ModernTheme.B(Color.FromRgb(0x26, 0x24, 0x22)), Margin = new Thickness(0, 0, 0, 12) });
                sp.Children.Add(new TextBlock { Text = "● 复制后自动触发 2D FBM 焦化焚毁", FontFamily = ModernTheme.UiFont, FontSize = 11, Foreground = ModernTheme.B(Color.FromRgb(0xFF, 0x5A, 0x36)) });
                sampleCard.Child = sp;
                sampleCard.Measure(new Size(340, 196));
                sampleCard.Arrange(new Rect(0, 0, 340, 196));
                sampleCard.UpdateLayout();

                var eng = PaperBurnEngine.CreateFromVisual(sampleCard, 3.41f);
                if (eng != null)
                {
                    eng.RenderFrame(0.45f, 0.48f);
                    var stage = new Border
                    {
                        Width = 380,
                        Height = 236,
                        Background = ModernTheme.B(Color.FromRgb(0x1C, 0x1E, 0x24)),
                        Padding = new Thickness(20),
                        Child = new Image { Source = eng.Bitmap, Stretch = Stretch.Fill }
                    };
                    SaveElementPng(stage, 380, 236, System.IO.Path.Combine(outDir, "sticky-burn.png"));
                }
            }
            catch (Exception) { }

            // Dump real CardFactory image card with hovered unified [识字 | 框选] OCR split capsule
            try
            {
                byte[] demoPng;
                using (var bmp = new System.Drawing.Bitmap(320, 200))
                using (var g = System.Drawing.Graphics.FromImage(bmp))
                using (var ms = new System.IO.MemoryStream())
                {
                    using (var br = new System.Drawing.Drawing2D.LinearGradientBrush(
                        new System.Drawing.Rectangle(0, 0, 320, 200),
                        System.Drawing.Color.FromArgb(24, 28, 42),
                        System.Drawing.Color.FromArgb(236, 140, 52), 35f))
                    {
                        g.FillRectangle(br, 0, 0, 320, 200);
                    }
                    bmp.Save(ms, System.Drawing.Imaging.ImageFormat.Png);
                    demoPng = ms.ToArray();
                }
                var cf = new CardFactory(Theme.Current(), null, null, null, null, null, null, null, null);
                cf.ShowOcrRegions = delegate { };
                var imgItem = new ClipItem { Kind = ClipKind.Image, Png = demoPng, IsLocal = true, SourceApp = "explorer" };
                var cardFe = cf.Build(imgItem, 0, true, 172, 200, false) as Border;
                if (cardFe != null)
                {
                    // Reveal OCR split capsule to inspect hovered layout
                    var rootGrid = cardFe.Child as Grid;
                    if (rootGrid != null)
                    {
                        foreach (UIElement el in rootGrid.Children)
                        {
                            var cg = el as Grid;
                            if (cg != null && cg.Children.Count > 0)
                            {
                                var photoGrid = cg.Children[0] as FrameworkElement;
                                var pill = photoGrid == null ? null : photoGrid.Tag as Border;
                                if (pill != null) pill.Opacity = 1.0;
                            }
                        }
                    }
                    var cardStage = new Border
                    {
                        Width = 220,
                        Height = 240,
                        Background = ModernTheme.B(Color.FromRgb(0xD8, 0xDC, 0xE2)),
                        Padding = new Thickness(24, 20, 24, 20),
                        Child = cardFe
                    };
                    SaveElementPng(cardStage, 220, 240, System.IO.Path.Combine(outDir, "ocr-card-pill.png"));
                }
            }
            catch (Exception) { }
        }

        static void SaveElementPng(FrameworkElement fe, double width, double height, string path)
        {
            fe.Measure(new Size(width, height));
            fe.Arrange(new Rect(0, 0, width, height));
            fe.UpdateLayout();
            var rtb = new System.Windows.Media.Imaging.RenderTargetBitmap(
                (int)Math.Round(width * 1.5), (int)Math.Round(height * 1.5), 144, 144, PixelFormats.Pbgra32);
            rtb.Render(fe);
            var enc = new System.Windows.Media.Imaging.PngBitmapEncoder();
            enc.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(rtb));
            using (var fs = System.IO.File.Create(path)) enc.Save(fs);
        }

        SettingsWindow(Controller ctl, int tab)
        {
            this.ctl = ctl;
            cfg = EdgeConfig.Load();
            customTriggers = ctl.CustomTriggers;

            Title = "PolaClip 设置";
            Width = 880;
            Height = 720;
            MinWidth = 760;
            MinHeight = 600;
            ResizeMode = ResizeMode.CanResize;
            WindowStartupLocation = WindowStartupLocation.Manual;
            try
            {
                var scr = Screens.UnderPointer();
                double sc = Screens.ScaleOf(scr);
                var wa = scr.WorkingArea;
                Left = (wa.Left / sc) + Math.Max(0, ((wa.Width / sc) - Width) * 0.5);
                Top = (wa.Top / sc) + Math.Max(0, ((wa.Height / sc) - Height) * 0.5);
            }
            catch (Exception)
            {
                WindowStartupLocation = WindowStartupLocation.CenterScreen;
            }
            Background = ModernTheme.B(mt.Canvas);
            Foreground = ModernTheme.B(mt.TextPrimary);
            FontFamily = ModernTheme.UiFont;
            try
            {
                Icon = Imaging.CreateBitmapSourceFromHIcon(ctl.TrayIcon.Handle, Int32Rect.Empty,
                    System.Windows.Media.Imaging.BitmapSizeOptions.FromEmptyOptions());
            }
            catch (Exception) { }

            var root = new Grid();
            root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(204) });
            root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var navBar = BuildTopNavBar();
            Grid.SetColumn(navBar, 0);
            root.Children.Add(navBar);

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Padding = new Thickness(32, 26, 32, 28),
                Content = pageHost
            };
            mt.ApplyModernScrollBar(scroll);
            var contentCanvas = new Border
            {
                Background = ModernTheme.B(mt.Canvas),
                Child = scroll
            };
            Grid.SetColumn(contentCanvas, 1);
            root.Children.Add(contentCanvas);
            var glassHost = new Border { Child = root };
            Content = glassHost;

            SourceInitialized += delegate
            {
                ModernTheme.ApplyGlassBackdrop(this, glassHost, mt.Dark);
            };
            Loaded += delegate
            {
                if (tab == 1) appearanceSubTab = 2;
                if (tab == 4) generalSubTab = 1;
                SwitchTab(MapLegacyTab(tab));
                // Align with macOS 05b4dc2: prevent searchBox from grabbing focus flash on first open.
                Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(delegate
                {
                    try { Keyboard.ClearFocus(); } catch (Exception) { }
                }));
            };
            Closed += delegate
            {
                ctl.SetAdjustMode(false);
                sync.Changed -= OnSyncChanged;
                AppUpdaterHost.Shared.StateChanged -= OnUpdaterChanged;
                if (syncTicker != null) syncTicker.Stop();
                if (revealTimer != null) revealTimer.Stop();
            };
            sync.Changed += OnSyncChanged;
            AppUpdaterHost.Shared.StateChanged += OnUpdaterChanged;
            PreviewKeyDown += OnShortcutKeyDown;
        }

        void OnUpdaterChanged(object sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(delegate
            {
                if (activeTab == PageAbout)
                    pageHost.Content = BuildAboutTab();
            }));
        }

        void OnShortcutKeyDown(object sender, KeyEventArgs e)
        {
            if (!recordingHotkey) return;
            if (e.Key == Key.Escape)
            {
                StopShortcutRecording();
                e.Handled = true;
                return;
            }
            if (e.Key == Key.LeftCtrl || e.Key == Key.RightCtrl || e.Key == Key.LeftAlt || e.Key == Key.RightAlt
                || e.Key == Key.LeftShift || e.Key == Key.RightShift || e.Key == Key.LWin || e.Key == Key.RWin) return;
            HotkeyModifiers modifiers = HotkeyModifiers.None;
            ModifierKeys pressed = Keyboard.Modifiers;
            if ((pressed & ModifierKeys.Control) != 0) modifiers |= HotkeyModifiers.Control;
            if ((pressed & ModifierKeys.Alt) != 0) modifiers |= HotkeyModifiers.Alt;
            if ((pressed & ModifierKeys.Shift) != 0) modifiers |= HotkeyModifiers.Shift;
            if ((pressed & ModifierKeys.Windows) != 0) modifiers |= HotkeyModifiers.Windows;
            var hotkey = new ShortcutHotkey(modifiers, (uint)KeyInterop.VirtualKeyFromKey(e.Key));
            if (!hotkey.IsValid) return;
            if (ctl.ApplyCustomTriggerSettings(UpdateHotkey(hotkey, recordingCapture)))
            {
                customTriggers = ctl.CustomTriggers;
                StopShortcutRecording();
                SwitchTab(activeTab);
            }
            e.Handled = true;
        }

        CustomTriggerSettings UpdateHotkey(ShortcutHotkey value, bool capture)
        {
            var next = CustomTriggerSettings.Load(new AppSettingsStore());
            if (capture) next.CaptureHotkey = value;
            else next.DrawerHotkey = value;
            return next;
        }

        void StopShortcutRecording()
        {
            recordingHotkey = false;
            if (recordingPill != null) recordingPill.BorderBrush = ModernTheme.B(mt.Border);
            recordingPill = null;
        }

        Border ShortcutPill(string text, bool capture)
        {
            var label = new TextBlock
            {
                Text = text,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 11.5,
                Foreground = ModernTheme.B(mt.TextPrimary),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            var clear = new TextBlock
            {
                Text = "×",
                FontFamily = ModernTheme.UiFont,
                FontSize = 14,
                Foreground = ModernTheme.B(mt.TextMuted),
                Margin = new Thickness(8, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Cursor = Cursors.Hand,
                ToolTip = "清除"
            };
            var content = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
            content.Children.Add(label);
            content.Children.Add(clear);
            var pill = new Border
            {
                MinWidth = 104,
                Height = 30,
                CornerRadius = new CornerRadius(15),
                BorderThickness = new Thickness(1),
                BorderBrush = ModernTheme.B(mt.Border),
                Background = ModernTheme.B(mt.CardSubtle),
                Padding = new Thickness(10, 0, 10, 0),
                Cursor = Cursors.Hand,
                Child = content
            };
            pill.MouseLeftButtonUp += delegate
            {
                StopShortcutRecording();
                recordingHotkey = true;
                recordingCapture = capture;
                recordingPill = pill;
                pill.BorderBrush = ModernTheme.B(mt.Brand);
                label.Text = "按下组合键…";
            };
            pill.MouseRightButtonUp += delegate
            {
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                if (capture) next.CaptureHotkey = new ShortcutHotkey();
                else next.DrawerHotkey = new ShortcutHotkey();
                ctl.ApplyCustomTriggerSettings(next);
                customTriggers = ctl.CustomTriggers;
                SwitchTab(activeTab);
            };
            clear.MouseLeftButtonUp += delegate(object sender, MouseButtonEventArgs e)
            {
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                if (capture) next.CaptureHotkey = new ShortcutHotkey();
                else next.DrawerHotkey = new ShortcutHotkey();
                if (ctl.ApplyCustomTriggerSettings(next))
                {
                    customTriggers = ctl.CustomTriggers;
                    SwitchTab(activeTab);
                }
                e.Handled = true;
            };
            return pill;
        }

        ComboBox TriggerCombo(string[] items, int selected, Action<int> changed)
        {
            var box = new ComboBox
            {
                Width = 160,
                Height = 30,
                ItemsSource = items,
                SelectedIndex = Math.Max(0, Math.Min(items.Length - 1, selected)),
                FontFamily = ModernTheme.UiFont
            };
            box.SelectionChanged += delegate
            {
                if (!loading && box.SelectedIndex >= 0 && changed != null) changed(box.SelectedIndex);
            };
            return box;
        }

        UIElement BuildShortcutCard()
        {
            var root = new StackPanel();
            root.Children.Add(mt.SectionHeader("快捷唤出与自定义快捷键"));
            root.Children.Add(mt.SubText("点击键帽后直接按下组合键，Esc 取消，右键恢复默认或清除。"));

            var drawerRow = new Grid { Margin = new Thickness(0, 8, 0, 5) };
            drawerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            drawerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            drawerRow.Children.Add(new TextBlock { Text = "打开 / 收起暗盒（主快捷键）", FontSize = 12.5, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            var drawerPill = ShortcutPill(ShortcutDisplay.Label(customTriggers.DrawerHotkey), false);
            Grid.SetColumn(drawerPill, 1);
            drawerRow.Children.Add(drawerPill);
            root.Children.Add(drawerRow);

            var quickRow = new Grid { Margin = new Thickness(0, 5, 0, 5) };
            quickRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            quickRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            quickRow.Children.Add(new TextBlock { Text = "原地快捷唤出", FontSize = 12.5, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            string[] quick = { "关闭", "双击左 Alt", "双击右 Alt", "双击左 Ctrl", "双击右 Ctrl", "双击左 Shift", "双击右 Shift", "鼠标侧键 4", "鼠标侧键 5", "中键长按" };
            int quickIndex = customTriggers.DoubleTap == DoubleTapModifier.LeftAlt ? 1 :
                (customTriggers.DoubleTap == DoubleTapModifier.RightAlt ? 2 :
                (customTriggers.DoubleTap == DoubleTapModifier.LeftCtrl ? 3 :
                (customTriggers.DoubleTap == DoubleTapModifier.RightCtrl ? 4 :
                (customTriggers.DoubleTap == DoubleTapModifier.LeftShift ? 5 :
                (customTriggers.DoubleTap == DoubleTapModifier.RightShift ? 6 :
                (customTriggers.MouseButton == MouseTriggerOption.XButton1 ? 7 :
                (customTriggers.MouseButton == MouseTriggerOption.XButton2 ? 8 :
                (customTriggers.MouseButton == MouseTriggerOption.MiddleLongPress ? 9 : 0))))))));
            var quickBox = TriggerCombo(quick, quickIndex, delegate(int index)
            {
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                next.DoubleTap = DoubleTapModifier.None;
                next.MouseButton = MouseTriggerOption.None;
                if (index == 1) next.DoubleTap = DoubleTapModifier.LeftAlt;
                else if (index == 2) next.DoubleTap = DoubleTapModifier.RightAlt;
                else if (index == 3) next.DoubleTap = DoubleTapModifier.LeftCtrl;
                else if (index == 4) next.DoubleTap = DoubleTapModifier.RightCtrl;
                else if (index == 5) next.DoubleTap = DoubleTapModifier.LeftShift;
                else if (index == 6) next.DoubleTap = DoubleTapModifier.RightShift;
                else if (index == 7) next.MouseButton = MouseTriggerOption.XButton1;
                else if (index == 8) next.MouseButton = MouseTriggerOption.XButton2;
                else if (index == 9) next.MouseButton = MouseTriggerOption.MiddleLongPress;
                if (ctl.ApplyCustomTriggerSettings(next)) { customTriggers = ctl.CustomTriggers; SwitchTab(activeTab); }
            });
            Grid.SetColumn(quickBox, 1);
            quickRow.Children.Add(quickBox);
            root.Children.Add(quickRow);

            var captureRow = new Grid { Margin = new Thickness(0, 5, 0, 5) };
            captureRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            captureRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            captureRow.Children.Add(new TextBlock { Text = "一键截屏快门", FontSize = 12.5, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            var capturePill = ShortcutPill(ShortcutDisplay.Label(customTriggers.CaptureHotkey), true);
            Grid.SetColumn(capturePill, 1);
            captureRow.Children.Add(capturePill);
            root.Children.Add(captureRow);
            root.Children.Add(mt.SubText("截图快捷键默认关闭，避免占用系统已有组合键。"));
            return mt.CardBox(root);
        }

        // ------------------------------------------------------------------ Top Frameless Segmented Icon Nav

        Border BuildTopNavBar()
        {
            var rail = new Border
            {
                Width = 204,
                Background = ModernTheme.B(mt.NavBg),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0, 0, 1, 0),
                Padding = new Thickness(14, 20, 14, 16)
            };
            var layout = new Grid();
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            layout.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var brand = new StackPanel { Margin = new Thickness(2, 0, 0, 14) };
            var brandRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var mark = ModernTheme.BuildBrandMark(26);
            mark.Margin = new Thickness(0, 0, 9, 0);
            brandRow.Children.Add(mark);
            brandRow.Children.Add(new TextBlock
            {
                Text = "PolaClip",
                FontFamily = ModernTheme.UiFont,
                FontSize = 15.5,
                FontWeight = FontWeights.Bold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                VerticalAlignment = VerticalAlignment.Center
            });
            brand.Children.Add(brandRow);
            Grid.SetRow(brand, 0);
            layout.Children.Add(brand);

            var searchWrap = new Grid { Margin = new Thickness(0, 0, 0, 14) };
            var searchBorder = mt.RoundedInput(out searchBox, "搜索设置…", 31, false);
            searchBorder.CornerRadius = new CornerRadius(9);
            searchBorder.Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x12, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x0D, 0x00, 0x00, 0x00));
            searchBorder.BorderThickness = new Thickness(0);
            searchBorder.Padding = new Thickness(18, 0, 20, 0);
            searchBox.Padding = new Thickness(10, 0, 4, 0);
            searchBox.TextChanged += delegate { OnSearchChanged(); };
            searchWrap.Children.Add(searchBorder);
            searchWrap.Children.Add(new Path
            {
                Data = Geometry.Parse("M5.2,1.2 A4,4 0 1 0 5.2,9.2 A4,4 0 1 0 5.2,1.2 M8.2,8.2 L11,11"),
                Stroke = ModernTheme.B(mt.TextMuted),
                StrokeThickness = 1.35,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                Width = 11.5,
                Height = 11.5,
                Stretch = Stretch.Uniform,
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(10, 0, 0, 0),
                IsHitTestVisible = false
            });
            searchClearBtn = new Button
            {
                Content = "×",
                Width = 22,
                Height = 22,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 5, 0),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Foreground = ModernTheme.B(mt.TextMuted),
                FontSize = 15,
                Cursor = Cursors.Hand,
                Visibility = Visibility.Collapsed,
                ToolTip = "清空搜索"
            };
            searchClearBtn.Click += delegate { searchBox.Text = ""; };
            searchWrap.Children.Add(searchClearBtn);
            Grid.SetRow(searchWrap, 1);
            layout.Children.Add(searchWrap);

            var navStack = new StackPanel();
            string[] titles = { "首页", "能力", "外观与唤出", "多设备", "钉板", "通用", "关于" };
            string[] geometries =
            {
                "M2,6 L6,2 L10,6 M3,5.5 L3,10.5 L9,10.5 L9,5.5",
                "M2,2 L5.2,2 L5.2,5.2 L2,5.2 Z M6.8,2 L10,2 L10,5.2 L6.8,5.2 Z M2,6.8 L5.2,6.8 L5.2,10 L2,10 Z M6.8,6.8 L10,6.8 L10,10 L6.8,10 Z",
                "M6,1 L9,5 L7,6 L8,11 L4,11 L5,6 L3,5 Z",
                "M1,4 L5,4 L5,2 L9,6 L5,10 L5,8 L1,8 Z M11,4 L7,4 L7,2 L3,6 L7,10 L7,8 L11,8 Z",
                "M6,1 L7.4,4.3 L11,4.6 L8.2,7 L9,10.5 L6,8.7 L3,10.5 L3.8,7 L1,4.6 L4.6,4.3 Z",
                "M6,2 L7.2,2 L7.6,3.4 L8.9,3.9 L10.1,3.2 L10.9,4.1 L10.2,5.3 L10.2,6.7 L10.9,7.9 L10.1,8.8 L8.9,8.1 L7.6,8.6 L7.2,10 L6,10 L5.6,8.6 L4.3,8.1 L3.1,8.8 L2.3,7.9 L3,6.7 L3,5.3 L2.3,4.1 L3.1,3.2 L4.3,3.9 L5.6,3.4 Z",
                "M6,1.5 A4.5,4.5 0 1 1 5.99,1.5 Z M6,5.2 L6,8.5 M6,3.6 L6,3.9"
            };
            for (int i = 0; i < titles.Length; i++)
            {
                if (i == PagePinboard)
                {
                    navStack.Children.Add(new Border
                    {
                        Height = 1,
                        Background = ModernTheme.B(mt.Divider),
                        Margin = new Thickness(8, 8, 8, 8)
                    });
                }
                int idx = i;
                var row = new Grid { Height = 35, Cursor = Cursors.Hand };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var icon = new Path
                {
                    Data = Geometry.Parse(geometries[i]),
                    Stroke = ModernTheme.B(mt.TextSecondary),
                    StrokeThickness = 1.25,
                    Fill = Brushes.Transparent,
                    Width = 13.5,
                    Height = 13.5,
                    Stretch = Stretch.Uniform,
                    VerticalAlignment = VerticalAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Left
                };
                row.Children.Add(icon);
                var label = new TextBlock
                {
                    Text = titles[i],
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 12.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    VerticalAlignment = VerticalAlignment.Center
                };
                Grid.SetColumn(label, 1);
                row.Children.Add(label);
                var dot = new Ellipse
                {
                    Width = 5.5,
                    Height = 5.5,
                    Fill = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)),
                    Visibility = HasUnreadForPage(i) ? Visibility.Visible : Visibility.Collapsed,
                    ToolTip = "此页有待看提示",
                    VerticalAlignment = VerticalAlignment.Center
                };
                Grid.SetColumn(dot, 2);
                row.Children.Add(dot);
                var hit = new Border
                {
                    CornerRadius = new CornerRadius(9),
                    Padding = new Thickness(9, 0, 9, 0),
                    Margin = new Thickness(0, 1, 0, 1),
                    Child = row,
                    Cursor = Cursors.Hand,
                    Background = Brushes.Transparent
                };
                hit.MouseEnter += delegate { if (idx != activeTab) hit.Background = ModernTheme.B(mt.CardSubtle); };
                hit.MouseLeave += delegate { if (idx != activeTab) hit.Background = Brushes.Transparent; };
                hit.MouseLeftButtonUp += delegate
                {
                    if (searchBox != null && !string.IsNullOrEmpty(searchBox.Text)) searchBox.Text = "";
                    SwitchTab(idx);
                };
                navStack.Children.Add(hit);
                navButtons.Add(hit);
                navLabels.Add(label);
                navDots.Add(dot);
                navIcons.Add(icon);
            }
            Grid.SetRow(navStack, 2);
            layout.Children.Add(navStack);

            var bottom = new StackPanel();
            var mode = BuildModeTogglePill();
            mode.HorizontalAlignment = HorizontalAlignment.Left;
            bottom.Children.Add(mode);
            unreadPillText = new TextBlock
            {
                FontFamily = ModernTheme.UiFont,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)),
                VerticalAlignment = VerticalAlignment.Center
            };
            var unreadRow = new DockPanel();
            var unreadChev = new TextBlock { Text = "›", FontSize = 12, Foreground = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(unreadChev, Dock.Right);
            unreadRow.Children.Add(unreadChev);
            var unreadLeft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            unreadLeft.Children.Add(new Ellipse { Width = 6, Height = 6, Fill = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)), Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
            unreadLeft.Children.Add(unreadPillText);
            unreadRow.Children.Add(unreadLeft);
            unreadPill = new Border
            {
                CornerRadius = new CornerRadius(9),
                Background = ModernTheme.B(Color.FromArgb(mt.Dark ? (byte)0x26 : (byte)0x16, 0x0A, 0x84, 0xFF)),
                Padding = new Thickness(10, 6, 10, 6),
                Margin = new Thickness(0, 8, 0, 0),
                Cursor = Cursors.Hand,
                Visibility = Visibility.Collapsed,
                Child = unreadRow
            };
            unreadPill.MouseLeftButtonUp += delegate
            {
                var unread = SettingsCatalog.UnreadEntries(Privacy.SeenUpdateBadges, null);
                if (unread.Count > 0) NavigateToCatalogEntry(unread[0]);
            };
            bottom.Children.Add(unreadPill);
            var statusRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(2, 10, 0, 2), VerticalAlignment = VerticalAlignment.Center };
            statusRow.Children.Add(new Ellipse
            {
                Width = 7, Height = 7,
                Fill = ModernTheme.B(mt.Success),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 6, 0)
            });
            int onlineOther = sync.OnlineDevices.Count;
            statusRow.Children.Add(new TextBlock
            {
                Text = (sync.IsPaired && onlineOther > 0) ? ("已连接 · " + onlineOther + " 台在线") : "本机运行中",
                FontFamily = ModernTheme.UiFont,
                FontSize = 11.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                VerticalAlignment = VerticalAlignment.Center
            });
            bottom.Children.Add(statusRow);
            bottom.Children.Add(new TextBlock
            {
                Text = AppVersionInfo.VersionDisplay,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 9.5,
                Foreground = ModernTheme.B(mt.TextMuted),
                Margin = new Thickness(15, 2, 0, 0)
            });
            Grid.SetRow(bottom, 3);
            layout.Children.Add(bottom);
            rail.Child = layout;
            RefreshModeToggle();
            RefreshNavBadges();
            return rail;
        }

        Border BuildModeTogglePill()
        {
            var host = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            modeBasicLbl = new TextBlock { Text = "常规", FontFamily = ModernTheme.UiFont, FontSize = 11.2, VerticalAlignment = VerticalAlignment.Center };
            modeBasicBtn = new Border
            {
                CornerRadius = new CornerRadius(6.5),
                Padding = new Thickness(9, 4, 9, 4),
                Cursor = Cursors.Hand,
                Child = modeBasicLbl,
                ToolTip = "仅展示日常高频核心设置，界面更清爽"
            };
            modeBasicBtn.MouseLeftButtonUp += delegate
            {
                if (!Privacy.AdvancedSettingsMode) return;
                Privacy.AdvancedSettingsMode = false;
                RefreshModeToggle();
                if (searchBox == null || string.IsNullOrWhiteSpace(searchBox.Text)) SwitchTab(activeTab);
            };

            modeAdvLbl = new TextBlock { Text = "高级", FontFamily = ModernTheme.UiFont, FontSize = 11.2, VerticalAlignment = VerticalAlignment.Center };
            modeAdvBtn = new Border
            {
                CornerRadius = new CornerRadius(6.5),
                Padding = new Thickness(9, 4, 9, 4),
                Cursor = Cursors.Hand,
                Child = modeAdvLbl,
                ToolTip = "一键展开全部精细参数、自定义中继与备份策略"
            };
            modeAdvBtn.MouseLeftButtonUp += delegate
            {
                if (Privacy.AdvancedSettingsMode) return;
                Privacy.AdvancedSettingsMode = true;
                RefreshModeToggle();
                if (searchBox == null || string.IsNullOrWhiteSpace(searchBox.Text)) SwitchTab(activeTab);
            };

            host.Children.Add(modeBasicBtn);
            host.Children.Add(modeAdvBtn);
            return new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x18, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x0E, 0x00, 0x00, 0x00)),
                Padding = new Thickness(2.5),
                Margin = new Thickness(0, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = host
            };
        }

        void RefreshModeToggle()
        {
            if (modeBasicBtn == null || modeAdvBtn == null) return;
            bool adv = Privacy.AdvancedSettingsMode;
            Color activeBg = mt.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Colors.White;
            modeBasicBtn.Background = !adv ? ModernTheme.B(activeBg) : Brushes.Transparent;
            modeBasicLbl.Foreground = !adv ? ModernTheme.B(mt.TextPrimary) : ModernTheme.B(mt.TextSecondary);
            modeBasicLbl.FontWeight = !adv ? FontWeights.SemiBold : FontWeights.Normal;
            modeAdvBtn.Background = adv ? ModernTheme.B(activeBg) : Brushes.Transparent;
            modeAdvLbl.Foreground = adv ? ModernTheme.B(mt.TextPrimary) : ModernTheme.B(mt.TextSecondary);
            modeAdvLbl.FontWeight = adv ? FontWeights.SemiBold : FontWeights.Normal;
        }

        void AcknowledgeBadge(string badgeId, bool rebuildPage)
        {
            if (string.IsNullOrEmpty(badgeId) || !Privacy.IsUpdateBadgeUnread(badgeId)) return;
            Privacy.MarkUpdateBadgeSeen(badgeId);
            RefreshNavBadges();
            if (!rebuildPage) return;
            if (searchBox != null && !string.IsNullOrWhiteSpace(searchBox.Text)) OnSearchChanged();
            else SwitchTab(activeTab);
        }

        UIElement WrapAcknowledgeArea(UIElement child, string badgeId)
        {
            bool unread = Privacy.IsUpdateBadgeUnread(badgeId);
            if (!unread) return child;
            var hit = new Border
            {
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand,
                Child = child
            };
            hit.MouseLeftButtonUp += (s, e) =>
            {
                AcknowledgeBadge(badgeId, true);
            };
            return hit;
        }

        UIElement BuildExpandAdvancedCard(string summary)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var left = new StackPanel { Margin = new Thickness(0, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center };
            left.Children.Add(new TextBlock
            {
                Text = "高级微调项已默认收起",
                FontSize = 12.2,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary)
            });
            left.Children.Add(new TextBlock
            {
                Text = summary,
                FontSize = 11.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 2, 0, 0)
            });
            grid.Children.Add(left);

            var btn = mt.SecondaryButton("展开高级微调", () =>
            {
                Privacy.AdvancedSettingsMode = true;
                RefreshModeToggle();
                SwitchTab(activeTab);
            }, 30);
            btn.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(btn, 1);
            grid.Children.Add(btn);
            return mt.CardBox(grid, new Thickness(14, 11, 14, 11));
        }

        bool HasUnreadForPage(int page)
        {
            switch (page)
            {
                case PageAppearance: return Privacy.HasUnreadUpdateBadges(1);
                case PageSync: return Privacy.HasUnreadUpdateBadges(2);
                case PagePinboard: return Privacy.HasUnreadUpdateBadges(3);
                case PageGeneral: return Privacy.HasUnreadUpdateBadges(0) || Privacy.HasUnreadUpdateBadges(4);
                default: return false;
            }
        }

        void NavigateToCatalogEntry(SettingsSearchEntry entry)
        {
            if (entry == null) { SwitchTab(PageHome); return; }
            if (entry.Id == "general.accentTheme" || entry.Id == "general.highContrast" || entry.Id == "general.photoPaperStyle")
            {
                appearanceSubTab = 0;
                SwitchTab(PageAppearance);
                return;
            }
            if (entry.Id == "general.sound")
            {
                appearanceSubTab = 1;
                SwitchTab(PageAppearance);
                return;
            }
            if (entry.Id == "trigger.edge" || entry.TabIndex == 1)
            {
                appearanceSubTab = 2;
                SwitchTab(PageAppearance);
                return;
            }
            if (entry.Id == "about.autoDownloadUpdates")
            {
                SwitchTab(PageAbout);
                return;
            }
            if (entry.Id == "general.stripMarkdown")
            {
                expandedSkills.Add("markdown");
                SwitchTab(PageSkills);
                return;
            }
            if (entry.Id == "general.stickyAutoBurn")
            {
                expandedSkills.Add("sticky");
                SwitchTab(PageSkills);
                return;
            }
            if (entry.TabIndex == 2) { SwitchTab(PageSync); return; }
            if (entry.TabIndex == 3) { SwitchTab(PagePinboard); return; }
            if (entry.TabIndex == 4)
            {
                generalSubTab = 1;
                SwitchTab(PageGeneral);
                return;
            }
            generalSubTab = 0;
            SwitchTab(PageGeneral);
        }

        void RefreshNavBadges()
        {
            for (int i = 0; i < navDots.Count; i++)
                navDots[i].Visibility = HasUnreadForPage(i) ? Visibility.Visible : Visibility.Collapsed;
            int total = Privacy.UnreadUpdateBadgeCount;
            bool searching = searchBox != null && !string.IsNullOrWhiteSpace(searchBox.Text);
            if (unreadPill != null)
            {
                unreadPill.Visibility = (total > 0 && !searching) ? Visibility.Visible : Visibility.Collapsed;
                if (unreadPillText != null) unreadPillText.Text = total + " 项待看";
            }
        }

        void OnSearchChanged()
        {
            string q = searchBox == null ? "" : (searchBox.Text ?? "");
            bool searching = !string.IsNullOrWhiteSpace(q);
            if (searchClearBtn != null) searchClearBtn.Visibility = string.IsNullOrEmpty(q) ? Visibility.Collapsed : Visibility.Visible;
            RefreshNavBadges();
            if (searching)
            {
                ctl.SetAdjustMode(false);
                pageHost.Content = BuildSearchResultsView(q);
            }
            else
            {
                SwitchTab(activeTab);
            }
        }

        UIElement BuildSearchResultsView(string query)
        {
            var root = new StackPanel();
            var results = SettingsCatalog.Search(query);
            if (results.Count == 0)
            {
                var empty = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 48, 0, 0) };
                empty.Children.Add(new TextBlock { Text = "未找到与「" + query.Trim() + "」相关的设置项", FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), HorizontalAlignment = HorizontalAlignment.Center });
                empty.Children.Add(new TextBlock { Text = "可尝试搜索：截图、图片、闪电、密钥、防投屏、快捷键、音效、微光", FontSize = 11.8, Foreground = ModernTheme.B(mt.TextMuted), Margin = new Thickness(0, 6, 0, 0), HorizontalAlignment = HorizontalAlignment.Center });
                root.Children.Add(empty);
                return root;
            }

            var card = new StackPanel();
            card.Children.Add(mt.SectionHeader("搜索结果（" + results.Count + "）"));
            for (int i = 0; i < results.Count; i++)
            {
                if (i > 0) card.Children.Add(mt.Hairline());
                var entry = results[i];
                var row = new Grid { Margin = new Thickness(0, 4, 0, 4) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var left = new StackPanel { Margin = new Thickness(0, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center };
                var titleRow = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
                bool isNew = Privacy.IsUpdateBadgeUnread(entry.BadgeId);
                if (isNew) titleRow.Children.Add(MakeNewBadge(entry.BadgeLabel, entry.ChangeNote, entry.BadgeId));
                titleRow.Children.Add(new TextBlock
                {
                    Text = entry.Title, FontFamily = ModernTheme.UiFont, FontSize = 12.6, FontWeight = FontWeights.Medium,
                    Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center
                });
                titleRow.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ModernTheme.B(mt.CardSubtle),
                    Padding = new Thickness(6, 1, 6, 1),
                    Margin = new Thickness(6, 0, 0, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock { Text = entry.TabName, FontSize = 10.2, Foreground = ModernTheme.B(mt.TextMuted) }
                });
                if (entry.IsAdvanced)
                {
                    titleRow.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(8),
                        Background = ModernTheme.B(Color.FromArgb(0x20, 0xFF, 0x5A, 0x36)),
                        Padding = new Thickness(6, 1, 6, 1),
                        Margin = new Thickness(5, 0, 0, 0),
                        VerticalAlignment = VerticalAlignment.Center,
                        Child = new TextBlock { Text = "高级", FontSize = 10.0, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Brand) }
                    });
                }
                left.Children.Add(titleRow);
                left.Children.Add(new TextBlock
                {
                    Text = (isNew && !string.IsNullOrEmpty(entry.ChangeNote)) ? entry.ChangeNote : entry.Subtitle,
                    FontSize = 11.2, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 2, 0, 0)
                });
                row.Children.Add(WrapAcknowledgeArea(left, entry.BadgeId));

                var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                if (!string.IsNullOrEmpty(entry.ToggleKey))
                {
                    var key = entry.ToggleKey;
                    var badgeId = entry.BadgeId;
                    var sw = mt.ToggleSwitch(GetToggleValue(key), v =>
                    {
                        SetToggleValue(key, v);
                        if (!string.IsNullOrEmpty(badgeId))
                        {
                            Privacy.MarkUpdateBadgeSeen(badgeId);
                            RefreshNavBadges();
                        }
                    });
                    sw.Margin = new Thickness(0, 0, 8, 0);
                    right.Children.Add(sw);
                }
                var jumpBtn = mt.SecondaryButton("前往", () =>
                {
                    if (!string.IsNullOrEmpty(entry.BadgeId)) Privacy.MarkUpdateBadgeSeen(entry.BadgeId);
                    if (entry.IsAdvanced && !Privacy.AdvancedSettingsMode)
                    {
                        Privacy.AdvancedSettingsMode = true;
                        RefreshModeToggle();
                    }
                    RefreshNavBadges();
                    searchBox.Text = "";
                    NavigateToCatalogEntry(entry);
                }, 26);
                jumpBtn.FontSize = 11;
                jumpBtn.Padding = new Thickness(10, 0, 10, 0);
                right.Children.Add(jumpBtn);

                Grid.SetColumn(right, 1);
                row.Children.Add(right);
                card.Children.Add(row);
            }
            root.Children.Add(mt.CardBox(card));
            return root;
        }

        bool GetToggleValue(string key)
        {
            switch (key)
            {
                case StickySettings.AutoBurnKey: return StickySettings.GetAutoBurn(new AppSettingsStore());
                case "stripMarkdown": return Privacy.StripMarkdownByDefault;
                case "nonClobber": return Settings.Get("sync.nonClobber", true);
                case "otpAutoCopy": return Settings.Get("otp.autoCopy", true);
                case "sound": return Settings.Get("sound", true);
                case "opensAtLogin": return Settings.OpensAtLogin;
                case "syncEnabled": return sync.Enabled;
                case "outboundSync": return Privacy.OutboundSyncEnabled;
                case "syncScreenshots": return Privacy.SyncScreenshots;
                case "pinSyncSecrets": return sync.PinSyncSecretEnabled;
                case "excludeFromCapture": return Privacy.ExcludeFromCapture;
                case "syncSecrets": return Privacy.SyncSecrets;
                case "showPlaintextOtp": return Privacy.ShowPlaintextOtpInToast;
                case "glowLocalText": return Privacy.GlowOnLocalText;
                case "glowLocalImage": return Privacy.GlowOnLocalImage;
                case "glowRemoteArrival": return Privacy.GlowOnRemoteArrival;
                case "loadFavicons": return Privacy.LoadFavicons;
                case "appearance.highContrast": return Settings.HighContrast;
                case "autoDownloadUpdates": return Settings.AutoDownloadUpdates;
                default: return false;
            }
        }

        void SetToggleValue(string key, bool v)
        {
            switch (key)
            {
                case StickySettings.AutoBurnKey: StickySettings.SetAutoBurn(new AppSettingsStore(), v); break;
                case "stripMarkdown": Privacy.StripMarkdownByDefault = v; break;
                case "nonClobber": Settings.Set("sync.nonClobber", v); break;
                case "otpAutoCopy": Settings.Set("otp.autoCopy", v); break;
                case "sound": Settings.Set("sound", v); break;
                case "opensAtLogin": try { Settings.OpensAtLogin = v; } catch (Exception) { } break;
                case "syncEnabled": if (!v || sync.IsPaired) sync.Enabled = v; break;
                case "outboundSync": Privacy.OutboundSyncEnabled = v; break;
                case "syncScreenshots": Privacy.SyncScreenshots = v; break;
                case "pinSyncSecrets": sync.PinSyncSecretEnabled = v; break;
                case "excludeFromCapture": Privacy.ExcludeFromCapture = v; ctl.RefreshCaptureProtection(); break;
                case "syncSecrets": Privacy.SyncSecrets = v; break;
                case "showPlaintextOtp": Privacy.ShowPlaintextOtpInToast = v; break;
                case "glowLocalText": Privacy.GlowOnLocalText = v; break;
                case "glowLocalImage": Privacy.GlowOnLocalImage = v; break;
                case "glowRemoteArrival": Privacy.GlowOnRemoteArrival = v; break;
                case "loadFavicons": Privacy.LoadFavicons = v; break;
                case "appearance.highContrast": Settings.HighContrast = v; ctl.RefreshAppearance(); break;
                case "autoDownloadUpdates":
                    Settings.AutoDownloadUpdates = v;
                    AppUpdaterHost.Shared.HandleAutoDownloadPreferenceChanged(v);
                    break;
            }
        }

        UIElement MakeNewBadge(string label, string note, string badgeId)
        {
            string tag = string.IsNullOrEmpty(label) ? "新" : label;
            string tip = string.IsNullOrEmpty(note) ? "点击即可标记为已了解" : (note + "\n（点击可标记为已了解）");
            var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(new Ellipse
            {
                Width = 6.5, Height = 6.5,
                Fill = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)),
                Margin = new Thickness(0, 0, 4, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            sp.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ModernTheme.B(Color.FromArgb(0x24, 0x0A, 0x84, 0xFF)),
                Padding = new Thickness(5, 1, 5, 1),
                Child = new TextBlock { Text = tag, FontSize = 9.8, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)) }
            });
            var wrap = new Border
            {
                Background = Brushes.Transparent,
                Margin = new Thickness(0, 0, 6, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Cursor = Cursors.Hand,
                ToolTip = tip,
                Child = sp
            };
            wrap.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                AcknowledgeBadge(badgeId, true);
            };
            return wrap;
        }

        UIElement BuildTabUpdateBanner(int tabIndex)
        {
            var unread = SettingsCatalog.UnreadEntries(Privacy.SeenUpdateBadges, tabIndex);
            if (unread.Count == 0) return null;
            var box = new StackPanel();
            var head = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var hl = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            hl.Children.Add(new Ellipse
            {
                Width = 7, Height = 7,
                Fill = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)),
                Margin = new Thickness(0, 0, 6, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            hl.Children.Add(new TextBlock
            {
                Text = "本页待查看提醒（" + unread.Count + "）",
                FontSize = 12.2, FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF)),
                VerticalAlignment = VerticalAlignment.Center
            });
            head.Children.Add(hl);
            if (unread.Count > 1)
            {
                var okBtn = mt.SecondaryButton("本页全部已知", () =>
                {
                    Privacy.MarkTabBadgesSeen(tabIndex);
                    RefreshNavBadges();
                    SwitchTab(activeTab);
                }, 24);
                okBtn.FontSize = 11;
                okBtn.Padding = new Thickness(10, 0, 10, 0);
                Grid.SetColumn(okBtn, 1);
                head.Children.Add(okBtn);
            }
            box.Children.Add(head);

            foreach (var item in unread)
            {
                var capturedId = item.BadgeId;
                var row = new Grid { Margin = new Thickness(0, 2, 0, 2) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var left = new StackPanel { Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
                var titleLine = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
                titleLine.Children.Add(MakeNewBadge(item.BadgeLabel, item.ChangeNote, capturedId));
                titleLine.Children.Add(new TextBlock
                {
                    Text = item.Title,
                    FontSize = 11.8, FontWeight = FontWeights.Medium,
                    Foreground = ModernTheme.B(mt.TextPrimary),
                    VerticalAlignment = VerticalAlignment.Center
                });
                left.Children.Add(titleLine);
                if (!string.IsNullOrEmpty(item.ChangeNote))
                {
                    left.Children.Add(new TextBlock
                    {
                        Text = item.ChangeNote,
                        FontSize = 11.1, Foreground = ModernTheme.B(mt.TextSecondary),
                        TextWrapping = TextWrapping.Wrap,
                        Margin = new Thickness(0, 2, 0, 0)
                    });
                }
                row.Children.Add(left);

                var itemOk = mt.SecondaryButton("已知", () => AcknowledgeBadge(capturedId, true), 22);
                itemOk.FontSize = 10.5;
                itemOk.Padding = new Thickness(8, 0, 8, 0);
                itemOk.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(itemOk, 1);
                row.Children.Add(itemOk);

                var rowCard = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x28, 0x00, 0x00, 0x00) : Color.FromArgb(0x88, 0xFF, 0xFF, 0xFF)),
                    Padding = new Thickness(10, 6, 8, 6),
                    Margin = new Thickness(0, 3, 0, 0),
                    Cursor = Cursors.Hand,
                    Child = row
                };
                rowCard.MouseLeftButtonUp += delegate { AcknowledgeBadge(capturedId, true); };
                box.Children.Add(rowCard);
            }
            return new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ModernTheme.B(Color.FromArgb(mt.Dark ? (byte)0x22 : (byte)0x14, 0x0A, 0x84, 0xFF)),
                BorderBrush = ModernTheme.B(Color.FromArgb(0x55, 0x0A, 0x84, 0xFF)),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(14, 10, 14, 10),
                Margin = new Thickness(0, 0, 0, 12),
                Child = box
            };
        }

        void RefreshSettingsTheme()
        {
            mt = ModernTheme.Current();
            Background = ModernTheme.B(mt.Canvas);
            RefreshModeToggle();
            SwitchTab(activeTab);
            ctl.RefreshAppearance();
        }

        void SwitchTab(int tab)
        {
            activeTab = Math.Max(PageHome, Math.Min(PageAbout, tab));
            Color activeNavBg = mt.Dark ? Color.FromArgb(0x1E, 0xFF, 0xFF, 0xFF) : Colors.White;
            for (int i = 0; i < navButtons.Count; i++)
            {
                bool on = i == activeTab;
                navButtons[i].CornerRadius = new CornerRadius(11);
                navButtons[i].Background = on ? ModernTheme.B(activeNavBg) : Brushes.Transparent;
                navButtons[i].BorderBrush = on ? ModernTheme.B(mt.Border) : Brushes.Transparent;
                navButtons[i].BorderThickness = new Thickness(on ? 0.75 : 0);
                navButtons[i].Effect = on
                    ? new System.Windows.Media.Effects.DropShadowEffect { Color = Colors.Black, BlurRadius = 10, ShadowDepth = 1.5, Direction = 270, Opacity = mt.Dark ? 0.28 : 0.06 }
                    : null;
                navLabels[i].Foreground = on ? ModernTheme.B(mt.TextPrimary) : ModernTheme.B(mt.TextSecondary);
                navLabels[i].FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium;
                if (i < navIcons.Count)
                    navIcons[i].Stroke = ModernTheme.B(on ? mt.TextPrimary : mt.TextSecondary);
                if (i < navDots.Count)
                    navDots[i].Fill = ModernTheme.B(Color.FromRgb(0x0A, 0x84, 0xFF));
            }

            ctl.SetAdjustMode(activeTab == PageAppearance && appearanceSubTab == 2);

            switch (activeTab)
            {
                case PageHome:
                    pageHost.Content = BuildHomeTab();
                    break;
                case PageSkills:
                    pageHost.Content = BuildSkillsTab();
                    break;
                case PageAppearance:
                    pageHost.Content = BuildPage("外观与唤出", "主题配色、4 款画廊相纸、声音动效与 Windows 防遮挡唤出方式", BuildAppearanceAndTriggerTab());
                    break;
                case PageSync:
                    pageHost.Content = BuildPage("多设备", "Protocol v3 端到端加密、配对与局域网高速直连", BuildSyncTab());
                    RefreshSyncFromModel();
                    break;
                case PagePinboard:
                    pageHost.Content = BuildPage("钉板", "管理常驻条目、密钥暗盒与加密备份策略", BuildPinboardTab());
                    break;
                case PageGeneral:
                    pageHost.Content = BuildPage("通用", "全局快捷键、开机启动、录屏隐私与本机临时缓存", BuildGeneralUnifiedTab());
                    break;
                case PageAbout:
                    pageHost.Content = BuildAboutTab();
                    break;
            }
        }

        UIElement BuildPillSubTabs(string[] labels, int selectedIndex, Action<int> onSelect)
        {
            Color trackBg = mt.Dark ? Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xEE, 0xEF, 0xF3);
            Color activeBg = mt.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Colors.White;
            var row = new StackPanel { Orientation = Orientation.Horizontal };
            for (int i = 0; i < labels.Length; i++)
            {
                int idx = i;
                bool active = idx == selectedIndex;
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(14),
                    Padding = new Thickness(14, 6, 14, 6),
                    Margin = new Thickness(i == 0 ? 0 : 2, 0, 0, 0),
                    Background = active ? ModernTheme.B(activeBg) : Brushes.Transparent,
                    Effect = active
                        ? new System.Windows.Media.Effects.DropShadowEffect { Color = Colors.Black, BlurRadius = 6, ShadowDepth = 1.5, Direction = 270, Opacity = mt.Dark ? 0.28 : 0.08 }
                        : null,
                    Cursor = Cursors.Hand,
                    Child = new TextBlock
                    {
                        Text = labels[i],
                        FontFamily = ModernTheme.UiFont,
                        FontSize = 12.2,
                        FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ModernTheme.B(active ? mt.TextPrimary : mt.TextSecondary)
                    }
                };
                pill.MouseLeftButtonUp += delegate
                {
                    if (idx != selectedIndex && onSelect != null) onSelect(idx);
                };
                row.Children.Add(pill);
            }
            return new Border
            {
                CornerRadius = new CornerRadius(17),
                Padding = new Thickness(3),
                Margin = new Thickness(0, 0, 0, 14),
                HorizontalAlignment = HorizontalAlignment.Left,
                Background = ModernTheme.B(trackBg),
                Child = row
            };
        }

        string CurrentTriggerSummary()
        {
            var parts = new List<string>();
            if (Settings.Get("edge.enabled", true))
            {
                if (cfg.Placement == PlacementMode.Right) parts.Add("右侧贴边");
                else if (cfg.Placement == PlacementMode.Left) parts.Add("左侧贴边");
                else if (cfg.Placement == PlacementMode.Both) parts.Add("左右双侧");
                else parts.Add("顶部正中");
            }
            if (customTriggers.Corners != ScreenCorner.None)
                parts.Add("屏幕边角");
            if (parts.Count == 0)
                parts.Add(ShortcutDisplay.Label(customTriggers.DrawerHotkey));
            return string.Join(" + ", parts.ToArray());
        }

        UIElement BuildHomeTab()
        {
            var root = new StackPanel();

            // Flagship seamless radial ambient glow hero (centered softly inside bounds so alpha hits 0 before any edge)
            var heroBrush = new RadialGradientBrush
            {
                Center = new Point(0.5, 0.38),
                GradientOrigin = new Point(0.5, 0.30),
                RadiusX = 0.48,
                RadiusY = 0.60
            };
            heroBrush.GradientStops.Add(new GradientStop(mt.Dark ? Color.FromArgb(0x26, mt.Brand.R, mt.Brand.G, mt.Brand.B) : Color.FromArgb(0x1C, mt.Brand.R, mt.Brand.G, mt.Brand.B), 0.0));
            heroBrush.GradientStops.Add(new GradientStop(mt.Dark ? Color.FromArgb(0x0C, mt.Brand.R, mt.Brand.G, mt.Brand.B) : Color.FromArgb(0x09, mt.Brand.R, mt.Brand.G, mt.Brand.B), 0.50));
            heroBrush.GradientStops.Add(new GradientStop(Color.FromArgb(0x00, mt.Brand.R, mt.Brand.G, mt.Brand.B), 0.96));
            var heroWrap = new Border
            {
                Background = heroBrush,
                Padding = new Thickness(14, 16, 14, 14),
                Margin = new Thickness(0, -8, 0, 10)
            };
            var heroStack = new StackPanel();
            heroStack.Children.Add(new TextBlock
            {
                Text = "PolaClip",
                FontFamily = ModernTheme.UiFont,
                FontSize = 28,
                FontWeight = FontWeights.Bold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                HorizontalAlignment = HorizontalAlignment.Center
            });
            heroStack.Children.Add(new TextBlock
            {
                Text = "像拍立得一样，随手定格每一条灵感与截图",
                FontFamily = ModernTheme.UiFont,
                FontSize = 12.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 4, 0, 16)
            });

            // 4-column borderless airy metrics bar
            var statsGrid = new Grid();
            for (int i = 0; i < 4; i++)
                statsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            int pinCount = 0;
            foreach (var g in ctl.Pinboard.Groups) pinCount += ctl.Pinboard.CountIn(g.Name);
            int devCount = Math.Max(1, sync.IsPaired ? sync.OnlineDevices.Count : 1);
            string[,] stats =
            {
                { "暗盒记录", ctl.HistoryCount.ToString(CultureInfo.InvariantCulture) + " 条" },
                { "截图定格", ctl.ImageHistoryCount.ToString(CultureInfo.InvariantCulture) + " 张" },
                { "常驻钉板", pinCount.ToString(CultureInfo.InvariantCulture) + " 项" },
                { "在线设备", devCount.ToString(CultureInfo.InvariantCulture) + " 台" }
            };
            for (int i = 0; i < 4; i++)
            {
                var col = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
                col.Children.Add(new TextBlock
                {
                    Text = stats[i, 0],
                    FontSize = 11,
                    Foreground = ModernTheme.B(mt.TextMuted),
                    HorizontalAlignment = HorizontalAlignment.Center
                });
                col.Children.Add(new TextBlock
                {
                    Text = stats[i, 1],
                    FontSize = 19,
                    FontWeight = FontWeights.Bold,
                    Foreground = ModernTheme.B(mt.TextPrimary),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 4, 0, 0)
                });
                Grid.SetColumn(col, i);
                statsGrid.Children.Add(col);
            }
            heroStack.Children.Add(statsGrid);
            heroWrap.Child = heroStack;
            root.Children.Add(heroWrap);

            // 3 floating quick cards in 1 row (matches macOS Home: 唤出暗盒 / 桌面便利贴 / 截图与轻标注)
            var quick3 = new Grid { Margin = new Thickness(0, 0, 0, 12) };
            quick3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            quick3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
            quick3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            quick3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
            quick3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var settingsStore = new AppSettingsStore();
            bool stickyBurn = StickySettings.GetAutoBurn(settingsStore);
            var c1 = MakeHomeQuickCard(
                "唤出暗盒",
                "滑向边缘 / 边角或按快捷键",
                new[] { CurrentTriggerSummary(), ShortcutDisplay.Label(customTriggers.DrawerHotkey) },
                delegate { appearanceSubTab = 2; SwitchTab(PageAppearance); });
            Grid.SetColumn(c1, 0);
            quick3.Children.Add(c1);

            var c2 = MakeHomeQuickCard(
                "桌面便利贴",
                "把卡片拖出暗盒即置顶",
                new[] { "拖出松手", stickyBurn ? "复制即焚" : "手动焚毁" },
                delegate { expandedSkills.Add("sticky"); SwitchTab(PageSkills); });
            Grid.SetColumn(c2, 2);
            quick3.Children.Add(c2);

            var c3 = MakeHomeQuickCard(
                "截图与轻标注",
                "截完秒入，悬停可 OCR 识字",
                new[] { "自动收集", "OCR 炸词" },
                delegate { expandedSkills.Add("screenshot"); SwitchTab(PageSkills); });
            Grid.SetColumn(c3, 4);
            quick3.Children.Add(c3);
            root.Children.Add(quick3);

            // Full-width island toggle row matching macOS Home
            var mainToggleStack = new StackPanel();
            CheckBox homeSyncSw;
            mainToggleStack.Children.Add(mt.ToggleRow(
                "自动同步剪贴板与新截图",
                "在任意应用中复制文字、链接或系统截屏，自动安静收入暗盒并按需加密同步",
                Privacy.OutboundSyncEnabled,
                v => { Privacy.OutboundSyncEnabled = v; },
                out homeSyncSw));
            root.Children.Add(mt.CardBox(mainToggleStack, new Thickness(16, 12, 16, 12), new Thickness(0, 0, 0, 14)));

            // Section header: 常用玩法 + ▶ 试演一次收纸效果
            var playHead = new DockPanel { Margin = new Thickness(2, 0, 2, 10) };
            var demoLink = new StackPanel { Orientation = Orientation.Horizontal, Cursor = Cursors.Hand, VerticalAlignment = VerticalAlignment.Center };
            demoLink.Children.Add(new Border
            {
                Width = 16, Height = 16, CornerRadius = new CornerRadius(8),
                Background = ModernTheme.B(mt.Brand),
                Margin = new Thickness(0, 0, 5, 0),
                Child = new TextBlock { Text = "▶", FontSize = 8, Foreground = Brushes.White, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(1, 0, 0, 0) }
            });
            demoLink.Children.Add(new TextBlock
            {
                Text = "试演一次收纸效果",
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.Brand),
                VerticalAlignment = VerticalAlignment.Center
            });
            demoLink.MouseLeftButtonUp += delegate { ctl.PreviewScreenshotAnimation(); };
            DockPanel.SetDock(demoLink, Dock.Right);
            playHead.Children.Add(demoLink);
            playHead.Children.Add(new TextBlock
            {
                Text = "常用玩法",
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextSecondary),
                VerticalAlignment = VerticalAlignment.Center
            });
            root.Children.Add(playHead);

            // Bottom 2 studio-gradient scenario cards (matches raw-settings-home-flagship.png)
            var sceneGrid = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            sceneGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            sceneGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
            sceneGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var scene1 = BuildHomeScenarioCard(
                mt.Dark ? Color.FromRgb(0x36, 0x26, 0x20) : Color.FromRgb(0xFC, 0xEA, 0xE0),
                mt.Dark ? Color.FromRgb(0x2A, 0x23, 0x20) : Color.FromRgb(0xFA, 0xF2, 0xEC),
                BuildMiniStickyScenarioArtwork(),
                "拖成桌面便利贴",
                "核对截图或账号密码时拖到桌面置顶，原地 OCR 识字，用完一键焚毁。",
                delegate { OnboardingGuideWindow.ShowManual(ctl, 2); });
            Grid.SetColumn(scene1, 0);
            sceneGrid.Children.Add(scene1);

            var scene2 = BuildHomeScenarioCard(
                mt.Dark ? Color.FromRgb(0x1E, 0x29, 0x3A) : Color.FromRgb(0xDD, 0xE9, 0xF8),
                mt.Dark ? Color.FromRgb(0x20, 0x25, 0x30) : Color.FromRgb(0xED, 0xF2, 0xF9),
                BuildMiniAnnotatorScenarioArtwork(true),
                "发图前顺手标两笔",
                "不打断默认截屏流，悬停卡片即可 OCR 框选炸词、涂鸦圈选与马赛克打码。",
                delegate { OnboardingGuideWindow.ShowManual(ctl, 1); });
            Grid.SetColumn(scene2, 2);
            sceneGrid.Children.Add(scene2);
            root.Children.Add(sceneGrid);
            return root;
        }

        Border BuildHomeScenarioCard(Color gradTop, Color gradBottom, UIElement artwork, string title, string desc, Action onClick)
        {
            var outer = new Border
            {
                Background = ModernTheme.B(mt.Card),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(16),
                ClipToBounds = true,
                Cursor = Cursors.Hand
            };
            var sp = new StackPanel();
            var stage = new Border
            {
                Height = 112,
                Padding = new Thickness(14, 12, 14, 12),
                Background = new LinearGradientBrush(gradTop, gradBottom, 90),
                Child = artwork
            };
            sp.Children.Add(stage);
            var body = new StackPanel { Margin = new Thickness(15, 12, 15, 14) };
            body.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 14,
                FontWeight = FontWeights.Bold,
                Foreground = ModernTheme.B(mt.TextPrimary)
            });
            body.Children.Add(new TextBlock
            {
                Text = desc,
                FontSize = 11.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 16.5,
                Margin = new Thickness(0, 4, 0, 0)
            });
            sp.Children.Add(body);
            outer.Child = sp;
            outer.MouseEnter += delegate { outer.BorderBrush = ModernTheme.B(mt.Brand); };
            outer.MouseLeave += delegate { outer.BorderBrush = ModernTheme.B(mt.Border); };
            outer.MouseLeftButtonUp += delegate { if (onClick != null) onClick(); };
            return outer;
        }

        UIElement BuildMiniStickyScenarioArtwork()
        {
            var card = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ModernTheme.B(mt.Dark ? Color.FromRgb(0x26, 0x28, 0x2F) : Colors.White),
                BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x16, 0x00, 0x00, 0x00)),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 10, 8),
                VerticalAlignment = VerticalAlignment.Center
            };
            var sp = new StackPanel();
            var top = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var pill = new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = ModernTheme.B(mt.CardSubtle),
                Padding = new Thickness(6, 2, 6, 2),
                Child = new TextBlock { Text = "常驻桌面", FontSize = 9, Foreground = ModernTheme.B(mt.TextMuted) }
            };
            DockPanel.SetDock(pill, Dock.Right);
            top.Children.Add(pill);
            top.Children.Add(new TextBlock { Text = "📌 临时便利贴", FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            sp.Children.Add(top);

            string[,] lines = { { "HOST  relay.polaclip", "复制" }, { "KEY   pk_984a•••", "复制" } };
            for (int i = 0; i < 2; i++)
            {
                var r = new DockPanel { Margin = new Thickness(0, 2, 0, 0) };
                var act = new TextBlock { Text = lines[i, 1], FontSize = 9.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Brand) };
                DockPanel.SetDock(act, Dock.Right);
                r.Children.Add(act);
                r.Children.Add(new TextBlock { Text = lines[i, 0], FontFamily = ModernTheme.MonoFont, FontSize = 9.5, Foreground = ModernTheme.B(mt.TextPrimary) });
                sp.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(5),
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x18, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xF6, 0xF7, 0xF9)),
                    Padding = new Thickness(6, 3, 6, 3),
                    Margin = new Thickness(0, 2, 0, 0),
                    Child = r
                });
            }
            card.Child = sp;
            return card;
        }

        UIElement BuildMiniAnnotatorScenarioArtwork(bool active)
        {
            var frame = new Border
            {
                CornerRadius = new CornerRadius(11),
                Background = ModernTheme.B(active ? Color.FromRgb(0x1C, 0x1D, 0x22) : Color.FromRgb(0x52, 0x55, 0x5E)),
                Padding = new Thickness(8, 7, 8, 8),
                VerticalAlignment = VerticalAlignment.Center
            };
            var sp = new StackPanel();
            var bar = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var pill = new Border
            {
                CornerRadius = new CornerRadius(7),
                Background = ModernTheme.B(active ? mt.Brand : Color.FromRgb(0x6E, 0x71, 0x7A)),
                Padding = new Thickness(7, 2, 7, 2),
                Child = new TextBlock { Text = active ? "✓ 秒入暗盒" : "仅手动截屏", FontSize = 9, FontWeight = FontWeights.SemiBold, Foreground = Brushes.White }
            };
            DockPanel.SetDock(pill, Dock.Right);
            bar.Children.Add(pill);

            var tools = new StackPanel { Orientation = Orientation.Horizontal };
            string[] icons = { "□", "↗", "▒", "T" };
            for (int i = 0; i < icons.Length; i++)
            {
                tools.Children.Add(new Border
                {
                    Width = 17, Height = 17, CornerRadius = new CornerRadius(4),
                    Background = ModernTheme.B(Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF)),
                    BorderBrush = i == 0 && active ? ModernTheme.B(mt.Brand) : Brushes.Transparent,
                    BorderThickness = new Thickness(1),
                    Margin = new Thickness(0, 0, 4, 0),
                    Child = new TextBlock { Text = icons[i], FontSize = 9.5, Foreground = Brushes.White, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                });
            }
            bar.Children.Add(tools);
            sp.Children.Add(bar);

            var canvas = new Border
            {
                Height = 40,
                CornerRadius = new CornerRadius(6),
                Background = ModernTheme.B(active ? Colors.White : Color.FromRgb(0xC8, 0xCB, 0xD2)),
                Padding = new Thickness(8, 6, 8, 6)
            };
            var cg = new DockPanel();
            var mosaic = new Border
            {
                Width = 42, Height = 20, CornerRadius = new CornerRadius(3),
                Background = ModernTheme.B(Color.FromRgb(0xB8, 0xBC, 0xC6)),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(mosaic, Dock.Right);
            cg.Children.Add(mosaic);
            cg.Children.Add(new Border
            {
                Width = 54, Height = 22, CornerRadius = new CornerRadius(4),
                BorderBrush = ModernTheme.B(active ? mt.Brand : Color.FromRgb(0x88, 0x8B, 0x94)),
                BorderThickness = new Thickness(1.6),
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center
            });
            canvas.Child = cg;
            sp.Children.Add(canvas);
            frame.Child = sp;
            return frame;
        }

        Border MakeHomeQuickCard(string title, string subtitle, string[] tags, Action onClick)
        {
            var stack = new StackPanel();
            stack.Children.Add(new TextBlock
            {
                Text = title,
                FontFamily = ModernTheme.UiFont,
                FontSize = 14.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary)
            });
            stack.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontFamily = ModernTheme.UiFont,
                FontSize = 11.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 4, 0, 10)
            });
            // Crisp tactile white keycap pills matching raw-settings-home-flagship.png
            var pills = new WrapPanel();
            for (int i = 0; i < tags.Length; i++)
            {
                pills.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x18, 0xFF, 0xFF, 0xFF) : Colors.White),
                    BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x1C, 0x00, 0x00, 0x00)),
                    BorderThickness = new Thickness(0.8),
                    Padding = new Thickness(9, 4, 9, 4),
                    Margin = new Thickness(0, 0, 6, 4),
                    Effect = new System.Windows.Media.Effects.DropShadowEffect { Color = Colors.Black, BlurRadius = 3, ShadowDepth = 1, Direction = 270, Opacity = mt.Dark ? 0.25 : 0.05 },
                    Child = new TextBlock
                    {
                        Text = tags[i],
                        FontSize = 10.8,
                        FontWeight = FontWeights.Medium,
                        Foreground = ModernTheme.B(mt.TextPrimary)
                    }
                });
            }
            stack.Children.Add(pills);

            var card = new Border
            {
                Background = ModernTheme.B(mt.Card),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0.75),
                CornerRadius = new CornerRadius(18),
                Padding = new Thickness(16, 14, 16, 14),
                Cursor = Cursors.Hand,
                Effect = new System.Windows.Media.Effects.DropShadowEffect
                {
                    Color = Colors.Black,
                    BlurRadius = mt.Dark ? 16 : 12,
                    ShadowDepth = 2,
                    Direction = 270,
                    Opacity = mt.Dark ? 0.24 : 0.042
                },
                Child = stack
            };
            card.MouseEnter += delegate { card.BorderBrush = ModernTheme.B(mt.Brand); };
            card.MouseLeave += delegate { card.BorderBrush = ModernTheme.B(mt.Border); };
            card.MouseLeftButtonUp += delegate { if (onClick != null) onClick(); };
            return card;
        }

        UIElement BuildCollapsibleSkillCard(string id, string title, string subtitle, string[] tags, string badge, bool isOn, Action<bool> onToggle, Func<UIElement> buildBody)
        {
            bool expanded = expandedSkills.Contains(id);
            var wrap = new StackPanel();
            var head = new Grid();
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var left = new StackPanel { Margin = new Thickness(0, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center, Cursor = Cursors.Hand, Background = Brushes.Transparent };
            left.MouseLeftButtonUp += delegate
            {
                if (expandedSkills.Contains(id)) expandedSkills.Remove(id);
                else expandedSkills.Add(id);
                SwitchTab(PageSkills);
            };
            var titleRow = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
            titleRow.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                VerticalAlignment = VerticalAlignment.Center
            });
            if (!string.IsNullOrEmpty(badge))
            {
                titleRow.Children.Add(MakePreviewChip(
                    badge,
                    isOn ? mt.Brand : mt.TextMuted,
                    isOn ? Color.FromArgb(0x20, mt.Brand.R, mt.Brand.G, mt.Brand.B) : mt.CardSubtle));
            }
            left.Children.Add(titleRow);
            left.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontSize = 11.4,
                Foreground = ModernTheme.B(mt.TextSecondary),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 4, 0, 0)
            });

            var tagBar = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };
            var toggleDetails = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ModernTheme.B(mt.CardSubtle),
                Padding = new Thickness(9, 3, 9, 3),
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = expanded ? "收起详情 ⌃" : "展开详情 ⌄",
                    FontSize = 10.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ModernTheme.B(mt.TextSecondary)
                }
            };
            toggleDetails.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                if (expandedSkills.Contains(id)) expandedSkills.Remove(id);
                else expandedSkills.Add(id);
                SwitchTab(PageSkills);
            };
            DockPanel.SetDock(toggleDetails, Dock.Right);
            tagBar.Children.Add(toggleDetails);

            var tagWrap = new WrapPanel();
            if (tags != null)
            {
                for (int i = 0; i < tags.Length; i++)
                {
                    tagWrap.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(6),
                        Background = ModernTheme.B(mt.CardSubtle),
                        Padding = new Thickness(7, 2.5, 7, 2.5),
                        Margin = new Thickness(0, 0, 6, 2),
                        Child = new TextBlock { Text = tags[i], FontSize = 10.2, Foreground = ModernTheme.B(mt.TextSecondary) }
                    });
                }
            }
            tagBar.Children.Add(tagWrap);
            left.Children.Add(tagBar);
            head.Children.Add(left);

            var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 0, 0) };
            if (onToggle != null)
            {
                var sw = mt.ToggleSwitch(isOn, v =>
                {
                    onToggle(v);
                    expandedSkills.Add(id);
                    SwitchTab(PageSkills);
                });
                right.Children.Add(sw);
            }
            Grid.SetColumn(right, 1);
            head.Children.Add(right);

            wrap.Children.Add(head);

            if (expanded && buildBody != null)
            {
                wrap.Children.Add(mt.Hairline(new Thickness(0, 12, 0, 12)));
                wrap.Children.Add(buildBody());
            }
            return mt.CardBox(wrap, new Thickness(16, 14, 16, 14));
        }

        UIElement BuildSkillsTab()
        {
            var root = new StackPanel();
            var settings = new AppSettingsStore();
            string[] allSkillIds = { "sticky", "screenshot", "shield", "arrival", "markdown" };
            bool anyExpanded = expandedSkills.Count > 0;

            // Single unified macOS Skills header + top-right "全部收起 / 展开全部预览" button
            var topActionBar = new DockPanel { Margin = new Thickness(0, 0, 0, 16) };
            var toggleAllBtn = mt.SecondaryButton(anyExpanded ? "⌃ 全部收起" : "⌄ 展开全部预览", delegate
            {
                if (expandedSkills.Count > 0) expandedSkills.Clear();
                else
                {
                    for (int i = 0; i < allSkillIds.Length; i++) expandedSkills.Add(allSkillIds[i]);
                }
                SwitchTab(PageSkills);
            }, 30);
            toggleAllBtn.VerticalAlignment = VerticalAlignment.Bottom;
            DockPanel.SetDock(toggleAllBtn, Dock.Right);
            topActionBar.Children.Add(toggleAllBtn);
            var skillsHead = new StackPanel();
            skillsHead.Children.Add(new TextBlock
            {
                Text = "能力",
                FontFamily = ModernTheme.UiFont,
                FontSize = 22,
                FontWeight = FontWeights.Bold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                Margin = new Thickness(0, 0, 0, 3)
            });
            skillsHead.Children.Add(new TextBlock
            {
                Text = "拨动开关即刻看到开与关的实际效果，熟悉后可一键折起图示",
                FontFamily = ModernTheme.UiFont,
                FontSize = 12,
                Foreground = ModernTheme.B(mt.TextSecondary)
            });
            topActionBar.Children.Add(skillsHead);
            root.Children.Add(topActionBar);

            bool stickyOn = StickySettings.GetAutoBurn(settings);
            bool shotSyncOn = Privacy.SyncScreenshots;
            bool shieldOn = Privacy.ExcludeFromCapture;
            bool arrivalOn = Privacy.GlowOnLocalText || Privacy.GlowOnLocalImage || Privacy.GlowOnRemoteArrival;
            bool mdOn = Privacy.StripMarkdownByDefault;

            // Skill 1: Sticky Note & Auto-Burn
            root.Children.Add(BuildCollapsibleSkillCard(
                "sticky",
                "桌面便利贴 · 复制后自动阅后即焚",
                "拖出卡片变成置顶便利贴；开启后复制完自动火焰焚毁，关闭则继续留在桌面。",
                new[] { "逐行复制", "分词炸词", "火焰焚毁" },
                stickyOn ? "复制即焚" : "手动焚毁",
                stickyOn,
                v => { StickySettings.SetAutoBurn(settings, v); },
                delegate { return BuildStickyBurnPreview(StickySettings.GetAutoBurn(settings)); }));

            // Skill 2: Screenshot Ingest + OCR & Darkroom Annotator
            root.Children.Add(BuildCollapsibleSkillCard(
                "screenshot",
                "自动收集新截图 · OCR 炸词与暗房标注",
                "系统截屏（Win+Shift+S）自动收入暗盒并按需加密同步；悬停可原位 OCR 框选炸词。",
                new[] { "自动收集", "OCR 左图右炸", "圆/方框选", "棋盘打码" },
                shotSyncOn ? "秒入并同步" : "仅本机入盒",
                shotSyncOn,
                v => { Privacy.SyncScreenshots = v; },
                delegate
                {
                    var box = new StackPanel();
                    var head = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
                    var tag = MakePreviewChip(shotSyncOn ? "自动收录中" : "仅本机保留", shotSyncOn ? mt.Success : mt.TextMuted,
                        shotSyncOn ? Color.FromArgb(0x20, mt.Success.R, mt.Success.G, mt.Success.B) : mt.CardSubtle);
                    DockPanel.SetDock(tag, Dock.Right);
                    head.Children.Add(tag);
                    head.Children.Add(new TextBlock
                    {
                        Text = shotSyncOn ? "● 开启效果：系统截图秒入暗盒并跨端同步，悬停可 OCR 识字" : "● 关闭跨端同步：截图仅留在本机暗盒，仍可随时 OCR 识字",
                        FontSize = 11.2,
                        Foreground = ModernTheme.B(mt.TextPrimary),
                        VerticalAlignment = VerticalAlignment.Center
                    });
                    box.Children.Add(head);
                    box.Children.Add(BuildMiniAnnotatorScenarioArtwork(shotSyncOn));
                    return box;
                }));

            // Skill 3: Password & Secret Shield (with inline reveal duration!)
            root.Children.Add(BuildCollapsibleSkillCard(
                "shield",
                "密码与密钥防窥盾",
                "自动识别密码与 API Key 并打码遮挡，录屏与会议投屏时可一键隐身。",
                new[] { "自动遮挡", "限时显影", "录屏隐身" },
                shieldOn ? "录屏隐身" : "自动打码",
                shieldOn,
                v => { Privacy.ExcludeFromCapture = v; ctl.RefreshCaptureProtection(); },
                delegate
                {
                    var box = new StackPanel();
                    var previewHost = new ContentControl { Margin = new Thickness(0, 0, 0, 10) };
                    bool rev = false;
                    Action refresh = null;
                    refresh = delegate
                    {
                        previewHost.Content = BuildSecretShieldLivePreview(rev, delegate { rev = !rev; if (refresh != null) refresh(); });
                    };
                    refresh();
                    box.Children.Add(previewHost);

                    box.Children.Add(new TextBlock
                    {
                        Text = "显影后保持时间",
                        FontSize = 12,
                        FontWeight = FontWeights.Medium,
                        Foreground = ModernTheme.B(mt.TextPrimary),
                        Margin = new Thickness(0, 2, 0, 6)
                    });
                    int revealIndex = cfg.SecretRevealSeconds == 0 ? 3 : (cfg.SecretRevealSeconds == 5 ? 1 : (cfg.SecretRevealSeconds == 7 ? 2 : 0));
                    var revealSeg = mt.SegmentedControl(new[] { "3 秒", "5 秒", "7 秒", "永久" }, revealIndex, idx =>
                    {
                        cfg.SecretRevealSeconds = idx == 3 ? 0 : (idx == 2 ? 7 : (idx == 1 ? 5 : 3));
                        CommitTrigger();
                    });
                    revealSeg.Margin = new Thickness(0, 0, 0, 10);
                    box.Children.Add(revealSeg);

                    CheckBox secSw;
                    box.Children.Add(mt.ToggleRow("允许跨设备同步密钥 / Token 内容", "默认关闭：密码与 API Key 仅留在本机暗盒", Privacy.SyncSecrets, v =>
                    {
                        Privacy.SyncSecrets = v;
                        refresh();
                    }, out secSw));
                    return box;
                }));

            // Skill 4: New Content Arrival Feedback (with 3 visual mini-desk cards + screen scope + 3 toggles)
            string fbTag = !arrivalOn ? "已关闭" : (Privacy.Mode == SyncFeedbackMode.BreathOnly ? "顶边微光" : (Privacy.Mode == SyncFeedbackMode.Capsule ? "脱敏胶囊" : "完全静音"));
            root.Children.Add(BuildCollapsibleSkillCard(
                "arrival",
                "新内容到达提示",
                "控制本机复制、截图或远端同步到达时的克制呼吸光带与脱敏胶囊提示。",
                new[] { "顶边呼吸", "脱敏胶囊", "零打扰" },
                fbTag,
                arrivalOn,
                v =>
                {
                    Privacy.GlowOnLocalText = v && Privacy.GlowOnLocalText;
                    Privacy.GlowOnLocalImage = v;
                    Privacy.GlowOnRemoteArrival = v;
                },
                delegate
                {
                    var box = new StackPanel();
                    // 3 visual mini-desk mode selector cards
                    var modeGrid = new Grid { Margin = new Thickness(0, 0, 0, 10) };
                    SyncFeedbackMode[] modes = { SyncFeedbackMode.BreathOnly, SyncFeedbackMode.Capsule, SyncFeedbackMode.Silent };
                    string[] modeTitles = { "顶边微光呼吸", "微光 + 脱敏胶囊", "完全静音" };
                    string[] modeSubs = { "推荐 · 零遮挡", "显示来源摘要", "无光效无弹窗" };
                    for (int i = 0; i < 3; i++)
                    {
                        modeGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        SyncFeedbackMode m = modes[i];
                        bool sel = Privacy.Mode == m;
                        var mStack = new StackPanel();
                        mStack.Children.Add(BuildFeedbackModeLivePreview(m));
                        mStack.Children.Add(new TextBlock
                        {
                            Text = modeTitles[i],
                            FontSize = 11.2,
                            FontWeight = sel ? FontWeights.SemiBold : FontWeights.Medium,
                            Foreground = ModernTheme.B(sel ? mt.Brand : mt.TextPrimary),
                            Margin = new Thickness(0, 6, 0, 1)
                        });
                        mStack.Children.Add(new TextBlock
                        {
                            Text = modeSubs[i],
                            FontSize = 9.8,
                            Foreground = ModernTheme.B(mt.TextMuted)
                        });
                        var tile = new Border
                        {
                            CornerRadius = new CornerRadius(10),
                            Padding = new Thickness(7),
                            Margin = new Thickness(i == 0 ? 0 : 4, 0, i == 2 ? 0 : 4, 0),
                            Background = ModernTheme.B(sel ? Color.FromArgb(mt.Dark ? (byte)0x20 : (byte)0x12, mt.Brand.R, mt.Brand.G, mt.Brand.B) : mt.CardSubtle),
                            BorderBrush = ModernTheme.B(sel ? mt.Brand : mt.Border),
                            BorderThickness = new Thickness(sel ? 1.5 : 1),
                            Cursor = Cursors.Hand,
                            Child = mStack
                        };
                        tile.MouseLeftButtonUp += delegate
                        {
                            Privacy.Mode = m;
                            SwitchTab(PageSkills);
                        };
                        Grid.SetColumn(tile, i);
                        modeGrid.Children.Add(tile);
                    }
                    box.Children.Add(modeGrid);

                    int scIdx = Privacy.GlowScreens == GlowScreenScope.All ? 1 : 0;
                    var scRow = new DockPanel { Margin = new Thickness(0, 2, 0, 8) };
                    var scSeg = mt.SegmentedControl(new[] { "当前鼠标屏", "所有屏幕" }, scIdx, idx =>
                    {
                        Privacy.GlowScreens = idx == 1 ? GlowScreenScope.All : GlowScreenScope.Pointer;
                    });
                    DockPanel.SetDock(scSeg, Dock.Right);
                    scRow.Children.Add(scSeg);
                    scRow.Children.Add(new TextBlock { Text = "提示显示在", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
                    box.Children.Add(scRow);

                    CheckBox gText, gImg, gRem;
                    box.Children.Add(mt.ToggleRow("本机复制文字时轻闪", "默认关闭，写作打字零打扰", Privacy.GlowOnLocalText, v => Privacy.GlowOnLocalText = v, out gText));
                    box.Children.Add(mt.Hairline());
                    box.Children.Add(mt.ToggleRow("本机截图 / 复制图片时轻闪", "默认开启：屏幕顶边轻柔呼吸主题色光带", Privacy.GlowOnLocalImage, v => Privacy.GlowOnLocalImage = v, out gImg));
                    box.Children.Add(mt.Hairline());
                    box.Children.Add(mt.ToggleRow("远端同步到达时轻闪", "默认开启：不弹出暗盒、不抢焦点", Privacy.GlowOnRemoteArrival, v => Privacy.GlowOnRemoteArrival = v, out gRem));

                    var testBtn = mt.SecondaryButton("预览顶边微光呼吸", () => ctl.PreviewTopGlow(), 28);
                    testBtn.HorizontalAlignment = HorizontalAlignment.Left;
                    testBtn.Margin = new Thickness(0, 8, 0, 0);
                    box.Children.Add(testBtn);
                    return box;
                }));

            // Skill 5: Markdown Auto-Strip
            root.Children.Add(BuildCollapsibleSkillCard(
                "markdown",
                "Markdown 自动去格式",
                "复制带星号、井号和反引号的文本时，粘贴出去自动变成干净纯文本。",
                new[] { "纯文本粘贴", "聊天无乱码" },
                mdOn ? "自动剥离" : "保留原符号",
                mdOn,
                v => { Privacy.StripMarkdownByDefault = v; },
                delegate { return BuildMarkdownStripPreview(Privacy.StripMarkdownByDefault); }));

            return root;
        }

        UIElement BuildAppearanceAndTriggerTab()
        {
            var root = new StackPanel();
            root.Children.Add(BuildPillSubTabs(new[] { "外观与相纸", "动效与声音", "唤出方式" }, appearanceSubTab, idx =>
            {
                appearanceSubTab = idx;
                SwitchTab(PageAppearance);
            }));

            if (appearanceSubTab == 0)
            {
                root.Children.Add(BuildAppearanceThemeCard());
                var cardPaper = new StackPanel();
                cardPaper.Children.Add(mt.SectionHeader("画廊相纸画框与卡片尺寸"));
                cardPaper.Children.Add(mt.SubText("选择 4 款相纸风格，图片卡装裱与文字卡收纳袋实时联动。"));

                var paperHost = new ContentControl { Margin = new Thickness(0, 2, 0, 12) };
                paperHost.Content = BuildPhotoPaperStylePicker(paperHost);
                cardPaper.Children.Add(paperHost);

                cardPaper.Children.Add(new TextBlock { Text = "暗盒卡片尺寸", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 6) });
                int szIdx = cfg.CardSize == TrayCardSize.Small ? 0 : (cfg.CardSize == TrayCardSize.Large ? 2 : 1);
                var sizeSeg = mt.SegmentedControl(new[] { "小 · 紧凑", "中 · 推荐", "大 · 舒展" }, szIdx, idx =>
                {
                    cfg.CardSize = idx == 0 ? TrayCardSize.Small : (idx == 2 ? TrayCardSize.Large : TrayCardSize.Medium);
                    CommitTrigger();
                });
                cardPaper.Children.Add(sizeSeg);
                root.Children.Add(mt.CardBox(cardPaper));
                return root;
            }
            if (appearanceSubTab == 1)
            {
                root.Children.Add(BuildSoundAndAnimationCard());
                return root;
            }
            root.Children.Add(BuildTriggerTab());
            return root;
        }

        UIElement BuildGeneralUnifiedTab()
        {
            var root = new StackPanel();
            root.Children.Add(BuildPillSubTabs(new[] { "快捷键与启动", "隐私与排除", "临时缓存" }, generalSubTab, idx =>
            {
                generalSubTab = idx;
                SwitchTab(PageGeneral);
            }));

            if (generalSubTab == 0)
            {
                var banner = BuildTabUpdateBanner(0);
                if (banner != null) root.Children.Add(banner);
                root.Children.Add(BuildShortcutCard());

                var cSys = new StackPanel();
                cSys.Children.Add(mt.SectionHeader("系统启动与剪贴板行为"));
                CheckBox tLogin, tNonClob, tOtp;
                cSys.Children.Add(mt.ToggleRow("开机自动启动 PolaClip", "仅当前用户生效，无需管理员权限", Settings.OpensAtLogin, v => { try { Settings.OpensAtLogin = v; } catch (Exception) { } }, out tLogin));
                if (Privacy.AdvancedSettingsMode)
                {
                    cSys.Children.Add(mt.Hairline());
                    cSys.Children.Add(mt.ToggleRow("远端内容仅进暗盒，不覆盖本机剪贴板", "默认开启：避免远端同步打断正在粘贴的内容", Settings.Get("sync.nonClobber", true), v => Settings.Set("sync.nonClobber", v), out tNonClob));
                    cSys.Children.Add(mt.Hairline());
                    cSys.Children.Add(mt.ToggleRow("验证码自动写入剪贴板并 60 秒后焚毁", "附带隐私排除标记，不写入 Win+V 与云历史", Settings.Get("otp.autoCopy", true), v => Settings.Set("otp.autoCopy", v), out tOtp));
                }
                cSys.Children.Add(mt.Hairline());
                var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 2) };
                var openBtn = mt.PrimaryButton("立即呼出暗盒", () => { AcknowledgeBadge(SettingsCatalog.BadgeOnboardShortcut, false); ctl.OpenDrawerDemo(); }, 32);
                openBtn.Margin = new Thickness(0, 0, 8, 0);
                row.Children.Add(openBtn);
                row.Children.Add(mt.SecondaryButton("打开数据目录", () =>
                {
                    try { System.IO.Directory.CreateDirectory(Settings.Dir); Process.Start("explorer.exe", Settings.Dir); }
                    catch (Exception) { }
                }, 32));
                cSys.Children.Add(row);
                root.Children.Add(mt.CardBox(cSys));
                if (!Privacy.AdvancedSettingsMode)
                    root.Children.Add(BuildExpandAdvancedCard("高级微调包含：远端不覆盖本机剪贴板、验证码自动写入与 60 秒焚毁。"));
                return root;
            }
            if (generalSubTab == 1)
            {
                root.Children.Add(BuildPrivacyTab());
                return root;
            }
            root.Children.Add(BuildCacheHealthCard());
            var clearRecentCard = new StackPanel();
            clearRecentCard.Children.Add(mt.SectionHeader("历史记录清理"));
            clearRecentCard.Children.Add(mt.SubText("清空本机暗盒「最近」标签中的所有临时记录，不影响钉板中的「常用」与「密钥」。"));
            var clrBtn = mt.DangerButton("清空最近…", () => ConfirmClearRecent(this, ctl.ClearRecentHistory), 32);
            clrBtn.HorizontalAlignment = HorizontalAlignment.Left;
            clearRecentCard.Children.Add(clrBtn);
            root.Children.Add(mt.CardBox(clearRecentCard));
            return root;
        }

        UIElement BuildAboutTab()
        {
            var root = new StackPanel();
            var updater = AppUpdaterHost.Shared;

            // Centered Brand Hero matching macOS AboutTab (authentic BrandMark)
            var hero = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 14, 0, 16) };
            hero.Children.Add(new Border
            {
                Width = 72, Height = 72, CornerRadius = new CornerRadius(18),
                Background = ModernTheme.B(mt.Card),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(1),
                HorizontalAlignment = HorizontalAlignment.Center,
                Child = ModernTheme.BuildBrandMark(44)
            });
            hero.Children.Add(new TextBlock
            {
                Text = "PolaClip",
                FontSize = 26,
                FontWeight = FontWeights.Bold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 10, 0, 0)
            });
            hero.Children.Add(new TextBlock
            {
                Text = "像拍立得一样，随手定格每一条灵感与截图",
                FontSize = 12.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 4, 0, 0)
            });
            root.Children.Add(hero);

            // Card 1: Version & Silent Resumable Auto-Update (1:1 macOS AboutTab)
            var cVer = new StackPanel();
            var verRow = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
            string updateBtnTitle = updater.IsReadyToInstall
                ? "立即重启并更新"
                : (updater.State == AppUpdateState.Downloading
                    ? ("下载中 " + ((int)Math.Round(updater.DownloadProgress * 100.0)).ToString(CultureInfo.InvariantCulture) + "%")
                    : (updater.HasUpdate ? "发现新版本，查看更新" : (updater.State == AppUpdateState.Checking ? "检查中…" : "检查并更新")));
            Button updateBtn = (updater.HasUpdate || updater.IsReadyToInstall)
                ? mt.PrimaryButton(updateBtnTitle, delegate
                {
                    if (updater.IsReadyToInstall)
                    {
                        string err;
                        if (!AppUpdaterHost.TryInstallAndRelaunch(out err))
                            UpdateWindow.ShowSingleton(ctl, false);
                    }
                    else
                    {
                        UpdateWindow.ShowSingleton(ctl, false);
                    }
                }, 30)
                : mt.SecondaryButton(updateBtnTitle, delegate { UpdateWindow.ShowSingleton(ctl, true); }, 30);
            DockPanel.SetDock(updateBtn, Dock.Right);
            verRow.Children.Add(updateBtn);
            var verLeft = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            verLeft.Children.Add(new TextBlock
            {
                Text = "当前版本：" + AppVersionInfo.VersionDisplay,
                FontSize = 13.5,
                FontWeight = FontWeights.Medium,
                Foreground = ModernTheme.B(mt.TextPrimary)
            });
            if (!string.IsNullOrEmpty(updater.DownloadStatusNote))
            {
                verLeft.Children.Add(new TextBlock
                {
                    Text = updater.DownloadStatusNote,
                    FontSize = 10.8,
                    Foreground = ModernTheme.B(updater.IsReadyToInstall ? mt.Success : mt.TextSecondary),
                    Margin = new Thickness(0, 2, 0, 0)
                });
            }
            else if (updater.State == AppUpdateState.UpToDate && !string.IsNullOrEmpty(updater.LastCheckedAt))
            {
                verLeft.Children.Add(new TextBlock
                {
                    Text = "✓ 已是最新版本 · 上次检查 " + updater.LastCheckedAt,
                    FontSize = 10.8,
                    Foreground = ModernTheme.B(mt.Success),
                    Margin = new Thickness(0, 2, 0, 0)
                });
            }
            verRow.Children.Add(verLeft);
            cVer.Children.Add(verRow);

            if (updater.State == AppUpdateState.Downloading)
            {
                double pct = Math.Max(0.02, Math.Min(1.0, updater.DownloadProgress));
                var track = new Border
                {
                    Height = 5,
                    CornerRadius = new CornerRadius(2.5),
                    Background = ModernTheme.B(mt.CardSubtle),
                    Margin = new Thickness(0, 8, 0, 2)
                };
                var fill = new Grid();
                fill.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(pct, GridUnitType.Star) });
                fill.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(0.001, 1.0 - pct), GridUnitType.Star) });
                fill.Children.Add(new Border { CornerRadius = new CornerRadius(2.5), Background = ModernTheme.B(mt.Brand) });
                track.Child = fill;
                cVer.Children.Add(track);
            }

            cVer.Children.Add(mt.Hairline());
            CheckBox tAutoDown;
            cVer.Children.Add(mt.ToggleRow(
                "有新版本时自动静默下载",
                "后台断点续传预下载并校验 SHA-256，就绪后仅在顶栏提示「重启更新」",
                Settings.AutoDownloadUpdates,
                v =>
                {
                    Settings.AutoDownloadUpdates = v;
                    AppUpdaterHost.Shared.HandleAutoDownloadPreferenceChanged(v);
                },
                out tAutoDown));

            cVer.Children.Add(mt.Hairline());
            var whatsNewRow = new DockPanel { Cursor = Cursors.Hand, Margin = new Thickness(0, 4, 0, 2) };
            var wnArrow = new TextBlock { Text = "↗", FontSize = 12, Foreground = ModernTheme.B(mt.TextMuted), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(wnArrow, Dock.Right);
            whatsNewRow.Children.Add(wnArrow);
            whatsNewRow.Children.Add(new TextBlock { Text = "查看本版更新亮点", FontSize = 12.8, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary) });
            whatsNewRow.MouseLeftButtonUp += delegate { WhatsNewWindow.Show(ctl, true); };
            cVer.Children.Add(whatsNewRow);
            root.Children.Add(mt.CardBox(cVer, new Thickness(16, 14, 16, 14)));

            // Card 2: Onboarding & Diagnostics
            var cDiag = new StackPanel();
            var guideRow = new DockPanel { Cursor = Cursors.Hand, Margin = new Thickness(0, 2, 0, 6) };
            var gArrow = new TextBlock { Text = "›", FontSize = 15, Foreground = ModernTheme.B(mt.TextMuted), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(gArrow, Dock.Right);
            guideRow.Children.Add(gArrow);
            guideRow.Children.Add(new TextBlock { Text = "重新观看新手引导", FontSize = 12.8, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary) });
            guideRow.MouseLeftButtonUp += delegate { OnboardingGuideWindow.ShowManual(ctl, 0); };
            cDiag.Children.Add(guideRow);
            cDiag.Children.Add(mt.Hairline());

            var copyRow = new DockPanel { Margin = new Thickness(0, 4, 0, 2) };
            Button copyBtn = null;
            copyBtn = mt.SecondaryButton("复制", () =>
            {
                try
                {
                    ClipboardWatcher.IgnoreNext();
                    Clipboard.SetText(AppVersionInfo.AboutCopyText);
                    if (copyBtn != null) copyBtn.Content = "已复制 ✓";
                    var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.6) };
                    t.Tick += delegate { t.Stop(); if (copyBtn != null) copyBtn.Content = "复制"; };
                    t.Start();
                }
                catch (Exception) { }
            }, 28);
            DockPanel.SetDock(copyBtn, Dock.Right);
            copyRow.Children.Add(copyBtn);
            var copyMeta = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            copyMeta.Children.Add(new TextBlock { Text = "诊断与版本信息", FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary) });
            copyMeta.Children.Add(new TextBlock { Text = "反馈问题时可一键复制环境摘要", FontSize = 11, Foreground = ModernTheme.B(mt.TextMuted), Margin = new Thickness(0, 1, 0, 0) });
            copyRow.Children.Add(copyMeta);
            cDiag.Children.Add(copyRow);

            if (Privacy.AdvancedSettingsMode)
            {
                cDiag.Children.Add(mt.Hairline());
                var protoRow = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
                var protoVal = new TextBlock { Text = AppVersionInfo.Protocol, FontSize = 11.8, Foreground = ModernTheme.B(mt.TextMuted) };
                DockPanel.SetDock(protoVal, Dock.Right);
                protoRow.Children.Add(protoVal);
                protoRow.Children.Add(new TextBlock { Text = "同步协议", FontSize = 12.2, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary) });
                cDiag.Children.Add(protoRow);

                cDiag.Children.Add(mt.Hairline());
                var idRow = new DockPanel { Margin = new Thickness(0, 2, 0, 0) };
                var idVal = new TextBlock { Text = AppVersionInfo.BundleId, FontFamily = ModernTheme.MonoFont, FontSize = 11, Foreground = ModernTheme.B(mt.TextMuted) };
                DockPanel.SetDock(idVal, Dock.Right);
                idRow.Children.Add(idVal);
                idRow.Children.Add(new TextBlock { Text = "应用标识", FontSize = 12.2, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary) });
                cDiag.Children.Add(idRow);
            }
            root.Children.Add(mt.CardBox(cDiag, new Thickness(16, 14, 16, 14)));
            return root;
        }

        UIElement BuildPage(string title, string subtitle, UIElement body)
        {
            var root = new StackPanel();
            root.Children.Add(new TextBlock
            {
                Text = title,
                FontFamily = ModernTheme.UiFont,
                FontSize = 22,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                Margin = new Thickness(0, 0, 0, 3)
            });
            root.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontFamily = ModernTheme.UiFont,
                FontSize = 12,
                Foreground = ModernTheme.B(mt.TextSecondary),
                Margin = new Thickness(0, 0, 0, 16)
            });
            root.Children.Add(body);
            return root;
        }

        // ------------------------------------------------------------------ Tab 0: 通用与暗盒

        internal static void ConfirmClearRecent(Window owner, Action clear)
        {
            if (ModernTheme.ShowConfirm(owner, "清空最近", "确定清空「最近」？",
                "此操作会清空本机暗盒的最近记录。「常用」和「密钥」不会被删除。", "清空最近", true)) clear();
        }

        UIElement BuildAppearanceThemeCard()
        {
            var cTheme = new StackPanel();
            cTheme.Children.Add(mt.SectionHeader("外观与主题色"));
            cTheme.Children.Add(new TextBlock { Text = "主题模式", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 6) });
            string curMode = Settings.AppearanceMode;
            int modeIdx = curMode == "light" ? 1 : (curMode == "dark" ? 2 : 0);
            var modeSeg = mt.SegmentedControl(new[] { "跟随系统", "浅色", "深色" }, modeIdx, idx =>
            {
                Settings.AppearanceMode = idx == 1 ? "light" : (idx == 2 ? "dark" : "system");
                RefreshSettingsTheme();
            });
            modeSeg.Margin = new Thickness(0, 0, 0, 10);
            cTheme.Children.Add(modeSeg);

            cTheme.Children.Add(new TextBlock { Text = "主题色", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 0, 0, 4) });
            cTheme.Children.Add(mt.SubText("6 套主题色即时作用于设置开关、按钮、暗盒折角、边缘触发条与桌面便利贴。"));
            var swatchGrid = new Grid { Margin = new Thickness(0, 2, 0, 8) };
            for (int col = 0; col < 3; col++)
                swatchGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            swatchGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            swatchGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var allThemes = new[]
            {
                AccentTheme.LeicaOrange, AccentTheme.CobaltBlue, AccentTheme.ForestFilm,
                AccentTheme.AmberGold, AccentTheme.BurgundyRed, AccentTheme.GraphiteInk
            };
            AccentTheme activeAccent = Settings.AccentTheme;
            for (int ti = 0; ti < allThemes.Length; ti++)
            {
                AccentTheme choice = allThemes[ti];
                bool isSel = choice == activeAccent;
                Color swatchColor = AccentPalette.Brand(choice, mt.Dark);
                Color fgColor = isSel ? AccentPalette.OnAccentForeground(choice, mt.Dark) : mt.TextPrimary;
                var innerRow = new DockPanel { LastChildFill = true };
                if (isSel)
                {
                    var chk = new TextBlock { Text = "✓", FontSize = 11, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(fgColor), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, 0, 0, 0) };
                    DockPanel.SetDock(chk, Dock.Right);
                    innerRow.Children.Add(chk);
                }
                var dot = new Ellipse
                {
                    Width = 13, Height = 13,
                    Fill = ModernTheme.B(swatchColor),
                    Stroke = ModernTheme.B(isSel ? Color.FromArgb(0xDC, fgColor.R, fgColor.G, fgColor.B) : Color.FromArgb(0x30, 0x00, 0x00, 0x00)),
                    StrokeThickness = isSel ? 1.5 : 0.8,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 0, 7, 0)
                };
                DockPanel.SetDock(dot, Dock.Left);
                innerRow.Children.Add(dot);
                innerRow.Children.Add(new TextBlock
                {
                    Text = Feedback.AccentName(choice),
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 11.5,
                    FontWeight = isSel ? FontWeights.Bold : FontWeights.Medium,
                    Foreground = ModernTheme.B(fgColor),
                    VerticalAlignment = VerticalAlignment.Center,
                    TextTrimming = TextTrimming.CharacterEllipsis
                });
                var tile = new Border
                {
                    Height = 32,
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(9, 0, 9, 0),
                    Margin = new Thickness(ti % 3 == 0 ? 0 : 4, ti < 3 ? 0 : 4, ti % 3 == 2 ? 0 : 4, ti < 3 ? 4 : 0),
                    Background = ModernTheme.B(isSel ? swatchColor : mt.CardSubtle),
                    BorderBrush = ModernTheme.B(isSel ? swatchColor : mt.Border),
                    BorderThickness = new Thickness(1),
                    Cursor = Cursors.Hand,
                    Child = innerRow
                };
                tile.MouseLeftButtonUp += delegate
                {
                    if (Settings.AccentTheme == choice) return;
                    Settings.AccentTheme = choice;
                    RefreshSettingsTheme();
                };
                Grid.SetRow(tile, ti / 3);
                Grid.SetColumn(tile, ti % 3);
                swatchGrid.Children.Add(tile);
            }
            cTheme.Children.Add(swatchGrid);
            CheckBox tHc;
            cTheme.Children.Add(mt.ToggleRow("高对比度增强", "强化边框、分割线与次要文字对比度，切换立即生效", Settings.HighContrast, v =>
            {
                Settings.HighContrast = v;
                RefreshSettingsTheme();
            }, out tHc));
            return mt.CardBox(cTheme);
        }

        UIElement BuildSoundAndAnimationCard()
        {
            var stack = new StackPanel();

            // Card 1: Visual 2-Card Screenshot Animation Picker + Top Glow Consolidation (matches macOS d6357eb / 481856b / 90a67b3)
            var cAnim = new StackPanel();
            var animHeader = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var tryAnimBtn = mt.SecondaryButton("▶ 试演收片", delegate { ctl.PreviewScreenshotAnimation(); }, 28);
            DockPanel.SetDock(tryAnimBtn, Dock.Right);
            animHeader.Children.Add(tryAnimBtn);
            animHeader.Children.Add(mt.SectionHeader("截屏出片动效"));
            cAnim.Children.Add(animHeader);

            ScreenshotAnimationStyle curAnim = Settings.ScreenshotAnimation;
            bool animEnabled = curAnim != ScreenshotAnimationStyle.Off;
            CheckBox tAnimOn;
            cAnim.Children.Add(mt.ToggleRow(
                "开启截屏出片动效",
                "截屏完成时播放轻盈的拍立得出片或顶部黑胶囊收片反馈（暗盒已展开时自动转为镜头真实闪光）",
                animEnabled,
                v =>
                {
                    if (!v) Settings.ScreenshotAnimation = ScreenshotAnimationStyle.Off;
                    else if (Settings.ScreenshotAnimation == ScreenshotAnimationStyle.Off)
                        Settings.ScreenshotAnimation = ScreenshotAnimationStyle.GhostLens;
                    SwitchTab(PageAppearance);
                },
                out tAnimOn));

            if (animEnabled)
            {
                cAnim.Children.Add(mt.Hairline());
                var pickGrid = new Grid { Margin = new Thickness(0, 2, 0, 6) };
                pickGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                pickGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
                pickGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var cardIsland = BuildScreenshotAnimChoiceCard(
                    ScreenshotAnimationStyle.DynamicIsland,
                    curAnim == ScreenshotAnimationStyle.DynamicIsland,
                    "灵动条收片",
                    "极简纯黑小长条 · 左红点右出片 · 零负担",
                    BuildMiniIslandAnimArtwork());
                Grid.SetColumn(cardIsland, 0);
                pickGrid.Children.Add(cardIsland);

                var cardGhost = BuildScreenshotAnimChoiceCard(
                    ScreenshotAnimationStyle.GhostLens,
                    curAnim == ScreenshotAnimationStyle.GhostLens,
                    "快门拍照动效",
                    "新陶瓷机身浮现 · 底部 3D 出片 · 弧线入盒",
                    BuildMiniGhostLensAnimArtwork());
                Grid.SetColumn(cardGhost, 2);
                pickGrid.Children.Add(cardGhost);

                cAnim.Children.Add(pickGrid);
            }

            cAnim.Children.Add(mt.Hairline());
            var glowRow = new DockPanel { Margin = new Thickness(0, 2, 0, 4) };
            var glowTest = mt.SecondaryButton("预览微光", delegate { ctl.PreviewTopGlow(); }, 28);
            DockPanel.SetDock(glowTest, Dock.Right);
            glowRow.Children.Add(glowTest);
            glowRow.Children.Add(new TextBlock
            {
                Text = "顶边微光呼吸提示",
                FontSize = 12.5,
                FontWeight = FontWeights.Medium,
                Foreground = ModernTheme.B(mt.TextPrimary),
                VerticalAlignment = VerticalAlignment.Center
            });
            cAnim.Children.Add(glowRow);
            int fbIdx = Privacy.Mode == SyncFeedbackMode.BreathOnly ? 0 : (Privacy.Mode == SyncFeedbackMode.Capsule ? 1 : 2);
            var fbSeg = mt.SegmentedControl(new[] { "顶边微光呼吸（默认）", "微光 + 脱敏胶囊", "完全静音" }, fbIdx, idx =>
            {
                Privacy.Mode = idx == 0 ? SyncFeedbackMode.BreathOnly : (idx == 1 ? SyncFeedbackMode.Capsule : SyncFeedbackMode.Silent);
            });
            fbSeg.Margin = new Thickness(0, 2, 0, 2);
            cAnim.Children.Add(fbSeg);
            stack.Children.Add(mt.CardBox(cAnim));

            // Card 2: Tactile Camera & Copy Sounds
            CheckBox tSound;
            var cFb = new StackPanel();
            cFb.Children.Add(mt.SectionHeader("交互音效"));
            cFb.Children.Add(mt.ToggleRow("触发时播放轻提示音", "关闭后所有快门声与复制声统一静音", Settings.Get("sound", true), v => Settings.Set("sound", v), out tSound));
            cFb.Children.Add(mt.Hairline());

            var shutterStyles = new[] { ShutterSoundStyle.Leica, ShutterSoundStyle.Polaroid, ShutterSoundStyle.Classic, ShutterSoundStyle.None };
            var shutterNames = new[] { Feedback.ShutterSoundTitle(shutterStyles[0]), Feedback.ShutterSoundTitle(shutterStyles[1]), Feedback.ShutterSoundTitle(shutterStyles[2]), Feedback.ShutterSoundTitle(shutterStyles[3]) };
            int shutterIdx = Array.IndexOf(shutterStyles, Settings.ShutterSound);
            if (shutterIdx < 0) shutterIdx = 0;
            var shutterRow = new DockPanel { Margin = new Thickness(0, 4, 0, 8) };
            var shutterRight = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            shutterRight.Children.Add(mt.SelectMenu(shutterNames, shutterIdx, idx => Settings.ShutterSound = shutterStyles[idx], 164));
            var shutterTest = mt.PrimaryButton("试听", () => Sounds.PreviewShutter(), 30);
            shutterTest.MinWidth = 60;
            shutterTest.Padding = new Thickness(10, 0, 10, 0);
            shutterTest.Margin = new Thickness(8, 0, 0, 0);
            shutterRight.Children.Add(shutterTest);
            DockPanel.SetDock(shutterRight, Dock.Right);
            shutterRow.Children.Add(shutterRight);
            shutterRow.Children.Add(new TextBlock { Text = "截图快门声", FontFamily = ModernTheme.UiFont, FontSize = 12.5, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            cFb.Children.Add(shutterRow);

            var copyStyles = new[] { CopySoundStyle.Pen, CopySoundStyle.Stamp, CopySoundStyle.Classic, CopySoundStyle.None };
            var copyNames = new[] { Feedback.CopySoundTitle(copyStyles[0]), Feedback.CopySoundTitle(copyStyles[1]), Feedback.CopySoundTitle(copyStyles[2]), Feedback.CopySoundTitle(copyStyles[3]) };
            int copyIdx = Array.IndexOf(copyStyles, Settings.CopySound);
            if (copyIdx < 0) copyIdx = 0;
            var copyRow = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
            var copyRight = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            copyRight.Children.Add(mt.SelectMenu(copyNames, copyIdx, idx => Settings.CopySound = copyStyles[idx], 164));
            var copyTest = mt.PrimaryButton("试听", () => Sounds.PreviewCopy(), 30);
            copyTest.MinWidth = 60;
            copyTest.Padding = new Thickness(10, 0, 10, 0);
            copyTest.Margin = new Thickness(8, 0, 0, 0);
            copyRight.Children.Add(copyTest);
            DockPanel.SetDock(copyRight, Dock.Right);
            copyRow.Children.Add(copyRight);
            copyRow.Children.Add(new TextBlock { Text = "复制内容声", FontFamily = ModernTheme.UiFont, FontSize = 12.5, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            cFb.Children.Add(copyRow);
            stack.Children.Add(mt.CardBox(cFb));
            return stack;
        }

        Border BuildScreenshotAnimChoiceCard(ScreenshotAnimationStyle style, bool selected, string title, string subtitle, UIElement artwork)
        {
            var stack = new StackPanel();
            var stageOverlay = new Grid();
            stageOverlay.Children.Add(artwork);
            if (selected)
            {
                stageOverlay.Children.Add(new Border
                {
                    Width = 18, Height = 18, CornerRadius = new CornerRadius(9),
                    Background = ModernTheme.B(mt.Dark ? Colors.White : Color.FromRgb(0x18, 0x18, 0x1B)),
                    HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, 5, 5, 0),
                    Child = new TextBlock
                    {
                        Text = "✓", FontSize = 10, FontWeight = FontWeights.Bold,
                        Foreground = ModernTheme.B(mt.Dark ? Color.FromRgb(0x18, 0x18, 0x1B) : Colors.White),
                        HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center
                    }
                });
            }
            stack.Children.Add(stageOverlay);
            stack.Children.Add(new TextBlock
            {
                Text = title, FontSize = 12.2, FontWeight = selected ? FontWeights.Bold : FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary), Margin = new Thickness(0, 8, 0, 2)
            });
            stack.Children.Add(new TextBlock
            {
                Text = subtitle, FontSize = 10.2, Foreground = ModernTheme.B(mt.TextMuted), TextWrapping = TextWrapping.Wrap
            });

            var card = new Border
            {
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(9),
                Background = ModernTheme.B(selected ? mt.Card : mt.CardSubtle),
                BorderBrush = ModernTheme.B(selected ? (mt.Dark ? Colors.White : Color.FromRgb(0x18, 0x18, 0x1B)) : mt.Border),
                BorderThickness = new Thickness(selected ? 1.8 : 1),
                Cursor = Cursors.Hand,
                Child = stack
            };
            card.MouseLeftButtonUp += delegate
            {
                Settings.ScreenshotAnimation = style;
                SwitchTab(PageAppearance);
                ctl.PreviewScreenshotAnimation();
            };
            return card;
        }

        UIElement BuildMiniIslandAnimArtwork()
        {
            var bg = new LinearGradientBrush(
                mt.Dark ? Color.FromRgb(0x25, 0x28, 0x32) : Color.FromRgb(0xE8, 0xEC, 0xF4),
                mt.Dark ? Color.FromRgb(0x1D, 0x1E, 0x24) : Color.FromRgb(0xF3, 0xF0, 0xEC),
                40);
            var g = new Grid { Height = 82, ClipToBounds = true };
            var pill = new Border
            {
                Width = 96, Height = 26,
                CornerRadius = new CornerRadius(0, 0, 10, 10),
                Background = Brushes.Black,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                Padding = new Thickness(12, 0, 10, 0)
            };
            var row = new DockPanel { VerticalAlignment = VerticalAlignment.Center };
            var thumb = new Border
            {
                Width = 22, Height = 17, CornerRadius = new CornerRadius(2),
                Background = ModernTheme.B(Color.FromRgb(0xFA, 0xF7, 0xF2)),
                Padding = new Thickness(1.5, 1.5, 1.5, 3.5),
                Child = new Border { Background = new LinearGradientBrush(Color.FromRgb(0x78, 0xA2, 0xC4), Color.FromRgb(0x37, 0x4E, 0x66), 90) }
            };
            DockPanel.SetDock(thumb, Dock.Right);
            row.Children.Add(thumb);
            row.Children.Add(new Ellipse { Width = 7, Height = 7, Fill = ModernTheme.B(mt.Brand), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center });
            pill.Child = row;
            g.Children.Add(pill);
            g.Children.Add(new TextBlock
            {
                Text = "红点快门 → 右翼出片",
                FontSize = 9.5, Foreground = ModernTheme.B(mt.TextMuted),
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 10)
            });
            return new Border { CornerRadius = new CornerRadius(8), Background = bg, ClipToBounds = true, Child = g };
        }

        UIElement BuildMiniGhostLensAnimArtwork()
        {
            var bg = new LinearGradientBrush(
                mt.Dark ? Color.FromRgb(0x23, 0x26, 0x2E) : Color.FromRgb(0xF5, 0xF6, 0xF8),
                mt.Dark ? Color.FromRgb(0x1B, 0x1D, 0x22) : Color.FromRgb(0xEC, 0xEF, 0xF2),
                40);
            var g = new Grid { Height = 82, ClipToBounds = true };
            var chassisBmp = PolaroidChassis.RenderCached(220, 128, mt.Dark, false, false, 0, false, 0, 60, 1.0);
            g.Children.Add(new Image
            {
                Source = chassisBmp,
                Stretch = Stretch.Uniform,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                Opacity = 0.88
            });
            var miniPrint = new Border
            {
                Width = 34, Height = 40, CornerRadius = new CornerRadius(3),
                Background = ModernTheme.B(Color.FromRgb(0xFB, 0xF9, 0xF4)),
                BorderBrush = ModernTheme.B(Color.FromArgb(0x28, 0x00, 0x00, 0x00)),
                BorderThickness = new Thickness(0.8),
                Padding = new Thickness(3, 3, 3, 9),
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(14, 0, 0, 8),
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = new RotateTransform(-6),
                Child = new Border { Background = new LinearGradientBrush(Color.FromRgb(0x78, 0xA2, 0xC4), Color.FromRgb(0x37, 0x4E, 0x66), 90) }
            };
            g.Children.Add(miniPrint);
            return new Border { CornerRadius = new CornerRadius(8), Background = bg, ClipToBounds = true, Child = g };
        }

        UIElement BuildGeneralTab()
        {
            var root = new StackPanel();
            var banner = BuildTabUpdateBanner(0);
            if (banner != null) root.Children.Add(banner);

            root.Children.Add(BuildAppearanceThemeCard());

            // Card 1: Tray appearance & copy behavior
            var c1 = new StackPanel();
            c1.Children.Add(mt.SectionHeader("拍立得暗盒外观与复制"));
            c1.Children.Add(mt.SubText("卡片尺寸与默认复制行为（Markdown 卡片支持悬浮一键去格式/还原）。"));

            c1.Children.Add(new TextBlock { Text = "暗盒卡片尺寸", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 6) });
            int szIdx = cfg.CardSize == TrayCardSize.Small ? 0 : (cfg.CardSize == TrayCardSize.Large ? 2 : 1);
            var sizeSeg = mt.SegmentedControl(new[] { "小 · 紧凑", "中 · 推荐", "大 · 舒展" }, szIdx, idx =>
            {
                cfg.CardSize = idx == 0 ? TrayCardSize.Small : (idx == 2 ? TrayCardSize.Large : TrayCardSize.Medium);
                CommitTrigger();
            });
            sizeSeg.Margin = new Thickness(0, 0, 0, 12);
            c1.Children.Add(sizeSeg);

            var paperHeader = new DockPanel { Margin = new Thickness(0, 2, 0, 6) };
            var paperHint = new TextBlock
            {
                Text = "图片卡装裱相纸与文字卡档案袋同步联动",
                FontSize = 11,
                Foreground = ModernTheme.B(mt.TextMuted),
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(paperHint, Dock.Right);
            paperHeader.Children.Add(paperHint);
            paperHeader.Children.Add(new TextBlock
            {
                Text = "画廊相纸画框",
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = ModernTheme.B(mt.TextSecondary),
                VerticalAlignment = VerticalAlignment.Center
            });
            c1.Children.Add(paperHeader);
            var paperHost = new ContentControl { Margin = new Thickness(0, 0, 0, 12) };
            paperHost.Content = BuildPhotoPaperStylePicker(paperHost);
            c1.Children.Add(paperHost);

            CheckBox tMd, tNonClob, tOtp;
            var mdPreviewHost = new ContentControl { Margin = new Thickness(0, 2, 0, 8) };
            mdPreviewHost.Content = BuildMarkdownStripPreview(Privacy.StripMarkdownByDefault);
            c1.Children.Add(mt.ToggleRow("点击卡片默认去 Markdown 标记复制", "从 AI 对话或笔记复制带星号、井号与代码标记的文本时自动清理", Privacy.StripMarkdownByDefault, v =>
            {
                Privacy.StripMarkdownByDefault = v;
                mdPreviewHost.Content = BuildMarkdownStripPreview(v);
            }, out tMd));
            c1.Children.Add(mdPreviewHost);
            if (Privacy.AdvancedSettingsMode)
            {
                c1.Children.Add(mt.Hairline());
                c1.Children.Add(mt.ToggleRow("远端内容仅进暗盒，不覆盖本机剪贴板", "", Settings.Get("sync.nonClobber", true), v => Settings.Set("sync.nonClobber", v), out tNonClob));
                c1.Children.Add(mt.Hairline());
                c1.Children.Add(mt.ToggleRow("验证码自动写入剪贴板并 60 秒后焚毁", "附带 Windows 隐私排除标记，不写入 Win+V 历史与云剪贴板", Settings.Get("otp.autoCopy", true), v => Settings.Set("otp.autoCopy", v), out tOtp));
            }
            c1.Children.Add(mt.Hairline());
            CheckBox stickyBurn;
            var settings = new AppSettingsStore();
            bool curStickyBurn = StickySettings.GetAutoBurn(settings);
            var stickyPreviewHost = new ContentControl { Margin = new Thickness(0, 2, 0, 10) };
            stickyPreviewHost.Content = BuildStickyBurnPreview(curStickyBurn);
            c1.Children.Add(mt.ToggleRow("便利贴复制后即焚", "多项便利贴逐行焚毁，最后一项复制后自动收起（每张便利贴底部可单独切换）", curStickyBurn, v =>
            {
                StickySettings.SetAutoBurn(settings, v);
                stickyPreviewHost.Content = BuildStickyBurnPreview(v);
            }, out stickyBurn));
            c1.Children.Add(stickyPreviewHost);
            c1.Children.Add(mt.DangerButton("清空最近…", () => ConfirmClearRecent(this, ctl.ClearRecentHistory), 30));
            root.Children.Add(mt.CardBox(c1));
            root.Children.Add(BuildCacheHealthCard());
            root.Children.Add(BuildSoundAndAnimationCard());

            // Card 2: System startup & shortcuts
            var c2 = new StackPanel();
            var c2Head = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
            if (Privacy.IsUpdateBadgeUnread(SettingsCatalog.BadgeOnboardShortcut))
                c2Head.Children.Add(MakeNewBadge("必看", "随时按 Ctrl + Alt + P 一键呼出或收起暗盒，Esc 立即收起。", SettingsCatalog.BadgeOnboardShortcut));
            c2Head.Children.Add(mt.SectionHeader("系统集成与快捷键"));
            c2.Children.Add(WrapAcknowledgeArea(c2Head, SettingsCatalog.BadgeOnboardShortcut));
            CheckBox tLogin;
            c2.Children.Add(mt.ToggleRow("开机自动启动 PolaClip", "仅当前用户生效，无需管理员权限", Settings.OpensAtLogin, v => { try { Settings.OpensAtLogin = v; } catch (Exception) { } }, out tLogin));
            c2.Children.Add(mt.Hairline());

            var actionRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 8) };
            var openBtn = mt.PrimaryButton("立即呼出暗盒", () =>
            {
                AcknowledgeBadge(SettingsCatalog.BadgeOnboardShortcut, false);
                ctl.OpenDrawerDemo();
            }, 34);
            openBtn.Margin = new Thickness(0, 0, 10, 0);
            actionRow.Children.Add(openBtn);
            actionRow.Children.Add(mt.SecondaryButton("打开数据目录", () =>
            {
                try { System.IO.Directory.CreateDirectory(Settings.Dir); Process.Start("explorer.exe", Settings.Dir); }
                catch (Exception) { }
            }, 34));
            c2.Children.Add(actionRow);

            c2.Children.Add(WrapAcknowledgeArea(
                mt.SubText("全局快捷键：Ctrl + Alt + P 随时呼出 / 收起暗盒；Esc 立即收起。\n配置与加密常驻库位置：%APPDATA%\\PolaClip。", new Thickness(0, 4, 0, 0)),
                SettingsCatalog.BadgeOnboardShortcut));
            root.Children.Add(mt.CardBox(c2));

            if (!Privacy.AdvancedSettingsMode)
                root.Children.Add(BuildExpandAdvancedCard("高级视图包含：远端不覆盖本机剪贴板、验证码自动写入与 60 秒焚毁等进阶选项。"));

            // Card 3: About / Version info
            var c3 = new StackPanel();
            c3.Children.Add(mt.SectionHeader("关于 PolaClip"));
            var verRow = new DockPanel { Margin = new Thickness(0, 2, 0, 6) };
            var verBadge = new Border
            {
                Background = ModernTheme.B(Color.FromArgb(mt.Dark ? (byte)0x28 : (byte)0x18, mt.Brand.R, mt.Brand.G, mt.Brand.B)),
                BorderBrush = ModernTheme.B(Color.FromArgb(mt.Dark ? (byte)0x66 : (byte)0x44, mt.Brand.R, mt.Brand.G, mt.Brand.B)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(8, 3, 8, 3),
                Child = new TextBlock
                {
                    Text = AppVersionInfo.VersionDisplay,
                    FontFamily = ModernTheme.MonoFont,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(mt.Brand)
                }
            };
            DockPanel.SetDock(verBadge, Dock.Right);
            verRow.Children.Add(verBadge);
            verRow.Children.Add(new TextBlock
            {
                Text = "PolaClip 拍立贴（Windows）",
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                VerticalAlignment = VerticalAlignment.Center
            });
            c3.Children.Add(verRow);
            c3.Children.Add(mt.SubText(AppVersionInfo.Protocol + "  ·  " + AppVersionInfo.BundleId, new Thickness(0, 0, 0, 10)));
            Button copyVerBtn = null;
            copyVerBtn = mt.SecondaryButton("复制版本信息", () =>
            {
                try
                {
                    ClipboardWatcher.IgnoreNext();
                    Clipboard.SetText(AppVersionInfo.AboutCopyText);
                    if (copyVerBtn != null) copyVerBtn.Content = "已复制版本信息 ✓";
                    var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.6) };
                    t.Tick += delegate { t.Stop(); if (copyVerBtn != null) copyVerBtn.Content = "复制版本信息"; };
                    t.Start();
                }
                catch (Exception) { }
            }, 32);
            copyVerBtn.HorizontalAlignment = HorizontalAlignment.Left;
            c3.Children.Add(copyVerBtn);
            var guideButtons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 0) };
            var replayGuide = mt.PrimaryButton("重新观看引导教程", () => OnboardingGuideWindow.ShowManual(ctl, 0), 32);
            replayGuide.Margin = new Thickness(0, 0, 8, 0);
            guideButtons.Children.Add(replayGuide);
            guideButtons.Children.Add(mt.SecondaryButton("查看本版更新亮点", () => WhatsNewWindow.Show(ctl, true), 32));
            c3.Children.Add(guideButtons);
            root.Children.Add(mt.CardBox(c3));
            return root;
        }

        UIElement BuildPhotoPaperStylePicker(ContentControl host)
        {
            PhotoPaperStyle active = Settings.PhotoPaperStyle;
            var allStyles = new[]
            {
                PhotoPaperStyle.LeicaWhite,
                PhotoPaperStyle.DarkroomFilm,
                PhotoPaperStyle.VintagePolaroid,
                PhotoPaperStyle.PastelDream
            };
            var grid = new Grid();
            for (int i = 0; i < allStyles.Length; i++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                PhotoPaperStyle choice = allStyles[i];
                bool selected = choice == active;

                var cardStack = new StackPanel();
                var printOverlay = new Grid();
                printOverlay.Children.Add(BuildPhotoPaperMiniPrint(choice));
                if (selected)
                {
                    printOverlay.Children.Add(new Border
                    {
                        Width = 18,
                        Height = 18,
                        CornerRadius = new CornerRadius(9),
                        Background = ModernTheme.B(mt.Dark ? Colors.White : Color.FromRgb(0x18, 0x18, 0x1B)),
                        HorizontalAlignment = HorizontalAlignment.Right,
                        VerticalAlignment = VerticalAlignment.Top,
                        Margin = new Thickness(0, 4, 4, 0),
                        Child = new TextBlock
                        {
                            Text = "✓",
                            FontSize = 10,
                            FontWeight = FontWeights.Bold,
                            Foreground = ModernTheme.B(mt.Dark ? Color.FromRgb(0x18, 0x18, 0x1B) : Colors.White),
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center
                        }
                    });
                }
                cardStack.Children.Add(printOverlay);

                cardStack.Children.Add(new TextBlock
                {
                    Text = Feedback.PhotoPaperStyleTitle(choice),
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 11.5,
                    FontWeight = selected ? FontWeights.Bold : FontWeights.SemiBold,
                    Foreground = ModernTheme.B(mt.TextPrimary),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    Margin = new Thickness(0, 7, 0, 1)
                });
                cardStack.Children.Add(new TextBlock
                {
                    Text = Feedback.PhotoPaperStyleSubtitle(choice),
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 9.8,
                    Foreground = ModernTheme.B(mt.TextMuted),
                    TextTrimming = TextTrimming.CharacterEllipsis
                });

                var tile = new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Padding = new Thickness(8, 8, 8, 8),
                    Margin = new Thickness(i == 0 ? 0 : 4, 0, i == allStyles.Length - 1 ? 0 : 4, 0),
                    Background = ModernTheme.B(selected ? mt.Card : mt.CardSubtle),
                    BorderBrush = ModernTheme.B(selected ? (mt.Dark ? Colors.White : Color.FromRgb(0x18, 0x18, 0x1B)) : mt.Border),
                    BorderThickness = new Thickness(selected ? 1.8 : 1),
                    Cursor = Cursors.Hand,
                    Child = cardStack
                };
                tile.MouseLeftButtonUp += delegate
                {
                    if (Settings.PhotoPaperStyle == choice) return;
                    Settings.PhotoPaperStyle = choice;
                    ctl.RefreshAppearance();
                    if (host != null) host.Content = BuildPhotoPaperStylePicker(host);
                };
                Grid.SetColumn(tile, i);
                grid.Children.Add(tile);
            }
            return grid;
        }

        UIElement BuildPhotoPaperMiniPrint(PhotoPaperStyle style)
        {
            bool isDarkPaper = style == PhotoPaperStyle.DarkroomFilm;
            var mat = new Border
            {
                Height = 64,
                CornerRadius = new CornerRadius(7),
                Background = ModernTheme.B(mt.Dark ? Color.FromRgb(0x23, 0x25, 0x2B) : Color.FromRgb(0xEA, 0xEC, 0xF1)),
                SnapsToDevicePixels = true
            };

            var printRoot = new Grid();
            if (isDarkPaper)
            {
                var sprockets = CardFactory.CreateFilmSprocketRow(8, 3.2, 1.7);
                sprockets.VerticalAlignment = VerticalAlignment.Top;
                sprockets.Margin = new Thickness(3, 1.8, 3, 0);
                printRoot.Children.Add(sprockets);
            }

            var vstack = new StackPanel
            {
                Margin = new Thickness(3.5, isDarkPaper ? 5.0 : 3.5, 3.5, 2.5)
            };

            // Miniature seascape aperture
            var seaBg = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(0, 1) };
            seaBg.GradientStops.Add(new GradientStop(Color.FromRgb(0xB8, 0xCA, 0xDE), 0.0));
            seaBg.GradientStops.Add(new GradientStop(Color.FromRgb(0x73, 0x99, 0xB5), 0.55));
            seaBg.GradientStops.Add(new GradientStop(Color.FromRgb(0x2B, 0x4F, 0x69), 1.0));
            var scene = new Grid { Height = 32, Background = seaBg, ClipToBounds = true };
            var cliff = new Polygon
            {
                Points = new PointCollection(new[] { new Point(0, 32), new Point(0, 23), new Point(18, 19), new Point(32, 23), new Point(32, 32) }),
                Fill = ModernTheme.B(Color.FromArgb(0xA6, 0x38, 0x47, 0x57)),
                VerticalAlignment = VerticalAlignment.Bottom,
                HorizontalAlignment = HorizontalAlignment.Left
            };
            scene.Children.Add(cliff);
            scene.Children.Add(new Border
            {
                Height = 1.2,
                Background = ModernTheme.B(Color.FromArgb(0x90, 0xFF, 0xFF, 0xFF)),
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 6)
            });
            vstack.Children.Add(new Border
            {
                BorderBrush = ModernTheme.B(isDarkPaper ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x18, 0x00, 0x00, 0x00)),
                BorderThickness = new Thickness(0.5),
                Child = scene
            });

            // Miniature gallery red-dot + divider chin
            var chin = new Grid { Height = 12, Margin = new Thickness(1, 2.5, 1, 0) };
            chin.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            chin.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var leftBars = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            leftBars.Children.Add(new Border
            {
                Width = 16, Height = 1.8, CornerRadius = new CornerRadius(0.6),
                HorizontalAlignment = HorizontalAlignment.Left,
                Background = ModernTheme.B(isDarkPaper ? Color.FromArgb(0xDA, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xB8, 0x00, 0x00, 0x00))
            });
            leftBars.Children.Add(new Border
            {
                Width = 11, Height = 1.2, CornerRadius = new CornerRadius(0.5),
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 1.6, 0, 0),
                Background = ModernTheme.B(isDarkPaper ? Color.FromArgb(0x5C, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x4A, 0x00, 0x00, 0x00))
            });
            chin.Children.Add(leftBars);

            var rightMini = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            rightMini.Children.Add(new Ellipse { Width = 4.6, Height = 4.6, Fill = ModernTheme.B(Color.FromRgb(0xFF, 0x5A, 0x36)), VerticalAlignment = VerticalAlignment.Center });
            rightMini.Children.Add(new Border
            {
                Width = 0.6, Height = 6, Margin = new Thickness(2.2, 0, 2.2, 0),
                Background = ModernTheme.B(isDarkPaper ? Color.FromArgb(0x3A, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x2E, 0x00, 0x00, 0x00))
            });
            var specMini = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            specMini.Children.Add(new Border
            {
                Width = 11, Height = 1.5, CornerRadius = new CornerRadius(0.5),
                HorizontalAlignment = HorizontalAlignment.Left,
                Background = ModernTheme.B(isDarkPaper ? Color.FromRgb(0xDE, 0xB8, 0x6B) : Color.FromArgb(0x9E, 0x00, 0x00, 0x00))
            });
            specMini.Children.Add(new Border
            {
                Width = 8, Height = 1.1, CornerRadius = new CornerRadius(0.5),
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 1.4, 0, 0),
                Background = ModernTheme.B(isDarkPaper ? Color.FromArgb(0x4E, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x42, 0x00, 0x00, 0x00))
            });
            rightMini.Children.Add(specMini);
            Grid.SetColumn(rightMini, 1);
            chin.Children.Add(rightMini);

            vstack.Children.Add(chin);
            printRoot.Children.Add(vstack);

            var frame = new Border
            {
                Width = 58,
                Height = 53,
                CornerRadius = new CornerRadius(style == PhotoPaperStyle.LeicaWhite ? 1.5 : 2.2),
                Background = CardFactory.CreatePhotoPaperBrush(style),
                BorderBrush = CardFactory.CreatePhotoPaperOutline(style, mt.Dark),
                BorderThickness = new Thickness(0.7),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Child = printRoot
            };
            mat.Child = frame;
            return mat;
        }

        UIElement BuildMarkdownStripPreview(bool stripOn)
        {
            const string sampleRaw = "## **周报摘要** · 已对齐 `API` 与 [文档](https://example.com)";
            string sampleClean = MarkdownStripper.Strip(sampleRaw);

            var wrap = new StackPanel();
            var head = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var pill = new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(7, 1.5, 7, 1.5),
                Background = ModernTheme.B(stripOn
                    ? Color.FromArgb(0x26, mt.Brand.R, mt.Brand.G, mt.Brand.B)
                    : (mt.Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x14, 0x00, 0x00, 0x00))),
                Child = new TextBlock
                {
                    Text = stripOn ? "已开启 · 复制即纯文本" : "已关闭 · 保留 Markdown 原文",
                    FontSize = 10,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(stripOn ? mt.Brand : mt.TextSecondary)
                }
            };
            DockPanel.SetDock(pill, Dock.Right);
            head.Children.Add(pill);
            head.Children.Add(new TextBlock
            {
                Text = "实时效果对比",
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextMuted),
                VerticalAlignment = VerticalAlignment.Center
            });
            wrap.Children.Add(head);

            var compare = new Grid();
            compare.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            compare.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            compare.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var beforeStack = new StackPanel();
            beforeStack.Children.Add(new TextBlock { Text = "原始 Markdown", FontSize = 9.5, Foreground = ModernTheme.B(mt.TextMuted), Margin = new Thickness(0, 0, 0, 2) });
            beforeStack.Children.Add(new TextBlock { Text = sampleRaw, FontFamily = ModernTheme.MonoFont, FontSize = 10.5, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap });
            var beforeBox = new Border
            {
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(8, 6, 8, 6),
                Background = ModernTheme.B(mt.Card),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0.8),
                Child = beforeStack
            };
            Grid.SetColumn(beforeBox, 0);
            compare.Children.Add(beforeBox);

            var arrow = new TextBlock
            {
                Text = "→",
                FontSize = 13,
                FontWeight = FontWeights.Bold,
                Foreground = ModernTheme.B(stripOn ? mt.Brand : mt.TextMuted),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(7, 0, 7, 0)
            };
            Grid.SetColumn(arrow, 1);
            compare.Children.Add(arrow);

            var afterStack = new StackPanel();
            afterStack.Children.Add(new TextBlock
            {
                Text = stripOn ? "粘贴结果（已去标记）" : "粘贴结果（原样保留）",
                FontSize = 9.5,
                FontWeight = stripOn ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ModernTheme.B(stripOn ? mt.Brand : mt.TextMuted),
                Margin = new Thickness(0, 0, 0, 2)
            });
            afterStack.Children.Add(new TextBlock
            {
                Text = stripOn ? sampleClean : sampleRaw,
                FontFamily = stripOn ? ModernTheme.UiFont : ModernTheme.MonoFont,
                FontSize = 10.5,
                FontWeight = stripOn ? FontWeights.Medium : FontWeights.Normal,
                Foreground = ModernTheme.B(mt.TextPrimary),
                TextWrapping = TextWrapping.Wrap
            });
            var afterBox = new Border
            {
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(8, 6, 8, 6),
                Background = ModernTheme.B(stripOn
                    ? Color.FromArgb(mt.Dark ? (byte)0x20 : (byte)0x10, mt.Brand.R, mt.Brand.G, mt.Brand.B)
                    : mt.Card),
                BorderBrush = ModernTheme.B(stripOn ? Color.FromArgb(0x70, mt.Brand.R, mt.Brand.G, mt.Brand.B) : mt.Border),
                BorderThickness = new Thickness(0.9),
                Child = afterStack
            };
            Grid.SetColumn(afterBox, 2);
            compare.Children.Add(afterBox);
            wrap.Children.Add(compare);

            return new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(10, 8, 10, 8),
                Background = ModernTheme.B(mt.CardSubtle),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0.8),
                Child = wrap
            };
        }

        UIElement BuildStickyBurnPreview(bool burnOn)
        {
            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var lines = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var line1 = new TextBlock
            {
                Text = burnOn ? "① 会议室密码：8842（已复制 · 自动划除）" : "① 会议室密码：8842（复制后保留）",
                FontFamily = ModernTheme.MonoFont,
                FontSize = 10.5,
                Foreground = ModernTheme.B(burnOn ? mt.TextMuted : mt.TextPrimary),
                TextDecorations = burnOn ? TextDecorations.Strikethrough : null
            };
            var line2 = new TextBlock
            {
                Text = "② Wi-Fi：Studio-5G",
                FontFamily = ModernTheme.MonoFont,
                FontSize = 10.5,
                Foreground = ModernTheme.B(mt.TextPrimary),
                Margin = new Thickness(0, 2, 0, 0)
            };
            lines.Children.Add(line1);
            lines.Children.Add(line2);
            row.Children.Add(lines);

            var status = new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(8, 3, 8, 3),
                VerticalAlignment = VerticalAlignment.Center,
                Background = ModernTheme.B(burnOn
                    ? Color.FromArgb(0x26, mt.Brand.R, mt.Brand.G, mt.Brand.B)
                    : (mt.Dark ? Color.FromArgb(0x20, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x12, 0x00, 0x00, 0x00))),
                Child = new TextBlock
                {
                    Text = burnOn ? "逐行即焚" : "常驻保留",
                    FontSize = 10,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(burnOn ? mt.Brand : mt.TextSecondary)
                }
            };
            Grid.SetColumn(status, 1);
            row.Children.Add(status);

            return new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(10, 7, 10, 7),
                Background = ModernTheme.B(mt.CardSubtle),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0.8),
                Child = row
            };
        }

        UIElement BuildCacheHealthCard()
        {
            var card = new StackPanel();
            card.Children.Add(mt.SectionHeader("缓存健康与自动清理"));
            int[] days = { 1, 3, 7, 14, 30 };
            string[] labels = { "1 天", "3 天", "7 天（默认）", "14 天", "30 天" };
            var size = mt.SubText("", new Thickness(0, 6, 0, 8));
            Action refreshSize = delegate
            {
                size.Text = "当前临时缓存占用：" + CacheHealthManager.FormatMb(SyncTemp.Store.TotalCacheBytes()) + "（上限 80 MB）";
            };
            var retentionRow = new DockPanel { Margin = new Thickness(0, 2, 0, 4) };
            var selector = mt.SelectMenu(labels, Array.IndexOf(days, Settings.CacheRetentionDays), delegate(int index)
            {
                if (Settings.CacheRetentionDays == days[index]) return;
                Settings.CacheRetentionDays = days[index];
                ctl.RunCacheCleanup();
                refreshSize();
            });
            DockPanel.SetDock(selector, Dock.Right);
            retentionRow.Children.Add(selector);
            retentionRow.Children.Add(new TextBlock
            {
                Text = "临时缓存自动清理",
                FontSize = 12.5,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = ModernTheme.B(mt.TextPrimary)
            });
            card.Children.Add(retentionRow);
            card.Children.Add(mt.SubText("超过保留天数的临时文件与「最近」记录会自动清理。"));
            card.Children.Add(size);
            var clear = mt.SecondaryButton("立即清理临时缓存", delegate
            {
                SyncTemp.Store.ClearTemporaryCaches();
                refreshSize();
            }, 32);
            clear.HorizontalAlignment = HorizontalAlignment.Left;
            card.Children.Add(clear);
            card.Children.Add(mt.SubText("不影响常驻库与配对配置", new Thickness(0, 6, 0, 0)));

            var ticker = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromSeconds(5) };
            ticker.Tick += delegate { refreshSize(); };
            card.Loaded += delegate { refreshSize(); ticker.Start(); };
            card.Unloaded += delegate { ticker.Stop(); };
            return mt.CardBox(card);
        }

        // ------------------------------------------------------------------ Tab 1: 触发区域

        TextBlock SliderHint(string text)
        {
            return new TextBlock
            {
                Text = text,
                FontSize = 11,
                Foreground = ModernTheme.B(mt.TextMuted),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, -2, 0, 8)
            };
        }

        UIElement BuildTriggerTab()
        {
            var root = new StackPanel();
            var banner = BuildTabUpdateBanner(1);
            if (banner != null) root.Children.Add(banner);
            Action refreshMini = delegate { };

            // Card 0: Windows-friendly anti-occlusion presets (browsers occupy y=0 on Windows!)
            var presetCard = new StackPanel();
            presetCard.Children.Add(mt.SectionHeader("Windows 防遮挡一键推荐"));
            presetCard.Children.Add(mt.SubText("Windows 最大化窗口的标签栏与关闭按钮贴着最顶边，推荐用「右侧贴边」或「屏幕左下/左上角」彻底避开遮挡与误触。"));
            var presetGrid = new Grid { Margin = new Thickness(0, 4, 0, 2) };
            for (int pi = 0; pi < 3; pi++)
                presetGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            bool isRightPreset = Settings.Get("edge.enabled", true) && cfg.Placement == PlacementMode.Right && customTriggers.Corners == ScreenCorner.None;
            bool isCornerPreset = (customTriggers.Corners & WindowsTriggerStrategy.RecommendedCorners) != 0;
            bool isTopPreset = Settings.Get("edge.enabled", true) && cfg.Placement == PlacementMode.Top && customTriggers.Corners == ScreenCorner.None;

            Action<int, string, string, bool, Action> addPreset = (col, title, desc, sel, apply) =>
            {
                var st = new StackPanel();
                var tr = new DockPanel();
                if (sel)
                {
                    var ck = new TextBlock { Text = "✓", FontSize = 11, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(mt.Brand) };
                    DockPanel.SetDock(ck, Dock.Right);
                    tr.Children.Add(ck);
                }
                tr.Children.Add(new TextBlock { Text = title, FontSize = 11.8, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(sel ? mt.Brand : mt.TextPrimary) });
                st.Children.Add(tr);
                st.Children.Add(new TextBlock { Text = desc, FontSize = 10.3, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 3, 0, 0) });
                var tile = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(10, 8, 10, 8),
                    Margin = new Thickness(col == 0 ? 0 : 4, 0, col == 2 ? 0 : 4, 0),
                    Background = ModernTheme.B(sel ? Color.FromArgb(mt.Dark ? (byte)0x22 : (byte)0x12, mt.Brand.R, mt.Brand.G, mt.Brand.B) : mt.CardSubtle),
                    BorderBrush = ModernTheme.B(sel ? mt.Brand : mt.Border),
                    BorderThickness = new Thickness(sel ? 1.4 : 1),
                    Cursor = Cursors.Hand,
                    Child = st
                };
                tile.MouseLeftButtonUp += delegate { apply(); };
                Grid.SetColumn(tile, col);
                presetGrid.Children.Add(tile);
            };
            addPreset(0, "右侧贴边 · 推荐", "避开顶部浏览器标签与关闭按钮，鼠标右甩即出", isRightPreset, delegate
            {
                Settings.Set("edge.enabled", true);
                cfg.Placement = PlacementMode.Right;
                CommitTrigger();
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                next.Corners = ScreenCorner.None;
                if (ctl.ApplyCustomTriggerSettings(next)) customTriggers = ctl.CustomTriggers;
                SwitchTab(PageAppearance);
            });
            addPreset(1, "左下 / 左上边角", "不占任何边线，贴角自动从左侧滑出，防误触", isCornerPreset, delegate
            {
                Settings.Set("edge.enabled", false);
                CommitTrigger();
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                next.Corners = WindowsTriggerStrategy.RecommendedCorners;
                if (ctl.ApplyCustomTriggerSettings(next)) customTriggers = ctl.CustomTriggers;
                SwitchTab(PageAppearance);
            });
            addPreset(2, "顶部正中", "类似 macOS 顶边横向暗盒（适合侧边标签浏览器）", isTopPreset, delegate
            {
                Settings.Set("edge.enabled", true);
                cfg.Placement = PlacementMode.Top;
                CommitTrigger();
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                next.Corners = ScreenCorner.None;
                if (ctl.ApplyCustomTriggerSettings(next)) customTriggers = ctl.CustomTriggers;
                SwitchTab(PageAppearance);
            });
            presetCard.Children.Add(presetGrid);
            root.Children.Add(mt.CardBox(presetCard));

            // Card 1: Interactive Mini Monitor Preview + Placement + Enable
            var c1 = new StackPanel();
            var c1Head = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
            if (Privacy.IsUpdateBadgeUnread(SettingsCatalog.BadgeOnboardEdgeTrigger))
                c1Head.Children.Add(MakeNewBadge("必看", "鼠标轻触屏幕侧边、边角或顶边即可滑出暗盒，可点击迷你屏随时调整。", SettingsCatalog.BadgeOnboardEdgeTrigger));
            c1Head.Children.Add(mt.SectionHeader("触发区域实时预览（与真实屏幕同步）"));
            c1.Children.Add(WrapAcknowledgeArea(c1Head, SettingsCatalog.BadgeOnboardEdgeTrigger));
            c1.Children.Add(mt.SubText("点击迷你屏的四个角落可直接开关边角触发；点击顶边 / 左边 / 右边切换贴边位置，拖动虚线热区可实时微调。"));

            // Mini Monitor Canvas (16:10)
            const double monW = 340, monH = 196;
            // Direct-manipulation drag state: horizontal drag on the top dashed zone moves
            // TopCenterPct, vertical drag on a side dashed zone moves CenterPct; the linked
            // slider below is set live so badge + config + real screen handles stay in sync.
            Slider miniPosSlider = null;
            bool miniDrag = false, miniMoved = false;
            Point miniDown = new Point();
            double miniSpan = 1; // pixels that map onto the full 0..100% range for the active drag
            var monCanvas = new Canvas { Width = monW, Height = monH, ClipToBounds = true, Background = Brushes.Transparent };
            var monScreen = new Border
            {
                Width = monW, Height = monH,
                CornerRadius = new CornerRadius(11),
                Background = new LinearGradientBrush(
                    Color.FromRgb(0x3E, 0x48, 0x6C),
                    Color.FromRgb(0xB4, 0x86, 0x82), 38),
                BorderBrush = ModernTheme.B(Color.FromRgb(0x1E, 0x20, 0x26)),
                BorderThickness = new Thickness(5),
                Cursor = Cursors.Hand,
                Child = monCanvas
            };
            monScreen.MouseLeftButtonDown += (s, e) =>
            {
                var p = e.GetPosition(monCanvas);
                miniDown = p;
                miniMoved = false;
                bool topZone = p.Y <= 44;
                bool sideZone = !topZone && (p.X <= 62 || p.X >= monW - 62);
                miniDrag = cfg.Placement == PlacementMode.Top ? topZone : sideZone;
                miniSpan = cfg.Placement == PlacementMode.Top ? (monW - 6) : (monH - 6 - 18);
                if (miniDrag) monScreen.CaptureMouse();
            };
            monScreen.MouseMove += (s, e) =>
            {
                var p = e.GetPosition(monCanvas);
                if (miniDrag && e.LeftButton == MouseButtonState.Pressed)
                {
                    monScreen.Cursor = cfg.Placement == PlacementMode.Top ? Cursors.SizeWE : Cursors.SizeNS;
                    double dist = cfg.Placement == PlacementMode.Top ? Math.Abs(p.X - miniDown.X) : Math.Abs(p.Y - miniDown.Y);
                    if (dist >= 3) miniMoved = true;
                    if (miniMoved && miniPosSlider != null)
                    {
                        double pct = (cfg.Placement == PlacementMode.Top ? p.X : p.Y) / miniSpan * 100.0;
                        double v = EdgeConfig.Clamp(Math.Round(pct), cfg.Placement == PlacementMode.Top ? 25 : 10, cfg.Placement == PlacementMode.Top ? 75 : 90);
                        if (Math.Abs(miniPosSlider.Value - v) >= 0.5) miniPosSlider.Value = v; // badge + cfg + real handles update via ValueChanged
                    }
                    return;
                }
                // Hover cursor cues: horizontal drag on the top band, vertical drag on a side band.
                if (cfg.Placement == PlacementMode.Top)
                    monScreen.Cursor = p.Y <= 44 ? Cursors.SizeWE : Cursors.Hand;
                else
                    monScreen.Cursor = (p.X <= 62 || p.X >= monW - 62) ? Cursors.SizeNS : Cursors.Hand;
            };
            monScreen.MouseLeftButtonUp += (s, e) =>
            {
                bool wasDrag = miniMoved;
                miniDrag = false;
                miniMoved = false;
                monScreen.ReleaseMouseCapture();
                monScreen.Cursor = Cursors.Hand;
                if (wasDrag) { e.Handled = true; return; }
                var p = e.GetPosition(monCanvas);
                double cwHit = monW - 6, chHit = monH - 6;
                // Clicking any of the 4 screen corners toggles that hot corner directly
                const double cHit = 26;
                ScreenCorner clickedCorner = ScreenCorner.None;
                if (p.X <= cHit && p.Y <= cHit) clickedCorner = ScreenCorner.TopLeft;
                else if (p.X >= cwHit - cHit && p.Y <= cHit) clickedCorner = ScreenCorner.TopRight;
                else if (p.X <= cHit && p.Y >= chHit - cHit) clickedCorner = ScreenCorner.BottomLeft;
                else if (p.X >= cwHit - cHit && p.Y >= chHit - cHit) clickedCorner = ScreenCorner.BottomRight;
                if (clickedCorner != ScreenCorner.None)
                {
                    var nextCornerCfg = CustomTriggerSettings.Load(new AppSettingsStore());
                    bool on = (nextCornerCfg.Corners & clickedCorner) != 0;
                    nextCornerCfg.Corners = on ? (nextCornerCfg.Corners & ~clickedCorner) : (nextCornerCfg.Corners | clickedCorner);
                    if (ctl.ApplyCustomTriggerSettings(nextCornerCfg)) customTriggers = ctl.CustomTriggers;
                    SwitchTab(PageAppearance);
                    return;
                }
                if (p.Y <= 44) cfg.Placement = PlacementMode.Top;
                else if (p.X <= 62) cfg.Placement = (Keyboard.Modifiers & ModifierKeys.Shift) != 0 ? PlacementMode.Both : PlacementMode.Left;
                else if (p.X >= monW - 62) cfg.Placement = (Keyboard.Modifiers & ModifierKeys.Shift) != 0 ? PlacementMode.Both : PlacementMode.Right;
                else return;
                CommitTrigger();
                SwitchTab(PageAppearance);
            };
            monScreen.MouseLeave += delegate { if (!miniDrag) monScreen.Cursor = Cursors.Hand; };

            refreshMini = delegate
            {
                monCanvas.Children.Clear();
                double cw = monW - 6, ch = monH - 6;

                // Simulated Windows maximized browser tab bar + top-right window controls (— □ ×)
                var browserBar = new Border
                {
                    Width = cw, Height = 15,
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x66, 0x10, 0x12, 0x18) : Color.FromArgb(0x70, 0xFF, 0xFF, 0xFF))
                };
                Canvas.SetLeft(browserBar, 0); Canvas.SetTop(browserBar, 0);
                monCanvas.Children.Add(browserBar);
                for (int tb = 0; tb < 3; tb++)
                {
                    var tabShape = new Border
                    {
                        Width = 42, Height = 9, CornerRadius = new CornerRadius(3, 3, 0, 0),
                        Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x36, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x55, 0x18, 0x20, 0x30))
                    };
                    Canvas.SetLeft(tabShape, 12 + tb * 46); Canvas.SetTop(tabShape, 5);
                    monCanvas.Children.Add(tabShape);
                }
                var closeGlyph = new TextBlock
                {
                    Text = "—  □  ×",
                    FontSize = 7.5,
                    Foreground = ModernTheme.B(mt.Dark ? Color.FromArgb(0xAA, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xAA, 0x22, 0x26, 0x30))
                };
                Canvas.SetLeft(closeGlyph, cw - 36); Canvas.SetTop(closeGlyph, 2);
                monCanvas.Children.Add(closeGlyph);

                // Bottom Windows 11 centered taskbar silhouette
                var taskbar = new Border
                {
                    Width = cw, Height = 16,
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x88, 0x0E, 0x10, 0x15) : Color.FromArgb(0x99, 0xFF, 0xFF, 0xFF))
                };
                Canvas.SetLeft(taskbar, 0); Canvas.SetTop(taskbar, ch - 16);
                monCanvas.Children.Add(taskbar);
                var tbIcons = new Border
                {
                    Width = 54, Height = 6, CornerRadius = new CornerRadius(3),
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x44, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x36, 0x10, 0x18, 0x28))
                };
                Canvas.SetLeft(tbIcons, (cw - 54) / 2); Canvas.SetTop(tbIcons, ch - 11);
                monCanvas.Children.Add(tbIcons);

                // Visual 4 hot corners on the mini monitor (clickable)
                Action<ScreenCorner, double, double, CornerRadius> drawCorner = (corner, cx, cy, cr) =>
                {
                    bool activeCorner = (customTriggers.Corners & corner) != 0;
                    var badge = new Border
                    {
                        Width = 18, Height = 18,
                        CornerRadius = cr,
                        Background = ModernTheme.B(activeCorner ? Color.FromArgb(0xCC, mt.Brand.R, mt.Brand.G, mt.Brand.B) : Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF)),
                        BorderBrush = ModernTheme.B(activeCorner ? Colors.White : Color.FromArgb(0x66, 0xFF, 0xFF, 0xFF)),
                        BorderThickness = new Thickness(activeCorner ? 1.2 : 0.8),
                        ToolTip = (activeCorner ? "已开启" : "点击开启") + " · " + WindowsTriggerStrategy.CornerAdvice(corner)
                    };
                    Canvas.SetLeft(badge, cx); Canvas.SetTop(badge, cy);
                    monCanvas.Children.Add(badge);
                };
                drawCorner(ScreenCorner.TopLeft, 0, 0, new CornerRadius(6, 0, 12, 0));
                drawCorner(ScreenCorner.TopRight, cw - 18, 0, new CornerRadius(0, 6, 0, 12));
                drawCorner(ScreenCorner.BottomLeft, 0, ch - 18, new CornerRadius(0, 12, 0, 6));
                drawCorner(ScreenCorner.BottomRight, cw - 18, ch - 18, new CornerRadius(12, 0, 6, 0));

                if (cfg.Placement == PlacementMode.Top)
                {
                    double l, r;
                    cfg.TopSpan(out l, out r);
                    double hitX = cw * l;
                    double hitW = Math.Max(20, cw * (r - l));
                    double hitH = Math.Max(10, Math.Min(28, cfg.TopHitHeightDip * 1.45));
                    double centerX = hitX + hitW / 2.0;

                    // 1. Dashed mouse trigger hit zone
                    var hitRect = new Rectangle
                    {
                        Width = hitW, Height = hitH,
                        Stroke = ModernTheme.B(Color.FromArgb(0xDD, 0xFF, 0x5A, 0x36)),
                        StrokeThickness = 1.2,
                        StrokeDashArray = new DoubleCollection(new[] { 3.0, 2.5 }),
                        Fill = ModernTheme.B(Color.FromArgb(0x26, 0xFF, 0x5A, 0x36)),
                        RadiusX = 3, RadiusY = 3
                    };
                    Canvas.SetLeft(hitRect, hitX); Canvas.SetTop(hitRect, 0);
                    monCanvas.Children.Add(hitRect);

                    // 2. Vermilion glow bar (scaled proportionally from 80..360pt onto mini monitor)
                    double barW = Math.Max(22, Math.Min(cw - 16, cw * (cfg.GlowBarWidthDip / 1280.0) * 1.45));
                    double barH = Math.Max(2.2, Math.Min(7.0, cfg.GlowLineWidthDip * 1.05));
                    var glowBar = new Border
                    {
                        Width = barW, Height = barH,
                        CornerRadius = new CornerRadius(barH / 2.0),
                        Background = ModernTheme.B(mt.Brand)
                    };
                    Canvas.SetLeft(glowBar, Math.Max(4, Math.Min(cw - barW - 4, centerX - barW / 2.0)));
                    Canvas.SetTop(glowBar, 1);
                    monCanvas.Children.Add(glowBar);

                    // 3. Semi-transparent floating Polaroid tray outline
                    double trayW = Math.Max(100, cw * (cfg.TrayWidthPct / 100.0));
                    double trayH = cfg.CardSize == TrayCardSize.Small ? 56 : (cfg.CardSize == TrayCardSize.Large ? 74 : 65);
                    var trayGrid = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                    int cardCount = Math.Max(3, Math.Min(6, (int)(trayW / 44)));
                    double miniCardW = cfg.CardSize == TrayCardSize.Small ? 26 : (cfg.CardSize == TrayCardSize.Large ? 34 : 30);
                    double miniCardH = trayH - 18;
                    for (int i = 0; i < cardCount; i++)
                    {
                        var mc = new Border
                        {
                            Width = miniCardW, Height = miniCardH, CornerRadius = new CornerRadius(2),
                            Margin = new Thickness(3, 0, 3, 0),
                            Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x55, 0xF9, 0xF6, 0xF0) : Color.FromArgb(0xD8, 0xFF, 0xFF, 0xFF)),
                            BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x40, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x2A, 0x00, 0x00, 0x00)),
                            BorderThickness = new Thickness(0.8)
                        };
                        trayGrid.Children.Add(mc);
                    }
                    var trayBox = new Border
                    {
                        Width = trayW, Height = trayH,
                        CornerRadius = new CornerRadius(8),
                        Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x78, 0x26, 0x2B, 0x36) : Color.FromArgb(0x90, 0xFF, 0xFF, 0xFF)),
                        BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x55, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x70, 0x60, 0x6A, 0x78)),
                        BorderThickness = new Thickness(1),
                        Child = trayGrid
                    };
                    Canvas.SetLeft(trayBox, (cw - trayW) / 2.0);
                    Canvas.SetTop(trayBox, Math.Max(12, hitH + 5));
                    monCanvas.Children.Add(trayBox);
                }
                else
                {
                    double t, b;
                    cfg.Span(out t, out b);
                    double availH = ch - 18;
                    double hitY = availH * t;
                    double hitH = Math.Max(16, availH * (b - t));
                    double hitW = Math.Max(10, Math.Min(28, cfg.HitWidthDip * 0.7));
                    bool drawL = cfg.Placement == PlacementMode.Left || cfg.Placement == PlacementMode.Both;
                    bool drawR = cfg.Placement == PlacementMode.Right || cfg.Placement == PlacementMode.Both;
                    if (drawL)
                    {
                        var hr = new Rectangle { Width = hitW, Height = hitH, Stroke = ModernTheme.B(mt.Brand), StrokeThickness = 1.2, StrokeDashArray = new DoubleCollection(new[] { 3.0, 2.5 }), Fill = ModernTheme.B(Color.FromArgb(0x26, 0xFF, 0x5A, 0x36)) };
                        Canvas.SetLeft(hr, 0); Canvas.SetTop(hr, hitY); monCanvas.Children.Add(hr);
                        var bar = new Border { Width = 3.5, Height = hitH, CornerRadius = new CornerRadius(2), Background = ModernTheme.B(mt.Brand) };
                        Canvas.SetLeft(bar, 1); Canvas.SetTop(bar, hitY); monCanvas.Children.Add(bar);
                    }
                    if (drawR)
                    {
                        var hr = new Rectangle { Width = hitW, Height = hitH, Stroke = ModernTheme.B(mt.Brand), StrokeThickness = 1.2, StrokeDashArray = new DoubleCollection(new[] { 3.0, 2.5 }), Fill = ModernTheme.B(Color.FromArgb(0x26, 0xFF, 0x5A, 0x36)) };
                        Canvas.SetLeft(hr, cw - hitW); Canvas.SetTop(hr, hitY); monCanvas.Children.Add(hr);
                        var bar = new Border { Width = 3.5, Height = hitH, CornerRadius = new CornerRadius(2), Background = ModernTheme.B(mt.Brand) };
                        Canvas.SetLeft(bar, cw - 4.5); Canvas.SetTop(bar, hitY); monCanvas.Children.Add(bar);
                    }
                    // Side drawer silhouette
                    double drW = 66, drH = availH - 20;
                    var dr = new Border
                    {
                        Width = drW, Height = drH, CornerRadius = new CornerRadius(7),
                        Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x78, 0x26, 0x2B, 0x36) : Color.FromArgb(0x90, 0xFF, 0xFF, 0xFF)),
                        BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x55, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x70, 0x60, 0x6A, 0x78)),
                        BorderThickness = new Thickness(1)
                    };
                    Canvas.SetLeft(dr, drawL ? hitW + 6 : cw - hitW - drW - 6);
                    Canvas.SetTop(dr, 10);
                    monCanvas.Children.Add(dr);
                }
            };
            refreshMini();

            var monitorWrap = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 8) };
            monitorWrap.Children.Add(monScreen);
            // Minimal monitor stand
            monitorWrap.Children.Add(new Border { Width = 34, Height = 8, Background = ModernTheme.B(mt.Dark ? Color.FromRgb(0x3D, 0x42, 0x4E) : Color.FromRgb(0xB8, 0xC2, 0xCE)), HorizontalAlignment = HorizontalAlignment.Center });
            monitorWrap.Children.Add(new Border { Width = 84, Height = 4, CornerRadius = new CornerRadius(2), Background = ModernTheme.B(mt.Dark ? Color.FromRgb(0x4B, 0x51, 0x5E) : Color.FromRgb(0xA6, 0xB2, 0xC0)), HorizontalAlignment = HorizontalAlignment.Center });
            c1.Children.Add(monitorWrap);

            // Visual legend so every control is self-explanatory
            var legend = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 10) };
            Action<string, Color> addLegend = (txt, col) =>
            {
                var p = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(6, 0, 6, 2) };
                p.Children.Add(new Border { Width = 10, Height = 4, CornerRadius = new CornerRadius(2), Background = ModernTheme.B(col), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 5, 0) });
                p.Children.Add(new TextBlock { Text = txt, FontSize = 11, Foreground = ModernTheme.B(mt.TextSecondary) });
                legend.Children.Add(p);
            };
            addLegend("朱红实线 = 光条长度与粗细", mt.Brand);
            addLegend("虚线框 = 鼠标感应热区", Color.FromRgb(0xFF, 0x8A, 0x65));
            addLegend("半透明框 = 展开后的暗盒", mt.TextMuted);
            c1.Children.Add(legend);

            // Quick preview action bar
            var previewBar = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 12) };
            var glowTestBtn = mt.SecondaryButton("预览顶边光条呼吸", () => ctl.PreviewTopGlow(), 30);
            glowTestBtn.Margin = new Thickness(0, 0, 8, 0);
            previewBar.Children.Add(glowTestBtn);
            var trayTestBtn = mt.PrimaryButton("试呼出暗盒", () => ctl.OpenDrawerDemo(), 30);
            trayTestBtn.Margin = new Thickness(0, 0, 8, 0);
            previewBar.Children.Add(trayTestBtn);
            previewBar.Children.Add(mt.SecondaryButton("恢复默认", () =>
            {
                cfg.ResetDefaults();
                CommitTrigger();
                SwitchTab(PageAppearance);
            }, 30));
            c1.Children.Add(previewBar);

            c1.Children.Add(mt.Hairline());
            CheckBox tEnable;
            c1.Children.Add(WrapAcknowledgeArea(mt.ToggleRow("启用屏幕边缘触发条", "关闭后仍可通过 Ctrl+Alt+P 或系统托盘图标呼出暗盒", Settings.Get("edge.enabled", true), v =>
            {
                Settings.Set("edge.enabled", v);
                ctl.ApplyEdgeConfig(EdgeConfig.Load());
                AcknowledgeBadge(SettingsCatalog.BadgeOnboardEdgeTrigger, true);
            }, out tEnable), SettingsCatalog.BadgeOnboardEdgeTrigger));
            CheckBox bottomToggle;
            c1.Children.Add(mt.ToggleRow("底边触发（自动避让任务栏）", "仅使用工作区底边中段，并自动避开屏幕四角 28px", customTriggers.BottomEdge, v =>
            {
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                next.BottomEdge = v;
                if (ctl.ApplyCustomTriggerSettings(next)) customTriggers = ctl.CustomTriggers;
            }, out bottomToggle));
            c1.Children.Add(mt.Hairline());

            int pIdx = cfg.Placement == PlacementMode.Top ? 0 : (cfg.Placement == PlacementMode.Left ? 1 : (cfg.Placement == PlacementMode.Right ? 2 : 3));
            var placeSeg = mt.SegmentedControl(new[] { "顶部正中", "左侧", "右侧（Windows 推荐）", "双侧" }, pIdx, idx =>
            {
                cfg.Placement = idx == 0 ? PlacementMode.Top : (idx == 1 ? PlacementMode.Left : (idx == 2 ? PlacementMode.Right : PlacementMode.Both));
                Privacy.MarkUpdateBadgeSeen(SettingsCatalog.BadgeOnboardEdgeTrigger);
                RefreshNavBadges();
                CommitTrigger();
                SwitchTab(PageAppearance);
            });
            placeSeg.Margin = new Thickness(0, 2, 0, 4);
            c1.Children.Add(placeSeg);
            if (cfg.Placement == PlacementMode.Top)
            {
                c1.Children.Add(mt.Hairline());
                c1.Children.Add(BuildTrayGripSidePicker());
            }
            root.Children.Add(mt.CardBox(c1));
            root.Children.Add(BuildShortcutCard());
            root.Children.Add(BuildCornerCard());

            if (!Privacy.AdvancedSettingsMode)
            {
                root.Children.Add(BuildExpandAdvancedCard("高级视图包含：发光条长度/粗细、感应热区宽高、悬停延迟、双屏内侧边缘与暗盒宽度调节。"));
                return root;
            }

            // Card 2: Placement-specific geometry & light-bar sliders with clear explanations
            var c2 = new StackPanel();
            Slider s1, s2, s3, s4, sGlowLen, sGlowThick, dwellSlider;
            TextBlock b1, b2, b3, b4, bGlowLen, bGlowThick, dwellBadge;
            if (cfg.Placement == PlacementMode.Top)
            {
                c2.Children.Add(mt.SectionHeader("顶边触发带与光条外观"));

                c2.Children.Add(mt.SliderRow("顶边发光条长度", 80, 360, cfg.GlowBarWidthDip, 4,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                    v => { if (!loading) { cfg.GlowBarWidthDip = v; CommitTrigger(); refreshMini(); } }, out sGlowLen, out bGlowLen));
                var glowLenPills = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 6) };
                Action<string, double> addGlowPreset = (lbl, val) =>
                {
                    var b = mt.SecondaryButton(lbl, () => { sGlowLen.Value = val; }, 24);
                    b.FontSize = 11; b.Padding = new Thickness(9, 0, 9, 0); b.Margin = new Thickness(0, 0, 6, 0);
                    glowLenPills.Children.Add(b);
                };
                addGlowPreset("紧凑 110pt", 110);
                addGlowPreset("默认 148pt", 148);
                addGlowPreset("长条 220pt", 220);
                addGlowPreset("超宽 300pt", 300);
                c2.Children.Add(glowLenPills);
                c2.Children.Add(SliderHint("鼠标悬停时的朱红进度条与复制时的呼吸微光共用这一长度（不影响可触发的范围）。"));

                c2.Children.Add(mt.SliderRow("发光条粗细", 1.5, 6.0, cfg.GlowLineWidthDip, 0.2,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0.0} pt", v),
                    v => { if (!loading) { cfg.GlowLineWidthDip = v; CommitTrigger(); refreshMini(); } }, out sGlowThick, out bGlowThick));
                c2.Children.Add(SliderHint("顶边朱红光条的描边粗细，拖动时屏幕最顶边同步变粗/变细。"));

                c2.Children.Add(mt.Hairline());

                c2.Children.Add(mt.SliderRow("鼠标触发区宽度（% 屏宽）", 15, 60, cfg.TopWidthPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}% 屏宽", v),
                    v => { if (!loading) { cfg.TopWidthPct = v; CommitTrigger(); refreshMini(); } }, out s1, out b1));
                c2.Children.Add(SliderHint("迷你屏里的虚线框宽度：鼠标贴到顶边这一段水平范围内，就会开始感应唤出暗盒。"));

                c2.Children.Add(mt.SliderRow("水平位置（% 屏宽）", 25, 75, cfg.TopCenterPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}%", v),
                    v => { if (!loading) { cfg.TopCenterPct = v; CommitTrigger(); refreshMini(); } }, out s2, out b2));
                miniPosSlider = s2;
                c2.Children.Add(SliderHint("触发区与光条的左右中心位置，默认 50% 居中，避开左上角标签和右上角关闭按钮；也可以直接按住迷你屏顶边的虚线框左右拖动。"));

                c2.Children.Add(mt.SliderRow("顶边感应厚度", 4, 18, cfg.TopHitHeightDip, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                    v => { if (!loading) { cfg.TopHitHeightDip = v; CommitTrigger(); refreshMini(); } }, out s3, out b3));
                c2.Children.Add(SliderHint("从屏幕最顶边往下多少像素算碰到触发区：调小防误碰浏览器标签，调大更好触发。"));

                c2.Children.Add(mt.SliderRow("悬停停留时长", 50, 600, cfg.DwellMs, 10,
                    v => (v / 1000.0).ToString("0.00", CultureInfo.InvariantCulture) + " s",
                    v => { if (!loading) { cfg.DwellMs = v; CommitTrigger(); } }, out dwellSlider, out dwellBadge));
                var dwellPills = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 6) };
                Action<string, double> addDwellPreset = (lbl, ms) =>
                {
                    var b = mt.SecondaryButton(lbl, () => { dwellSlider.Value = ms; }, 24);
                    b.FontSize = 11; b.Padding = new Thickness(9, 0, 9, 0); b.Margin = new Thickness(0, 0, 6, 0);
                    dwellPills.Children.Add(b);
                };
                addDwellPreset("极速 0.08 s", 80);
                addDwellPreset("跟手 0.16 s", 160);
                addDwellPreset("稳妥 0.35 s", 350);
                c2.Children.Add(dwellPills);
                c2.Children.Add(SliderHint("鼠标贴住顶边停稳多久后展开暗盒；快速斜穿或拖动窗口标题栏不会误触。"));
            }
            else
            {
                c2.Children.Add(mt.SectionHeader("侧边触发条几何与手势"));
                int smIdx = cfg.SideMode == SideTriggerMode.Hover ? 0 : 1;
                var smSeg = mt.SegmentedControl(new[] { "贴边悬停触发", "拉链下拉触发" }, smIdx, idx =>
                {
                    cfg.SideMode = idx == 0 ? SideTriggerMode.Hover : SideTriggerMode.Zipper;
                    CommitTrigger();
                    SwitchTab(PageAppearance);
                });
                smSeg.Margin = new Thickness(0, 2, 0, 10);
                c2.Children.Add(smSeg);

                if (cfg.SideMode == SideTriggerMode.Hover)
                {
                    c2.Children.Add(mt.SliderRow("悬停停留时长", 50, 600, cfg.DwellMs, 10,
                        v => (v / 1000.0).ToString("0.00", CultureInfo.InvariantCulture) + " s",
                        v => { if (!loading) { cfg.DwellMs = v; CommitTrigger(); } }, out dwellSlider, out dwellBadge));
                    c2.Children.Add(SliderHint("鼠标贴住侧边光条停稳多久后展开抽屉。"));
                }

                c2.Children.Add(mt.SliderRow("垂直位置（% 屏高）", 10, 90, cfg.CenterPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}%", v),
                    v => { if (!loading) { cfg.CenterPct = v; CommitTrigger(); refreshMini(); } }, out s1, out b1));
                miniPosSlider = s1;
                c2.Children.Add(SliderHint("触发条的上下中心位置；也可以直接按住迷你屏侧边的虚线框上下拖动。"));
                c2.Children.Add(mt.SliderRow("触发条长度（% 屏高）", 10, 100, cfg.LengthPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}%", v),
                    v => { if (!loading) { cfg.LengthPct = v; CommitTrigger(); refreshMini(); } }, out s2, out b2));
                c2.Children.Add(mt.SliderRow("侧边感应厚度", 6, 40, cfg.HitWidthDip, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                    v => { if (!loading) { cfg.HitWidthDip = v; CommitTrigger(); refreshMini(); } }, out s3, out b3));
                c2.Children.Add(SliderHint("从屏幕最左/最右边往内多少像素内算碰到触发条。"));
                if (cfg.SideMode == SideTriggerMode.Zipper)
                {
                    c2.Children.Add(mt.SliderRow("拉链下拉触发距离", 30, 140, cfg.TriggerDip, 2,
                        v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                        v => { if (!loading) { cfg.TriggerDip = v; CommitTrigger(); } }, out s4, out b4));
                }
                c2.Children.Add(mt.Hairline());
                CheckBox innerToggle;
                c2.Children.Add(mt.ToggleRow("双屏衔接的内侧边缘也启用", "默认关闭，防止鼠标跨屏移动时误触", cfg.InnerEdges, v =>
                {
                    if (!loading) { cfg.InnerEdges = v; CommitTrigger(); }
                }, out innerToggle));
            }
            root.Children.Add(mt.CardBox(c2));

            // Card 3: Tray size (matching Mac's 暗盒尺寸 section)
            if (cfg.Placement == PlacementMode.Top)
            {
                var c3 = new StackPanel();
                c3.Children.Add(mt.SectionHeader("暗盒尺寸"));
                Slider sTrayW;
                TextBlock bTrayW;
                c3.Children.Add(mt.SliderRow("暗盒宽度（% 屏宽）", 40, 90, cfg.TrayWidthPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}% 屏宽", v),
                    v => { if (!loading) { cfg.TrayWidthPct = v; CommitTrigger(); refreshMini(); } }, out sTrayW, out bTrayW));
                var trayPills = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 10) };
                Action<string, double> addTrayPreset = (lbl, pct) =>
                {
                    var b = mt.SecondaryButton(lbl, () => { sTrayW.Value = pct; }, 24);
                    b.FontSize = 11; b.Padding = new Thickness(9, 0, 9, 0); b.Margin = new Thickness(0, 0, 6, 0);
                    trayPills.Children.Add(b);
                };
                addTrayPreset("紧凑 52%", 52);
                addTrayPreset("均衡 68%", 68);
                addTrayPreset("宽幅 82%", 82);
                c3.Children.Add(trayPills);

                c3.Children.Add(new TextBlock { Text = "拍立得卡片尺寸", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 6) });
                int szIdx = cfg.CardSize == TrayCardSize.Small ? 0 : (cfg.CardSize == TrayCardSize.Large ? 2 : 1);
                var sizeSeg = mt.SegmentedControl(new[] { "小 · 紧凑", "中 · 推荐", "大 · 舒展" }, szIdx, idx =>
                {
                    cfg.CardSize = idx == 0 ? TrayCardSize.Small : (idx == 2 ? TrayCardSize.Large : TrayCardSize.Medium);
                    CommitTrigger();
                    refreshMini();
                });
                sizeSeg.Margin = new Thickness(0, 0, 0, 4);
                c3.Children.Add(sizeSeg);
                c3.Children.Add(SliderHint("上方迷你屏里的半透明框会实时反映暗盒宽度与卡片大小，点「试呼出暗盒」可看真实效果。"));
                root.Children.Add(mt.CardBox(c3));
            }

            return root;
        }

        UIElement BuildTrayGripSidePicker()
        {
            var wrap = new StackPanel { Margin = new Thickness(0, 4, 0, 2) };
            wrap.Children.Add(new TextBlock
            {
                Text = "顶部暗盒功能栏位置（分组 + 截屏快门）",
                FontFamily = ModernTheme.UiFont,
                FontSize = 12.2,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                Margin = new Thickness(0, 0, 0, 3)
            });
            wrap.Children.Add(new TextBlock
            {
                Text = "将「最近 / 常用 / 密钥 / + 新建 / 截屏」整块放在左侧或右侧，也可在暗盒功能栏上右键随时切换。",
                FontFamily = ModernTheme.UiFont,
                FontSize = 11.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 10)
            });

            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            Func<TrayGripSide, string, string, Border> makeChoice = (side, title, subtitle) =>
            {
                bool on = cfg.GripSide == side;
                var mini = new Grid { Height = 58 };
                if (side == TrayGripSide.Leading)
                {
                    mini.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(46) });
                    mini.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
                    mini.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                }
                else
                {
                    mini.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    mini.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
                    mini.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(46) });
                }

                var rail = new Grid { Margin = new Thickness(6, 5, 6, 5) };
                rail.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
                rail.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                var pills = new StackPanel();
                pills.Children.Add(new Border { Height = 7, CornerRadius = new CornerRadius(3), Background = ModernTheme.B(mt.Brand), Margin = new Thickness(0, 0, 0, 3) });
                pills.Children.Add(new Border { Height = 5.5, CornerRadius = new CornerRadius(2.5), Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x1C, 0x00, 0x00, 0x00)), Margin = new Thickness(0, 0, 0, 2.5) });
                pills.Children.Add(new Border { Height = 5.5, CornerRadius = new CornerRadius(2.5), Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x1C, 0x00, 0x00, 0x00)) });
                Grid.SetRow(pills, 0);
                rail.Children.Add(pills);
                var shutterMini = new Border
                {
                    Width = 12, Height = 12, CornerRadius = new CornerRadius(6),
                    Background = ModernTheme.B(mt.Brand),
                    BorderBrush = ModernTheme.B(Color.FromArgb(0xDD, 0xFF, 0xFF, 0xFF)),
                    BorderThickness = new Thickness(1.5),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 3, 0, 0)
                };
                Grid.SetRow(shutterMini, 1);
                rail.Children.Add(shutterMini);

                var sep = new Border { Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x20, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x18, 0x00, 0x00, 0x00)) };

                var cardsStrip = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 8, 0) };
                for (int ci = 0; ci < 3; ci++)
                {
                    var miniCard = new Border
                    {
                        Width = 34, Height = 40, CornerRadius = new CornerRadius(5),
                        Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x1A, 0xFF, 0xFF, 0xFF) : Colors.White),
                        BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x16, 0x00, 0x00, 0x00)),
                        BorderThickness = new Thickness(0.75),
                        Margin = new Thickness(0, 0, 5, 0)
                    };
                    var innerLine = new Border
                    {
                        Height = 16, CornerRadius = new CornerRadius(3),
                        Margin = new Thickness(3, 3, 3, 0),
                        VerticalAlignment = VerticalAlignment.Top,
                        Background = ModernTheme.B(ci == 0 ? Color.FromArgb(0x28, mt.Brand.R, mt.Brand.G, mt.Brand.B) : (mt.Dark ? Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xEC, 0xEE, 0xF3)))
                    };
                    miniCard.Child = innerLine;
                    cardsStrip.Children.Add(miniCard);
                }

                if (side == TrayGripSide.Leading)
                {
                    Grid.SetColumn(rail, 0);
                    Grid.SetColumn(sep, 1);
                    Grid.SetColumn(cardsStrip, 2);
                }
                else
                {
                    Grid.SetColumn(cardsStrip, 0);
                    Grid.SetColumn(sep, 1);
                    Grid.SetColumn(rail, 2);
                }
                mini.Children.Add(rail);
                mini.Children.Add(sep);
                mini.Children.Add(cardsStrip);

                var previewWrap = new Grid();
                previewWrap.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x10, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xF1, 0xF2, 0xF5)),
                    BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x1A, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x12, 0x00, 0x00, 0x00)),
                    BorderThickness = new Thickness(0.75),
                    ClipToBounds = true,
                    Child = mini
                });
                if (on)
                {
                    previewWrap.Children.Add(new Border
                    {
                        Width = 18, Height = 18, CornerRadius = new CornerRadius(9),
                        Background = ModernTheme.B(mt.Dark ? Colors.White : Color.FromRgb(0x18, 0x18, 0x1B)),
                        HorizontalAlignment = HorizontalAlignment.Right,
                        VerticalAlignment = VerticalAlignment.Top,
                        Margin = new Thickness(0, 5, 5, 0),
                        Child = new TextBlock
                        {
                            Text = "✓",
                            FontSize = 10,
                            FontWeight = FontWeights.Bold,
                            Foreground = ModernTheme.B(mt.Dark ? Color.FromRgb(0x18, 0x18, 0x1B) : Colors.White),
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center
                        }
                    });
                }

                var inner = new StackPanel();
                inner.Children.Add(previewWrap);
                inner.Children.Add(new TextBlock
                {
                    Text = title,
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(mt.TextPrimary),
                    Margin = new Thickness(2, 8, 2, 2)
                });
                inner.Children.Add(new TextBlock
                {
                    Text = subtitle,
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 10.6,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(2, 0, 2, 0)
                });

                var choice = new Border
                {
                    CornerRadius = new CornerRadius(14),
                    Padding = new Thickness(8),
                    Background = ModernTheme.B(on ? mt.Card : mt.CardSubtle),
                    BorderBrush = ModernTheme.B(on ? (mt.Dark ? Colors.White : Color.FromRgb(0x18, 0x18, 0x1B)) : mt.Border),
                    BorderThickness = new Thickness(on ? 1.5 : 0.8),
                    Cursor = Cursors.Hand,
                    Child = inner
                };
                choice.MouseLeftButtonUp += delegate
                {
                    cfg.GripSide = side;
                    CommitTrigger();
                    SwitchTab(PageAppearance);
                };
                return choice;
            };

            var leftCard = makeChoice(TrayGripSide.Leading, "功能栏在左侧（推荐）", "紧贴第 1 张卡片，切分组即点即用");
            Grid.SetColumn(leftCard, 0);
            row.Children.Add(leftCard);

            var rightCard = makeChoice(TrayGripSide.Trailing, "功能栏在右侧（经典）", "保留拍立得右手快门握持习惯");
            Grid.SetColumn(rightCard, 2);
            row.Children.Add(rightCard);

            wrap.Children.Add(row);
            return wrap;
        }

        UIElement BuildCornerCard()
        {
            var card = new StackPanel();
            var head = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
            var recBtn = mt.SecondaryButton("一键启用推荐角（左下 + 左上）", delegate
            {
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                next.Corners = WindowsTriggerStrategy.RecommendedCorners;
                if (ctl.ApplyCustomTriggerSettings(next)) customTriggers = ctl.CustomTriggers;
                SwitchTab(PageAppearance);
            }, 26);
            recBtn.FontSize = 11;
            DockPanel.SetDock(recBtn, Dock.Right);
            head.Children.Add(recBtn);
            head.Children.Add(mt.SectionHeader("屏幕四角（避开顶部浏览器标签）"));
            card.Children.Add(head);
            card.Children.Add(mt.SubText("鼠标移入已启用的屏幕角落稍停即可就近唤出暗盒（左两角从左侧滑出，右两角从右侧滑出），完全不占边线也不挡标签页。"));
            Slider cornerDwell;
            TextBlock cornerDwellBadge;
            card.Children.Add(mt.SliderRow("角落停留时长", 50, 600, customTriggers.CornerDwellMs, 10,
                delegate(double value) { return value.ToString("0", CultureInfo.InvariantCulture) + " ms"; },
                delegate(double value)
                {
                    var next = CustomTriggerSettings.Load(new AppSettingsStore());
                    next.CornerDwellMs = value;
                    if (ctl.ApplyCustomTriggerSettings(next)) customTriggers = ctl.CustomTriggers;
                }, out cornerDwell, out cornerDwellBadge));
            var grid = new Grid { Margin = new Thickness(0, 8, 0, 2) };
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            AddCornerToggle(grid, "左上角", ScreenCorner.TopLeft, 0, 0);
            AddCornerToggle(grid, "右上角", ScreenCorner.TopRight, 0, 1);
            AddCornerToggle(grid, "左下角", ScreenCorner.BottomLeft, 1, 0);
            AddCornerToggle(grid, "右下角", ScreenCorner.BottomRight, 1, 1);
            card.Children.Add(grid);
            return mt.CardBox(card);
        }

        void AddCornerToggle(Grid grid, string title, ScreenCorner corner, int row, int column)
        {
            bool enabled = (customTriggers.Corners & corner) != 0;
            CheckBox toggle;
            var item = mt.ToggleRow(title, WindowsTriggerStrategy.CornerAdvice(corner), enabled, delegate(bool value)
            {
                var next = CustomTriggerSettings.Load(new AppSettingsStore());
                next.Corners = value ? (next.Corners | corner) : (next.Corners & ~corner);
                if (ctl.ApplyCustomTriggerSettings(next))
                {
                    customTriggers = ctl.CustomTriggers;
                    SwitchTab(PageAppearance);
                }
            }, out toggle);
            item.Margin = new Thickness(column == 0 ? 0 : 8, 2, column == 1 ? 0 : 8, 2);
            Grid.SetRow(item, row);
            Grid.SetColumn(item, column);
            grid.Children.Add(item);
        }

        void CommitTrigger()
        {
            cfg.Save();
            ctl.ApplyEdgeConfig(cfg);
        }

        // ------------------------------------------------------------------ Tab 2: 跨设备同步 (Protocol v3: E2EE + LAN fast path)

        UIElement BuildSyncTab()
        {
            var root = new StackPanel();
            pairingRevealed = false;
            syncRoot = new StackPanel();
            root.Children.Add(syncRoot);
            RebuildSyncCards();
            if (syncTicker == null)
            {
                syncTicker = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
                syncTicker.Tick += delegate { if (activeTab == PageSync) RefreshStatus(); };
                syncTicker.Start();
            }
            return root;
        }

        /// Rebuilds the cards when the group shape changes (unpaired / owner / member).
        void RebuildSyncCards()
        {
            if (syncRoot == null) return;
            syncRoot.Children.Clear();
            lastShape = SyncShape();

            var banner = BuildTabUpdateBanner(2);
            if (banner != null) syncRoot.Children.Add(banner);

            var outbound = new StackPanel();
            outbound.Children.Add(mt.ToggleRow("将本机复制和常驻条目同步到其他设备", "关闭后仍可接收其他设备的内容", Privacy.OutboundSyncEnabled, v => { if (!loading) Privacy.OutboundSyncEnabled = v; }, out outboundToggle));
            outbound.Children.Add(mt.Hairline());
            string shotLabel = Privacy.IsUpdateBadgeUnread(SettingsCatalog.BadgeSyncScreenshotsDefault)
                ? "自动同步本机截图与图片  ● 新" : "自动同步本机截图与图片";
            outbound.Children.Add(WrapAcknowledgeArea(mt.ToggleRow(shotLabel, "默认开启：Win+Shift+S 等截图与图片自动加密同步到其他设备，可随时关闭", Privacy.SyncScreenshots, v =>
            {
                if (!loading)
                {
                    Privacy.SyncScreenshots = v;
                    AcknowledgeBadge(SettingsCatalog.BadgeSyncScreenshotsDefault, true);
                }
            }, out syncShotToggle), SettingsCatalog.BadgeSyncScreenshotsDefault));
            pinSecretToggle = null;
            if (Privacy.AdvancedSettingsMode)
            {
                outbound.Children.Add(mt.Hairline());
                outbound.Children.Add(mt.ToggleRow("同步密钥条目", "仅向同样开启此设置的设备发送", sync.PinSyncSecretEnabled,
                    v => { if (!loading) sync.PinSyncSecretEnabled = v; }, out pinSecretToggle));
            }
            syncRoot.Children.Add(mt.CardBox(outbound));
            var tempCard = new StackPanel();
            tempCard.Children.Add(mt.SectionHeader("临时互联（临时会话邀请）"));
            tempCard.Children.Add(mt.SubText(TempSession.Shared.Active
                ? "临时房间进行中，可打开窗口复制邀请码、邀请链接或发送当前剪贴板。"
                : "创建一个纯内存 E2EE 临时房间，不影响永久同步组。"));
            var tempButton = mt.PrimaryButton(TempSession.Shared.Active ? "打开临时房间" : "发起临时互联", delegate
            {
                var window = new TempSessionWindow { Owner = this };
                window.ShowDialog();
            }, 32);
            tempButton.HorizontalAlignment = HorizontalAlignment.Left;
            tempCard.Children.Add(tempButton);
            syncRoot.Children.Add(mt.CardBox(tempCard));
            pinBulkCard = new StackPanel();
            pinBulkText = mt.SubText("");
            pinBulkCard.Children.Add(pinBulkText);
            var bulkActions = new WrapPanel { Margin = new Thickness(0, 6, 0, 0) };
            bulkActions.Children.Add(mt.PrimaryButton("应用删除", () => sync.ResolvePinBulkDelete(true), 30));
            bulkActions.Children.Add(mt.SecondaryButton("忽略并恢复", () => sync.ResolvePinBulkDelete(false), 30));
            pinBulkCard.Children.Add(bulkActions);
            syncRoot.Children.Add(pinBulkCard);

            string effectiveRelay = RelayConfig.EffectiveRelay(null, sync.RelayUrl);
            string activeRelay = sync.IsPaired && sync.Group != null ? sync.Group.Relay : effectiveRelay;
            string activeHost = RelayHostLabel(activeRelay);

            // Live UX: opening this tab unpaired kicks off a background /api/health probe so the
            // top badge immediately fills in "host · profile · 文本 ≤ … · 图片 ≤ …" before create.
            if (!sync.IsPaired && sync.Limits == null && effectiveRelay.Length > 0 && !string.Equals(probedRelay, effectiveRelay, StringComparison.Ordinal))
            {
                probedRelay = effectiveRelay;
                string probe = effectiveRelay;
                System.Threading.ThreadPool.QueueUserWorkItem(_ => sync.RefreshRelayHealth(probe));
            }

            // Card 1: status + E2EE / LAN Hub / Relay badges + enable switch
            var c1 = new StackPanel();
            var topHeader = new Grid { Margin = new Thickness(0, 0, 0, 8) };
            topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var stLeft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            stLeft.Children.Add(new TextBlock { Text = "跨设备 E2EE 同步", FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            statusDot = new Ellipse { Width = 8, Height = 8, Fill = Brushes.Gray, Margin = new Thickness(10, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center };
            statusLabel = new TextBlock { FontSize = 11.8, Foreground = ModernTheme.B(mt.TextSecondary), VerticalAlignment = VerticalAlignment.Center };
            stLeft.Children.Add(statusDot);
            stLeft.Children.Add(statusLabel);
            topHeader.Children.Add(stLeft);
            syncEnableToggle = mt.ToggleSwitch(sync.Enabled, v =>
            {
                if (loading) return;
                if (v && !sync.IsPaired) { SetFeedback("请先选择下方绑定方式创建或加入同步组。", true); loading = true; syncEnableToggle.IsChecked = false; loading = false; return; }
                sync.Enabled = v;
                RefreshStatus();
            });
            Grid.SetColumn(syncEnableToggle, 1);
            topHeader.Children.Add(syncEnableToggle);
            c1.Children.Add(topHeader);

            // Capability pills row: E2EE + transport + relay host
            var pillRow = new WrapPanel { Margin = new Thickness(0, 0, 0, 6) };
            pillRow.Children.Add(SyncPill("🔒 E2EE 端到端加密", mt.Brand, Color.FromArgb(0x22, 0xFF, 0x5A, 0x36)));

            transportBadgeText = new TextBlock { FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Success) };
            transportBadge = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x28, 0x2B, 0xB6, 0x73) : Color.FromArgb(0x1E, 0x22, 0xA0, 0x62)),
                Padding = new Thickness(9, 3, 9, 3), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 6, 4),
                Visibility = Visibility.Collapsed, Child = transportBadgeText
            };
            pillRow.Children.Add(transportBadge);
            if (!string.IsNullOrEmpty(activeRelay))
            {
                pillRow.Children.Add(SyncPill("☁ " + activeHost, mt.TextSecondary, mt.Dark ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x12, 0x00, 0x00, 0x00)));
            }
            c1.Children.Add(pillRow);

            relayStatusText = new TextBlock { FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6) };
            c1.Children.Add(relayStatusText);
            noticeText = new TextBlock { FontSize = 11.8, Foreground = ModernTheme.B(mt.Warning), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6), Visibility = Visibility.Collapsed };
            c1.Children.Add(noticeText);

            if (!sync.IsPaired) BuildUnpairedSection(c1, effectiveRelay);
            else BuildGroupSection(c1);

            feedbackLabel = new TextBlock { FontSize = 11.8, Foreground = ModernTheme.B(mt.Success), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 4) };
            c1.Children.Add(feedbackLabel);
            syncRoot.Children.Add(mt.CardBox(c1));

            // Card 2 & 3: Advanced Relay, Device & Diagnostics settings (shown in Advanced mode)
            adminTokenBox = null;
            advExpander = null;
            relayDefaultBox = null;
            deviceBox = null;
            if (Privacy.AdvancedSettingsMode)
            {
                var adv = new StackPanel { Margin = new Thickness(0, 10, 0, 0) };
                adv.Children.Add(Caption("自定义中继地址（留空即使用内置公共中继：" + RelayConfig.DefaultRelayUrl + "）"));
                var relayRow = new Grid { Margin = new Thickness(0, 0, 0, 8) };
                relayRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                relayRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var relayIn = mt.RoundedInput(out relayDefaultBox, "留空使用默认：" + RelayConfig.DefaultRelayUrl, 32, true);
                relayDefaultBox.Text = sync.RelayUrl;
                relayRow.Children.Add(relayIn);
                var resetRelayBtn = mt.SecondaryButton("恢复默认", () =>
                {
                    relayDefaultBox.Text = "";
                    sync.RelayUrl = "";
                    SetFeedback("已恢复使用内置公共中继：" + RelayConfig.DefaultRelayUrl, false);
                    RebuildSyncCards();
                }, 32);
                resetRelayBtn.Margin = new Thickness(8, 0, 0, 0);
                Grid.SetColumn(resetRelayBtn, 1);
                relayRow.Children.Add(resetRelayBtn);
                adv.Children.Add(relayRow);

                adv.Children.Add(Caption("私有中继管理口令（仅自建 -profile private 中继建组时填写；使用公共中继请留空）"));
                var adminIn = mt.RoundedPasswordInput(out adminTokenBox, "使用默认公共中继请留空", 32);
                adminIn.Margin = new Thickness(0, 0, 0, 8);
                adv.Children.Add(adminIn);

                adv.Children.Add(Caption("本机设备名（配对时显示在主机上）"));
                var devIn = mt.RoundedInput(out deviceBox, Environment.MachineName, 32);
                devIn.Margin = new Thickness(0, 0, 0, 10);
                deviceBox.Text = sync.DeviceName;
                adv.Children.Add(devIn);

                var advBtns = new WrapPanel();
                var saveBtn = mt.SecondaryButton("保存设置", () =>
                {
                    string r = (relayDefaultBox.Text ?? "").Trim();
                    if (r.Length > 0 && V3.NormalizeBase(r) == null) { SetFeedback("中继地址格式不正确，例如 " + RelayConfig.ExampleRelayUrl, true); return; }
                    sync.RelayUrl = r;
                    sync.DeviceName = deviceBox.Text;
                    SetFeedback(r.Length == 0 ? "已保存（使用内置公共中继 " + RelayConfig.DefaultRelayUrl + "）。" : "已保存自定义中继与设备名。", false);
                    RebuildSyncCards();
                }, 32);
                saveBtn.Margin = new Thickness(0, 0, 8, 6);
                advBtns.Children.Add(saveBtn);
                var diagBtn = mt.SecondaryButton("复制诊断信息", () =>
                {
                    try { Clipboard.SetText(sync.DiagnosticReport()); SetFeedback("已复制诊断信息（不含任何剪贴板内容与密钥）。", false); }
                    catch (Exception) { SetFeedback("写入剪贴板失败。", true); }
                }, 32);
                diagBtn.Margin = new Thickness(0, 0, 8, 6);
                advBtns.Children.Add(diagBtn);
                adv.Children.Add(advBtns);

                advExpander = new Expander
                {
                    Header = new TextBlock
                    {
                        Text = "高级微调 · 中继地址与本机设备信息（当前：" + (string.IsNullOrEmpty(activeRelay) ? "纯局域网" : activeHost) + "）",
                        FontSize = 12.2, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary)
                    },
                    IsExpanded = false,
                    Content = adv
                };
                syncRoot.Children.Add(mt.CardBox(advExpander));

                // Card 3: privacy statement (§9.1 / §16)
                var disc = new StackPanel();
                disc.Children.Add(new TextBlock { Text = "🔒 隐私与中继说明（Protocol v3）", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), Margin = new Thickness(0, 0, 0, 4) });
                disc.Children.Add(new TextBlock
                {
                    Text = "所有内容在本机端到端加密后才发出；内置公共中继（" + RelayConfig.DefaultRelayUrl + "）或自建中继只转发密文，看不到内容、设备名和局域网地址。组密钥仅保存在本机凭据库中；同一 Wi-Fi 的设备自动走局域网高速直连。",
                    FontSize = 11.3, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, LineHeight = 18
                });
                syncRoot.Children.Add(mt.CardBox(disc, new Thickness(14, 11, 14, 11)));
            }
            else
            {
                syncRoot.Children.Add(BuildExpandAdvancedCard("高级视图包含：同步密钥常驻条目、自定义中继服务器、本机设备名与诊断信息。"));
            }

            RefreshStatus();
        }

        string RelayHostLabel(string raw)
        {
            if (string.IsNullOrEmpty(raw)) return "未配置";
            try
            {
                var u = new Uri(raw);
                if (!string.IsNullOrEmpty(u.Host)) return u.Host;
            }
            catch (Exception) { }
            return raw;
        }

        Border SyncPill(string text, Color fg, Color bg)
        {
            return new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ModernTheme.B(bg),
                Padding = new Thickness(9, 3, 9, 3),
                Margin = new Thickness(0, 0, 6, 4),
                Child = new TextBlock { Text = text, FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(fg) }
            };
        }

        Border RoleCard(string title, string badge, string detail, bool highlighted, Button actionBtn)
        {
            var stack = new DockPanel { LastChildFill = false };
            var head = new WrapPanel { Margin = new Thickness(0, 0, 0, 5) };
            head.Children.Add(new TextBlock { Text = title, FontSize = 12.8, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 2) });
            if (!string.IsNullOrEmpty(badge))
            {
                var b = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ModernTheme.B(Color.FromArgb(0x28, 0xFF, 0x5A, 0x36)),
                    Padding = new Thickness(6, 1, 6, 1), Margin = new Thickness(6, 0, 0, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock { Text = badge, FontSize = 10, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(mt.Brand) }
                };
                head.Children.Add(b);
            }
            DockPanel.SetDock(head, Dock.Top);
            stack.Children.Add(head);

            var desc = new TextBlock
            {
                Text = detail, FontSize = 11.2, Foreground = ModernTheme.B(mt.TextSecondary),
                TextWrapping = TextWrapping.Wrap, LineHeight = 17, Margin = new Thickness(0, 0, 0, 10)
            };
            DockPanel.SetDock(desc, Dock.Top);
            stack.Children.Add(desc);

            actionBtn.HorizontalAlignment = HorizontalAlignment.Stretch;
            DockPanel.SetDock(actionBtn, Dock.Bottom);
            stack.Children.Add(actionBtn);

            return new Border
            {
                Background = ModernTheme.B(highlighted ? (mt.Dark ? Color.FromArgb(0x1C, 0xFF, 0x5A, 0x36) : Color.FromArgb(0x12, 0xFF, 0x5A, 0x36)) : mt.CardSubtle),
                BorderBrush = ModernTheme.B(highlighted ? Color.FromArgb(0x66, 0xFF, 0x5A, 0x36) : mt.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(12, 11, 12, 11),
                MinHeight = 148,
                Child = stack
            };
        }

        TextBlock Caption(string t)
        {
            return new TextBlock { Text = t, FontSize = 11.5, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 4, 0, 4), TextWrapping = TextWrapping.Wrap };
        }

        Border Subtle(UIElement child)
        {
            return new Border
            {
                Background = ModernTheme.B(mt.CardSubtle), BorderBrush = ModernTheme.B(mt.Border), BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(9), Padding = new Thickness(12, 10, 12, 10), Margin = new Thickness(0, 4, 0, 8), Child = child
            };
        }

        string SyncShape()
        {
            if (!sync.IsPaired) return "none";
            if (sync.IsOwner) return "owner";
            var g = sync.Group;
            return (g != null && !string.IsNullOrEmpty(g.Relay) && !g.RelayClosed) ? "member-relay" : "member-lan";
        }

        void BuildUnpairedSection(StackPanel c1, string effectiveRelay)
        {
            // —— 3-Step Guided E2EE Setup Wizard (LAN first -> Tailscale / Self-Host -> Collapsed Official Demo Relay + Terms)
            c1.Children.Add(Caption("① 你的设备通常在什么网络环境下同步？（全模式默认端到端加密）"));
            var modeSeg = mt.SegmentedControl(new[] { "同一 Wi-Fi / 局域网（推荐 · 零服务器）", "跨网络随时同步（出门/公司/家里）" },
                setupCrossNet ? 1 : 0, idx =>
                {
                    setupCrossNet = idx == 1;
                    RebuildSyncCards();
                });
            modeSeg.Margin = new Thickness(0, 2, 0, 10);
            c1.Children.Add(modeSeg);

            if (!setupCrossNet)
            {
                var lanBox = new StackPanel();
                lanBox.Children.Add(new TextBlock { Text = "② 开启本机局域网主机（建议用最常开机的主力电脑）", FontSize = 12.2, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary) });
                lanBox.Children.Add(new TextBlock { Text = "零服务器、不限流量、极速直连。开启后本机作为组主机（仅主机可添加/移除其他设备）；同网电脑输入下方局域网地址、手机扫码即可加密入组。", FontSize = 11.2, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 3, 0, 8) });
                var lanBtns = new WrapPanel();
                var lanHostBtn = mt.PrimaryButton("开启本机局域网主机", () => ConfirmCreate(""), 32);
                lanHostBtn.Margin = new Thickness(0, 0, 8, 4);
                lanBtns.Children.Add(lanHostBtn);
                var clipJoinBtn = mt.SecondaryButton("本机是副机：从剪贴板导入链接", () =>
                {
                    string clip = "";
                    try { clip = Clipboard.ContainsText() ? Clipboard.GetText() : ""; }
                    catch (Exception) { SetFeedback("读取剪贴板失败，请把链接粘贴到下方输入框。", true); return; }
                    ConfirmAndJoin(clip);
                }, 32);
                clipJoinBtn.Margin = new Thickness(0, 0, 8, 4);
                lanBtns.Children.Add(clipJoinBtn);
                lanBox.Children.Add(lanBtns);
                c1.Children.Add(Subtle(lanBox));
            }
            else
            {
                Action<SyncAISetupPromptKind, string> copyAiPrompt = (kind, label) =>
                {
                    try
                    {
                        string text = SyncAISetupPrompts.BuildPrompt(kind, sync.DeviceName, null);
                        ClipboardWatcher.IgnoreNext();
                        Clipboard.SetText(text);
                        Sounds.PlayCopy();
                        SetFeedback("已复制英文 AI Prompt（" + label + "），直接粘贴给你的 AI 助手即可开始自动配置。", false);
                    }
                    catch (Exception ex) { SetFeedback("复制失败：" + ex.Message, true); }
                };

                // Option 1 (Most accessible): Built-in Official E2EE Relay upfront + Terms Consent
                var pubBox = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
                var pubHeader = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 4) };
                pubHeader.Children.Add(new TextBlock { Text = "方式 1 · 官方内置 E2EE 体验中继（免配置 · 扫码即用）", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
                var toggleBtn = mt.SecondaryButton(showPublicRelayTerms ? "▾ 收起" : "▸ 展开", () =>
                {
                    showPublicRelayTerms = !showPublicRelayTerms;
                    RebuildSyncCards();
                }, 24);
                toggleBtn.Margin = new Thickness(8, 0, 0, 0);
                pubHeader.Children.Add(toggleBtn);
                pubBox.Children.Add(pubHeader);
                pubBox.Children.Add(new TextBlock { Text = "已内置好端到端加密中继，无需买服务器或配置任何东西；建组后手机扫码、电脑输 8 位短码即可跨网同步。", FontSize = 11.1, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 4) });

                if (showPublicRelayTerms)
                {
                    var termsBox = new StackPanel();
                    termsBox.Children.Add(new TextBlock
                    {
                        Text = "1. 真·端到端加密：仅转发本机加密后的密文，服务器无法解密内容；剪贴内容仅在内存暂存最多 10 分钟、不写入硬盘。\n" +
                               "2. 免费体验配额：体验节点（" + RelayHostLabel(effectiveRelay) + "）单图 ≤ 5 MB、单组 ≤ 6 台、日流量上限 200 MB；同 Wi-Fi 下仍优先走局域网直连。\n" +
                               "3. 非永久免费承诺：官方公共中继为公益体验服务，不承诺永久免费或高可用 SLA，未来用户增多时可能限流或转为自建。",
                        FontSize = 11, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, LineHeight = 16.5, Margin = new Thickness(0, 0, 0, 8)
                    });
                    Button pubCreateBtn = null;
                    var termsCheck = new CheckBox
                    {
                        Content = "我已阅读并同意服务条款，了解官方体验中继的免费边界",
                        IsChecked = Privacy.AcceptedPublicRelayTerms,
                        FontSize = 11.5,
                        Foreground = ModernTheme.B(mt.TextPrimary),
                        Margin = new Thickness(0, 0, 0, 8)
                    };
                    pubCreateBtn = mt.PrimaryButton("同意条款并使用官方体验中继建组", () => ConfirmCreate(effectiveRelay), 30);
                    pubCreateBtn.HorizontalAlignment = HorizontalAlignment.Left;
                    pubCreateBtn.IsEnabled = Privacy.AcceptedPublicRelayTerms && !string.IsNullOrEmpty(effectiveRelay);
                    termsCheck.Checked += delegate { Privacy.AcceptedPublicRelayTerms = true; pubCreateBtn.IsEnabled = !string.IsNullOrEmpty(effectiveRelay); };
                    termsCheck.Unchecked += delegate { Privacy.AcceptedPublicRelayTerms = false; pubCreateBtn.IsEnabled = false; };
                    termsBox.Children.Add(termsCheck);
                    termsBox.Children.Add(pubCreateBtn);
                    pubBox.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(9),
                        Background = ModernTheme.B(Color.FromArgb(mt.Dark ? (byte)0x20 : (byte)0x12, 0xF5, 0x9E, 0x0B)),
                        BorderBrush = ModernTheme.B(Color.FromArgb(0x55, 0xF5, 0x9E, 0x0B)),
                        BorderThickness = new Thickness(1),
                        Padding = new Thickness(12, 9, 12, 9),
                        Margin = new Thickness(0, 4, 0, 0),
                        Child = termsBox
                    });
                }
                c1.Children.Add(Subtle(pubBox));

                // AI One-Click Prompt Banner (English-first)
                var aiBox = new StackPanel();
                aiBox.Children.Add(new TextBlock { Text = "想用自己的 VPS 或 Tailscale，但不想手动敲命令？", FontSize = 11.8, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary) });
                aiBox.Children.Add(new TextBlock { Text = "一键复制英文 Prompt，粘贴给你的 AI 助手（Claude / Codex / Cursor 等）即可自动部署并返回可填入的地址。", FontSize = 11, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 6) });
                var aiAutoBtn = mt.SecondaryButton("一键复制通用 AI 配置 Prompt (EN)", () => copyAiPrompt(SyncAISetupPromptKind.AutoChoose, "VPS / Tailscale 通用"), 28);
                aiAutoBtn.HorizontalAlignment = HorizontalAlignment.Left;
                aiBox.Children.Add(aiAutoBtn);
                c1.Children.Add(Subtle(aiBox));

                // Option 2: Tailscale / ZeroTier virtual LAN
                var tsBox = new StackPanel();
                tsBox.Children.Add(new TextBlock { Text = "方式 2 · Tailscale / ZeroTier 虚拟内网（零服务器 · 无限流量）", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary) });
                tsBox.Children.Add(new TextBlock { Text = "直接开启纯局域网主机即可：在另一台同 Tailscale 网的设备上填本机 Tailscale 地址，全程端到端直连，不经任何公网服务器。", FontSize = 11.1, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 6) });
                var tsBtns = new StackPanel { Orientation = Orientation.Horizontal };
                var tsBtn = mt.SecondaryButton("开启主机（用于 Tailscale / 内网直连）", () => ConfirmCreate(""), 28);
                var tsAiBtn = mt.SecondaryButton("复制给 AI 配 Tailscale (EN)", () => copyAiPrompt(SyncAISetupPromptKind.TailscaleDirect, "Tailscale 直连"), 28);
                tsAiBtn.Margin = new Thickness(8, 0, 0, 0);
                tsBtns.Children.Add(tsBtn);
                tsBtns.Children.Add(tsAiBtn);
                tsBox.Children.Add(tsBtns);
                c1.Children.Add(Subtle(tsBox));

                // Option 3: Self-hosted private relay
                var shBox = new StackPanel();
                shBox.Children.Add(new TextBlock { Text = "方式 3 · 使用自己的云服务器自建中继（长期稳定 · 无公共配额限制）", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary) });
                shBox.Children.Add(new TextBlock { Text = "单二进制零依赖，服务器仅转发密文无法解密。在你的 VPS 上运行：polaclip-relay -profile private -admin-token-file ./admin.token", FontSize = 11.1, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 6) });
                var shAiBtn = mt.SecondaryButton("一键复制给 AI 部署 VPS (EN)", () => copyAiPrompt(SyncAISetupPromptKind.VpsRelay, "VPS 私有中继"), 26);
                shAiBtn.HorizontalAlignment = HorizontalAlignment.Left;
                shAiBtn.Margin = new Thickness(0, 0, 0, 6);
                shBox.Children.Add(shAiBtn);
                var shRow = new Grid { Margin = new Thickness(0, 0, 0, 4) };
                shRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                shRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var shIn = mt.RoundedInput(out selfHostRelayBox, "填入你的中继地址，例如 https://relay.yourdomain.com", 30, true);
                if (!string.IsNullOrEmpty(sync.RelayUrl)) selfHostRelayBox.Text = sync.RelayUrl;
                shIn.Margin = new Thickness(0, 0, 8, 0);
                shRow.Children.Add(shIn);
                var shBtn = mt.PrimaryButton("用我的服务器建组", () =>
                {
                    string custom = (selfHostRelayBox.Text ?? "").Trim();
                    if (custom.Length == 0 || V3.NormalizeBase(custom) == null) { SetFeedback("请输入有效的自建中继地址，例如 " + RelayConfig.ExampleRelayUrl, true); return; }
                    sync.RelayUrl = custom;
                    ConfirmCreate(custom);
                }, 30);
                Grid.SetColumn(shBtn, 1);
                shRow.Children.Add(shBtn);
                shBox.Children.Add(shRow);
                c1.Children.Add(Subtle(shBox));
            }

            // —— join details (§7.3, §8.2) — unified smart join input (short code / host#code / LAN / Tailscale / v3 URI)
            var join = new StackPanel();
            join.Children.Add(new TextBlock { Text = "加入已有同步组（支持 8 位短码 / 链接 / 局域网或 Tailscale 地址）", FontSize = 12.2, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary) });
            join.Children.Add(new TextBlock { Text = "在任意已入组设备上点「添加新设备」，直接敲入 8 位短码（如 7K3M-9X2Q）、自建短码（relay.xxx#7K3M-9X2Q）、同网/Tailscale 主机名或 IP，或粘贴完整配对链接。", FontSize = 11.2, Foreground = ModernTheme.B(mt.TextMuted), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 8) });
            var pasteRow = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            pasteRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pasteRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var pin = mt.RoundedInput(out pairBox, "8 位短码 / host#短码 / 局域网或 Tailscale 地址 / polaclip://v3/pair?…", 32, true);
            pairBox.KeyDown += (s, e) => { if (e.Key == Key.Enter) { e.Handled = true; ConfirmAndJoin(pairBox.Text); } };
            pin.Margin = new Thickness(0, 0, 8, 0);
            pasteRow.Children.Add(pin);
            var joinBtn = mt.PrimaryButton("加入", () => ConfirmAndJoin(pairBox.Text), 32);
            Grid.SetColumn(joinBtn, 1);
            pasteRow.Children.Add(joinBtn);
            join.Children.Add(pasteRow);

            var lanRow = new Grid();
            lanRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            lanRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var lin = mt.RoundedInput(out lanHostBox, "或输入同网主机局域网地址，例如 http://192.168.1.20:8766", 32, true);
            lanHostBox.KeyDown += (s, e) => { if (e.Key == Key.Enter) { e.Handled = true; ConfirmLanJoin(); } };
            lin.Margin = new Thickness(0, 0, 8, 0);
            lanRow.Children.Add(lin);
            var lanBtn = mt.SecondaryButton("局域网配对", ConfirmLanJoin, 32);
            Grid.SetColumn(lanBtn, 1);
            lanRow.Children.Add(lanBtn);
            join.Children.Add(lanRow);

            joinSasPanel = new StackPanel { Margin = new Thickness(0, 10, 0, 0), Visibility = Visibility.Collapsed };
            joinSasText = new TextBlock { FontFamily = ModernTheme.MonoFont, FontSize = 32, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(mt.Brand), HorizontalAlignment = HorizontalAlignment.Left };
            joinStatusText = new TextBlock { FontSize = 11.8, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 6) };
            joinSasPanel.Children.Add(joinStatusText);
            joinSasPanel.Children.Add(joinSasText);
            var cancelBtn = mt.SecondaryButton("取消配对", () => { sync.CancelJoin(); RefreshStatus(); }, 28);
            cancelBtn.HorizontalAlignment = HorizontalAlignment.Left;
            joinSasPanel.Children.Add(cancelBtn);
            join.Children.Add(joinSasPanel);
            c1.Children.Add(Subtle(join));
        }

        void BuildGroupSection(StackPanel c1)
        {
            var g = sync.Group;
            bool canInvite = sync.IsOwner || (g != null && !string.IsNullOrEmpty(g.Relay) && !g.RelayClosed);
            if (canInvite)
            {
                // —— 120 s pairing window (§7.1) — 2-step guided wizard (owner or relay-backed member)
                var pair = new StackPanel();
                var head = new Grid();
                head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                head.Children.Add(new TextBlock { Text = sync.IsOwner ? "绑定新设备（2 步完成）" : "邀请新设备入组（组主机离线也可用）", FontSize = 12.8, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
                openPairBtn = mt.PrimaryButton("＋ 添加新设备（2 分钟窗口）", () =>
                {
                    SetFeedback("正在打开配对窗口…", false);
                    System.Threading.ThreadPool.QueueUserWorkItem(_ =>
                    {
                        bool ok = sync.OpenPairingWindow();
                        Dispatcher.BeginInvoke(new Action(() =>
                        {
                            if (ok)
                            {
                                pairingRevealed = true;
                                if (revealTimer != null) revealTimer.Stop();
                                revealTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
                                revealTimer.Tick += delegate { revealTimer.Stop(); pairingRevealed = false; RefreshStatus(); };
                                revealTimer.Start();
                            }
                            SetFeedback(ok ? "配对窗口已开启：第 1 步在新设备输入 8 位短码或粘贴链接，第 2 步在下方输入新设备显示的 6 位校验码。" : (sync.PairingWindow.Message ?? "无法打开配对窗口"), !ok);
                            RefreshStatus();
                        }));
                    });
                }, 32);
                Grid.SetColumn(openPairBtn, 1);
                head.Children.Add(openPairBtn);
                pair.Children.Add(head);
                if (!sync.IsOwner)
                    pair.Children.Add(mt.SubText("当前为组成员，可直接发起配对邀请（即使组主机关机或断网也能拉新设备）；断开设备仍仅限组主机操作。", new Thickness(0, 4, 0, 2)));
                pairPanel = new StackPanel { Margin = new Thickness(0, 8, 0, 0), Visibility = Visibility.Collapsed };
                pairCountdown = new TextBlock { FontSize = 11.8, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Brand) };
                pairPanel.Children.Add(pairCountdown);

                pairPanel.Children.Add(Caption("① 在新设备直接敲入下方 8 位短码（无需跨机复制），或复制完整配对链接"));
                var codeGrid = new Grid();
                codeGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                codeGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                pairShortCodeText = new TextBlock
                {
                    FontFamily = ModernTheme.MonoFont, FontSize = 20, FontWeight = FontWeights.Bold,
                    Foreground = ModernTheme.B(mt.Brand), VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap
                };
                codeGrid.Children.Add(pairShortCodeText);
                copyShortCodeBtn = mt.PrimaryButton("复制短码", CopyShortCodeSecure, 28);
                copyShortCodeBtn.FontSize = 11.2;
                copyShortCodeBtn.Margin = new Thickness(8, 0, 0, 0);
                Grid.SetColumn(copyShortCodeBtn, 1);
                codeGrid.Children.Add(copyShortCodeBtn);
                pairShortCodeBox = new Border
                {
                    Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x1E, 0xFF, 0x5A, 0x36) : Color.FromArgb(0x12, 0xFF, 0x5A, 0x36)),
                    BorderBrush = ModernTheme.B(Color.FromArgb(0x55, 0xFF, 0x5A, 0x36)),
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(12, 8, 12, 8),
                    Margin = new Thickness(0, 2, 0, 8),
                    Visibility = Visibility.Collapsed,
                    Child = codeGrid
                };
                pairPanel.Children.Add(pairShortCodeBox);

                var linkRow = new Grid { Margin = new Thickness(0, 0, 0, 8) };
                linkRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                linkRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                maskedPairingText = new TextBlock { FontFamily = ModernTheme.MonoFont, FontSize = 11, Foreground = ModernTheme.B(mt.TextPrimary), TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
                linkRow.Children.Add(maskedPairingText);
                var lb = new StackPanel { Orientation = Orientation.Horizontal };
                revealPairBtn = mt.SecondaryButton("隐藏", ToggleRevealPairing, 26);
                revealPairBtn.FontSize = 11;
                revealPairBtn.Margin = new Thickness(6, 0, 6, 0);
                lb.Children.Add(revealPairBtn);
                var copyBtn = mt.SecondaryButton("复制完整链接（60s 清除）", CopyPairingSecure, 26);
                copyBtn.FontSize = 11;
                lb.Children.Add(copyBtn);
                Grid.SetColumn(lb, 1);
                linkRow.Children.Add(lb);
                pairPanel.Children.Add(linkRow);

                pairPanel.Children.Add(Caption("② 输入新设备上显示的 6 位校验码完成加密入组"));
                pendingText = new TextBlock { FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6) };
                pairPanel.Children.Add(pendingText);
                var sasRow = new Grid();
                sasRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(170) });
                sasRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                sasRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var sasIn = mt.RoundedInput(out sasBox, "如 482 916", 34, true);
                sasBox.KeyDown += (s, e) => { if (e.Key == Key.Enter) { e.Handled = true; SubmitSas(); } };
                sasIn.Margin = new Thickness(0, 0, 8, 0);
                sasRow.Children.Add(sasIn);
                var okBtn = mt.PrimaryButton("核对校验码", SubmitSas, 34);
                Grid.SetColumn(okBtn, 1);
                sasRow.Children.Add(okBtn);
                var closeBtn = mt.SecondaryButton("关闭窗口", () => { sync.ClosePairingWindow(); RefreshStatus(); }, 34);
                closeBtn.Margin = new Thickness(8, 0, 0, 0);
                closeBtn.HorizontalAlignment = HorizontalAlignment.Left;
                Grid.SetColumn(closeBtn, 2);
                sasRow.Children.Add(closeBtn);
                pairPanel.Children.Add(sasRow);
                pairMessage = new TextBlock { FontSize = 11.5, Foreground = ModernTheme.B(mt.Warning), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 0) };
                pairPanel.Children.Add(pairMessage);
                sasConfirmationCard = new StackPanel { Margin = new Thickness(0, 8, 0, 0), Visibility = Visibility.Collapsed };
                sasConfirmationText = mt.SubText("");
                sasConfirmationCard.Children.Add(sasConfirmationText);
                var decisions = new WrapPanel { Margin = new Thickness(0, 6, 0, 0) };
                var allow = mt.PrimaryButton("确认并允许加入", () => DecideSas(true), 34);
                allow.Margin = new Thickness(0, 0, 8, 0);
                decisions.Children.Add(allow);
                decisions.Children.Add(mt.SecondaryButton("拒绝", () => DecideSas(false), 34));
                sasConfirmationCard.Children.Add(decisions);
                pairPanel.Children.Add(sasConfirmationCard);
                pair.Children.Add(pairPanel);
                c1.Children.Add(Subtle(pair));
            }
            else if (g != null)
            {
                string ownerName = "组主机";
                foreach (var r in g.Roster) { if (r.DeviceId == g.OwnerDeviceId) { ownerName = r.Name; break; } }
                c1.Children.Add(mt.SubText("当前已作为成员加入「" + ownerName + "」的纯局域网同步组；如需新增或移除设备，请在组主机上点击「添加新设备」。", new Thickness(0, 2, 0, 8)));
            }

            var devHead = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
            if (Privacy.IsUpdateBadgeUnread(SettingsCatalog.BadgeLanLightningStatus))
                devHead.Children.Add(MakeNewBadge("新", "同局域网设备现以绿色闪电 ⚡ 标识，版本过低或连接异常以黄点提示。", SettingsCatalog.BadgeLanLightningStatus));
            devHead.Children.Add(Caption("组内设备" + (g == null ? "" : "（第 " + g.Epoch + " 代密钥 · " + g.Roster.Count + " 台）")));
            c1.Children.Add(WrapAcknowledgeArea(devHead, SettingsCatalog.BadgeLanLightningStatus));
            devicesPanel = new WrapPanel { Margin = new Thickness(0, 0, 0, 6) };
            c1.Children.Add(WrapAcknowledgeArea(devicesPanel, SettingsCatalog.BadgeLanLightningStatus));

            var bottomRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 0) };
            var leaveBtn = mt.DangerButton(sync.IsOwner ? "解散此组" : "退出同步组", ConfirmLeave, 32);
            leaveBtn.Margin = new Thickness(0, 0, 8, 0);
            bottomRow.Children.Add(leaveBtn);
            c1.Children.Add(bottomRow);
        }

        void ConfirmCreate(string relayUrl)
        {
            string relay = (relayUrl ?? "").Trim();
            if (relay.Length > 0 && V3.NormalizeBase(relay) == null) { SetFeedback("中继地址格式不正确，例如 " + RelayConfig.ExampleRelayUrl, true); return; }
            string detail = relay.Length == 0
                ? "将创建纯局域网 Hub 同步组：全链路端到端加密，仅同一 Wi-Fi / Tailscale 内的设备同步，不经过任何公网服务器。"
                : "将创建云端 E2EE + 局域网同步组：\n中继：" + relay + "\n中继只转发密文，同一 Wi-Fi 下的设备自动走本机局域网 Hub 直连。";
            if (!ModernTheme.ShowConfirm(this, "创建 E2EE 同步组", "本机将成为组主机（内置局域网 Hub）", detail + "\n\n组密钥只保存在本机 DPAPI 中；创建后点「添加新设备」即可绑定其它设备。", "创建并启用", false)) return;
            string admin = adminTokenBox != null ? adminTokenBox.Password : "";
            SetFeedback("正在创建同步组…", false);
            System.Threading.ThreadPool.QueueUserWorkItem(_ =>
            {
                var r = sync.CreateGroup(relay, admin);
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    if (r == CreateResult.AdminRequired && !Privacy.AdvancedSettingsMode)
                    {
                        Privacy.AdvancedSettingsMode = true;
                        RefreshModeToggle();
                    }
                    SetFeedback(sync.LastActionMessage, r != CreateResult.Ok);
                    RebuildSyncCards();
                    if (r == CreateResult.AdminRequired && advExpander != null) advExpander.IsExpanded = true;
                    SetFeedback(sync.LastActionMessage, r != CreateResult.Ok);
                }));
            });
        }

        /// §8.2: every link MUST be confirmed (via, unverified name, full address, http warning, expiry, replacement).
        /// Supports unified Smart Join across all 4 topologies: v3 URI, 8-char code, host#code, and LAN/Tailscale host.
        void ConfirmAndJoin(string raw)
        {
            string defaultRelay = !string.IsNullOrEmpty(sync.RelayUrl) ? sync.RelayUrl : RelayConfig.DefaultRelayUrl;
            var target = CrossSync.ParseSmartJoin(raw, defaultRelay);
            if (target.Kind == SmartJoinKind.Legacy) { SetFeedback(CrossSync.LegacyLinkMessage, true); return; }
            if (target.Kind == SmartJoinKind.Invalid)
            {
                SetFeedback("请输入有效的 8 位短码（如 7K3M-9X2Q）、自建短码（relay.xxx#7K3M-9X2Q）、局域网/Tailscale 地址或 polaclip://v3/pair?… 链接。", true);
                return;
            }
            if (target.Kind == SmartJoinKind.ShortCode)
            {
                SetFeedback("正在向 " + (V3.HostOf(target.RelayBase) ?? target.RelayBase) + " 解析短码…", false);
                System.Threading.ThreadPool.QueueUserWorkItem(_ =>
                {
                    string uri, err;
                    bool ok = sync.ResolvePairCode(target.RelayBase, target.Code, out uri, out err);
                    Dispatcher.BeginInvoke(new Action(() =>
                    {
                        if (!ok) { SetFeedback(err ?? "短码解析失败", true); return; }
                        ConfirmAndJoin(uri);
                    }));
                });
                return;
            }
            if (target.Kind == SmartJoinKind.LanHost)
            {
                string detail = "地址：" + target.LanBase + "\n⚠️ 明文 HTTP：内容仍端到端加密，安全性来自邀请设备上输入的 6 位校验码。" +
                                (sync.IsPaired ? "\n\n将替换当前配对（原组的密钥会被删除）。" : "");
                if (!ModernTheme.ShowConfirm(this, "局域网 / 内网配对", "连接「" + target.DisplayName + "」？", detail, "连接", true)) return;
                if (pairBox != null) pairBox.Text = "";
                sync.JoinLanHost(target.LanBase, (ok, msg) => Dispatcher.BeginInvoke(new Action(() => { RebuildSyncCards(); SetFeedback(msg, !ok); })));
                RefreshStatus();
                return;
            }
            V3.PairUri u;
            string kind = CrossSync.CheckPairingLink(target.Uri, out u);
            if (kind != "v3") { SetFeedback("没有有效的配对链接（polaclip://v3/pair?…）。", true); return; }
            long left = u.Exp - V3Clock.UnixNow();
            if (left <= 0) { SetFeedback("该配对链接已过期，请在邀请设备上重新打开「添加设备」。", true); return; }
            string addr = u.Via == "relay" ? u.Relay : u.Hub;
            bool http = addr.StartsWith("http://", StringComparison.OrdinalIgnoreCase);
            string v3Detail = "方式：" + (u.Via == "relay" ? "经中继" : "局域网直连") + "\n邀请设备：" + u.Name + "（由链接提供，未验证）\n地址：" + addr +
                              (http ? "\n⚠️ 明文 HTTP：内容仍端到端加密，但请确认这是你自己的网络。" : "") +
                              "\n剩余有效时间：" + left + " 秒" + (sync.IsPaired ? "\n\n将替换当前配对（原组的密钥会被删除）。" : "") +
                              "\n\n连接后本机会显示 6 位校验码，请在邀请设备上输入。";
            if (!ModernTheme.ShowConfirm(this, "确认加入同步组", "是否加入该设备的同步组？", v3Detail, "加入", http)) return;
            if (pairBox != null) pairBox.Text = "";
            sync.JoinUri(u, (ok, msg) => Dispatcher.BeginInvoke(new Action(() => { RebuildSyncCards(); SetFeedback(msg, !ok); })));
            RefreshStatus();
        }

        void ConfirmLanJoin()
        {
            string b = V3.NormalizeBase(lanHostBox.Text);
            if (b == null || !(V3.LanHostOK(V3.HostOf(b)) || V3.IsLoopbackHost(V3.HostOf(b)))) { SetFeedback("请输入局域网地址，例如 http://192.168.1.20:8766", true); return; }
            string detail = "地址：" + b + "\n⚠️ 明文 HTTP：内容仍端到端加密，安全性来自主机上输入的 6 位校验码。" + (sync.IsPaired ? "\n\n将替换当前配对（原组的密钥会被删除）。" : "");
            if (!ModernTheme.ShowConfirm(this, "局域网配对", "连接该局域网主机？", detail, "连接", true)) return;
            sync.JoinLanHost(b, (ok, msg) => Dispatcher.BeginInvoke(new Action(() => { RebuildSyncCards(); SetFeedback(msg, !ok); })));
            RefreshStatus();
        }

        void SubmitSas()
        {
            string input = sasBox.Text;
            SetFeedback("正在核对校验码…", false);
            System.Threading.ThreadPool.QueueUserWorkItem(_ =>
            {
                bool ok = sync.EnterSas(input);
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    sasBox.Text = "";
                    SetFeedback(ok ? "校验码一致，请确认是否允许设备加入" : (sync.PairingWindow.Message ?? "校验码不一致"), !ok);
                    RefreshStatus();
                }));
            });
        }

        void DecideSas(bool allow)
        {
            sync.ConfirmSas(allow, ok => Dispatcher.BeginInvoke(new Action(() =>
            {
                SetFeedback(ok ? "设备已加入" : allow ? "设备未能加入，请重新配对" : "已拒绝设备加入", allow && !ok);
                RefreshStatus();
            })));
        }

        void ToggleRevealPairing()
        {
            pairingRevealed = !pairingRevealed;
            if (revealTimer != null) revealTimer.Stop();
            if (pairingRevealed)
            {
                revealTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
                revealTimer.Tick += delegate { revealTimer.Stop(); pairingRevealed = false; RefreshStatus(); };
                revealTimer.Start();
            }
            RefreshStatus();
        }

        /// §8.3: concealed clipboard write (3 Windows exclusion formats) + 60 s self-destruct.
        void CopyPairingSecure()
        {
            string code = sync.PairingWindow.InviteUri;
            if (string.IsNullOrEmpty(code)) { SetFeedback("配对窗口未打开，或当前没有可用的局域网 / 中继地址。", true); return; }
            if (SecureClipboard.WriteText(code, true, 60)) SetFeedback("已安全复制配对链接（已屏蔽 Win+V 与云历史，60 秒后自动清空）。", false);
            else SetFeedback("写入剪贴板失败。", true);
        }

        void CopyShortCodeSecure()
        {
            string code = sync.PairingWindow.ShareCodeDisplay;
            if (string.IsNullOrEmpty(code)) { SetFeedback("当前没有可用的短码。", true); return; }
            if (SecureClipboard.WriteText(code, true, 60)) SetFeedback("已复制配对短码：" + code + "（60 秒后自动清空）。", false);
            else SetFeedback("写入剪贴板失败。", true);
        }

        void ConfirmLeave()
        {
            bool owner = sync.IsOwner;
            if (!ModernTheme.ShowConfirm(this, owner ? "解散此组" : "退出同步组", owner ? "确定解散此组？" : "确定退出同步组？",
                owner ? "将删除本机保存的全部组数据（组密钥、成员凭据）。其他设备将无法再与本机同步，需要重新建组与配对。"
                      : "将通知主机撤销本机凭据，并删除本机保存的组密钥。之后需要重新配对才能再次同步。",
                owner ? "解散" : "退出并清除", true))
                return;
            sync.LeaveSyncGroup();
            SetFeedback(owner ? "已解散此组" : SyncProtocol.LeftStatus, false);
        }

        void ConfirmKick(RemoteDevice dev)
        {
            if (!ModernTheme.ShowConfirm(this, "断开设备", "确定断开「" + dev.Name + "」？",
                "该设备的凭据会被永久撤销，组密钥会立即轮换；它之后无法解密任何新内容，需要重新配对才能再次加入。", "断开设备", true))
                return;
            RemoveDevice(dev);
        }

        void RemoveDevice(RemoteDevice dev)
        {
            SetFeedback("正在断开 " + dev.Name + " 并轮换组密钥…", false);
            sync.KickDevice(dev.Id, ok => Dispatcher.BeginInvoke(new Action(() => { SetFeedback(sync.LastActionMessage ?? (ok ? "已断开" : "断开失败"), !ok); RebuildSyncCards(); })));
        }

        void SetFeedback(string msg, bool error)
        {
            if (feedbackLabel == null) return;
            feedbackLabel.Text = msg ?? "";
            feedbackLabel.Foreground = ModernTheme.B(error ? mt.Danger : mt.Success);
        }

        void OnSyncChanged() { Dispatcher.BeginInvoke(new Action(RefreshStatus)); }

        void RefreshSyncFromModel()
        {
            if (syncEnableToggle == null) return;
            RefreshStatus();
        }

        void RefreshStatus()
        {
            if (statusLabel == null) return;
            if (SyncShape() != lastShape) { RebuildSyncCards(); return; }
            loading = true;
            syncEnableToggle.IsChecked = sync.Enabled;
            if (outboundToggle != null) outboundToggle.IsChecked = Privacy.OutboundSyncEnabled;
            if (syncShotToggle != null) syncShotToggle.IsChecked = Privacy.SyncScreenshots;
            if (pinSecretToggle != null) pinSecretToggle.IsChecked = sync.PinSyncSecretEnabled;
            loading = false;
            pinBulkCard.Visibility = sync.PinBulkPending ? Visibility.Visible : Visibility.Collapsed;
            pinBulkText.Text = "「" + sync.PinBulkPeerName + "」请求删除 " + sync.PinBulkCount + " 条常驻条目";
            statusLabel.Text = sync.StatusSummary;
            switch (sync.State)
            {
                case SyncState.Connected: statusDot.Fill = ModernTheme.B(mt.Success); break;
                case SyncState.Connecting: statusDot.Fill = ModernTheme.B(mt.Warning); break;
                case SyncState.Error: statusDot.Fill = ModernTheme.B(mt.Danger); break;
                default: statusDot.Fill = ModernTheme.B(mt.TextMuted); break;
            }
            string tr = sync.TransportLabel;
            transportBadgeText.Text = tr;
            transportBadge.Visibility = string.IsNullOrEmpty(tr) ? Visibility.Collapsed : Visibility.Visible;
            string rlLine = sync.RelayStatusLine;
            string riLine = sync.RelayInfoLine;
            relayStatusText.Text = "跨网络：" + rlLine + (riLine.Length == 0 || riLine == rlLine ? "" : "　·　" + riLine);
            string notice = sync.UpgradeNotice ?? sync.ClockSkewNotice;
            noticeText.Text = notice ?? "";
            noticeText.Visibility = string.IsNullOrEmpty(notice) ? Visibility.Collapsed : Visibility.Visible;

            if (joinSasPanel != null)
            {
                bool joining = !string.IsNullOrEmpty(sync.JoinStatus) || !string.IsNullOrEmpty(sync.JoinerSas);
                joinSasPanel.Visibility = joining ? Visibility.Visible : Visibility.Collapsed;
                joinStatusText.Text = sync.JoinStatus ?? "";
                joinSasText.Text = string.IsNullOrEmpty(sync.JoinerSas) ? "" : V3.FormatSas(sync.JoinerSas);
            }

            if (pairPanel != null)
            {
                var pw = sync.PairingWindow;
                var pending = sync.PendingSasConfirm;
                pairPanel.Visibility = (pw.Open || pending != null) ? Visibility.Visible : Visibility.Collapsed;
                openPairBtn.Content = pw.Open ? "重新打开" : "添加设备（开放 2 分钟）";
                if (!pw.Open) sasFocusDone = false;
                if (pw.Open)
                {
                    if (!sasFocusDone)
                    {
                        sasFocusDone = true;
                        Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(delegate
                        {
                            if (sasBox != null) { sasBox.Focus(); Keyboard.Focus(sasBox); }
                        }));
                    }
                    pairCountdown.Text = pending != null
                        ? "校验码已匹配 · 正在等待你确认"
                        : "配对窗口开放中 · 剩余 " + pw.SecondsLeft + " 秒 · 还可输入 " + pw.RemainingAttempts + " 次";
                    string sc = pw.ShareCodeDisplay ?? "";
                    if (pairShortCodeBox != null)
                    {
                        pairShortCodeBox.Visibility = sc.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
                        pairShortCodeText.Text = sc;
                    }
                    string link = pw.InviteUri ?? "";
                    revealPairBtn.Content = pairingRevealed ? "隐藏" : "显示（30秒）";
                    maskedPairingText.Text = link.Length == 0 ? "（无可用链接：可在新设备上输入本机局域网地址）" : (pairingRevealed ? link : "polaclip://v3/pair?…&it=••••••••");
                    pendingText.Text = pw.Pending.Count == 0 ? "等待新设备连接…（新设备会显示 6 位校验码）" : "待确认：" + string.Join("、", pw.Pending.ToArray());
                }
                else if (pairShortCodeBox != null)
                {
                    pairShortCodeBox.Visibility = Visibility.Collapsed;
                }
                pairMessage.Text = pw.Message ?? "";
                sasConfirmationCard.Visibility = pending == null ? Visibility.Collapsed : Visibility.Visible;
                sasConfirmationText.Text = pending == null ? "" : "允许「" + pending.Name +
                    "」加入同步组？\n校验码 " + V3.FormatSas(pending.Sas);
            }

            if (devicesPanel == null) return;
            devicesPanel.Children.Clear();
            var g = sync.Group;
            if (g == null) return;
            var online = new HashSet<string>(sync.OnlineDevices.Select(d => d.Id));
            var reportedLeft = sync.RelayReportedLeft;
            var incompatible = sync.IncompatiblePinSyncPeers;
            bool selfHasLan = string.IsNullOrEmpty(g.Relay) || sync.OnlineDevices.Any(d => d.Id != g.DeviceId && (d.IsLanDirect || !string.IsNullOrEmpty(d.LanUrl)));
            foreach (var r in g.Roster)
            {
                var dev = new RemoteDevice { Id = r.DeviceId, Name = r.Name, Platform = r.Platform, Role = r.Role };
                var live = sync.OnlineDevices.FirstOrDefault(d => d.Id == r.DeviceId);
                bool left = reportedLeft.Contains(r.DeviceId);
                bool incompat = incompatible.Contains(r.DeviceId);
                bool isSelf = r.DeviceId == g.DeviceId;
                bool isOnline = isSelf || online.Contains(r.DeviceId);
                bool hasWarning = left || incompat;
                bool isLan = isSelf ? selfHasLan : (live != null && (live.IsLanDirect || !string.IsNullOrEmpty(live.LanUrl)));
                var item = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                if (hasWarning)
                {
                    item.Children.Add(new Ellipse
                    {
                        Width = 7.5, Height = 7.5, Fill = ModernTheme.B(Color.FromRgb(0xF5, 0x9E, 0x0B)),
                        Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center,
                        ToolTip = left ? "中继报告已退出" : "对方版本过旧，常驻条目未同步"
                    });
                }
                else if (!isOnline)
                {
                    item.Children.Add(new Ellipse
                    {
                        Width = 7, Height = 7, Fill = ModernTheme.B(mt.TextMuted), Opacity = 0.45,
                        Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center,
                        ToolTip = "离线"
                    });
                }
                else if (isLan)
                {
                    item.Children.Add(new TextBlock
                    {
                        Text = "⚡", FontSize = 11.5, FontWeight = FontWeights.Bold,
                        Foreground = ModernTheme.B(mt.Success),
                        Margin = new Thickness(0, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center,
                        ToolTip = "局域网高速直连"
                    });
                }
                else
                {
                    item.Children.Add(new Ellipse
                    {
                        Width = 7, Height = 7, Fill = ModernTheme.B(mt.Success),
                        Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center,
                        ToolTip = "端到端加密在线"
                    });
                }
                string tags = (isSelf ? "（本机）" : "") + (r.Role == "owner" ? " · 主机" : "") + (isLan ? " · 局域网" : "") +
                              (!isOnline ? " · 离线" : "") + (left ? " · 中继报告已退出" : "") +
                              (incompat ? " · 对方版本过旧，常驻条目未同步" : "");
                item.Children.Add(new TextBlock
                {
                    Text = DeviceStyle.Glyph(r.Platform, r.Name) + " " + r.Name + tags,
                    FontSize = 11.8, Foreground = ModernTheme.B(hasWarning ? Color.FromRgb(0xD9, 0x77, 0x06) : (isOnline ? mt.TextPrimary : mt.TextMuted)), VerticalAlignment = VerticalAlignment.Center
                });
                if (SyncProtocol.CanKick(dev, g.DeviceId, g.IsOwner))
                {
                    var captured = dev;
                    var kick = mt.DangerButton(left ? "移除" : "断开", () => { if (left) RemoveDevice(captured); else ConfirmKick(captured); }, 22);
                    kick.FontSize = 10.5;
                    kick.MinWidth = 44;
                    kick.Padding = new Thickness(8, 0, 8, 0);
                    kick.Margin = new Thickness(8, 0, 0, 0);
                    item.Children.Add(kick);
                }
                devicesPanel.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12), Background = ModernTheme.B(mt.CardSubtle), BorderBrush = ModernTheme.B(mt.Border),
                    BorderThickness = new Thickness(1), Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(0, 0, 6, 6), Child = item
                });
            }
        }

        // ------------------------------------------------------------------ Tab 4: 隐私与提示

        UIElement BuildPrivacyTab()
        {
            var root = new StackPanel();
            var banner = BuildTabUpdateBanner(4);
            if (banner != null) root.Children.Add(banner);

            // Card 1: Restrained Top-Edge Breathing Glow
            var c1 = new StackPanel();
            c1.Children.Add(mt.SectionHeader("防投屏提醒与顶边微光呼吸"));
            c1.Children.Add(mt.SubText("暗盒默认不自动弹出。需要会议共享屏幕或录屏时，可在下方或托盘菜单一键开启「防投屏隐藏窗口」（默认关闭以兼容 UU 远程等远控软件）。"));

            int fbIdx = Privacy.Mode == SyncFeedbackMode.BreathOnly ? 0 : (Privacy.Mode == SyncFeedbackMode.Capsule ? 1 : 2);
            var fbPreviewHost = new ContentControl { Margin = new Thickness(0, 0, 0, 10) };
            fbPreviewHost.Content = BuildFeedbackModeLivePreview(Privacy.Mode);
            var fbSeg = mt.SegmentedControl(new[] { "顶边微光呼吸（默认）", "微光 + 脱敏胶囊", "完全静音" }, fbIdx, idx =>
            {
                var nextMode = idx == 0 ? SyncFeedbackMode.BreathOnly : (idx == 1 ? SyncFeedbackMode.Capsule : SyncFeedbackMode.Silent);
                Privacy.Mode = nextMode;
                fbPreviewHost.Content = BuildFeedbackModeLivePreview(nextMode);
            });
            fbSeg.Margin = new Thickness(0, 2, 0, 8);
            c1.Children.Add(fbSeg);
            c1.Children.Add(fbPreviewHost);

            if (Privacy.AdvancedSettingsMode)
            {
                CheckBox gText, gImg, gRem;
                c1.Children.Add(mt.ToggleRow("本机复制文字时轻闪", "默认关闭，保持日常写作打字零打扰", Privacy.GlowOnLocalText, v => Privacy.GlowOnLocalText = v, out gText));
                c1.Children.Add(mt.Hairline());
                c1.Children.Add(mt.ToggleRow("本机截图 / 复制图片时轻闪", "默认开启：屏幕顶边正中轻柔呼吸 0.55 秒主题色细光带", Privacy.GlowOnLocalImage, v => Privacy.GlowOnLocalImage = v, out gImg));
                c1.Children.Add(mt.Hairline());
                c1.Children.Add(mt.ToggleRow("远端同步到达时轻闪", "默认开启：不弹出暗盒、不打断焦点", Privacy.GlowOnRemoteArrival, v => Privacy.GlowOnRemoteArrival = v, out gRem));
                c1.Children.Add(mt.Hairline());

                c1.Children.Add(new TextBlock { Text = "多屏呼吸位置", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 6) });
                int scIdx = Privacy.GlowScreens == GlowScreenScope.All ? 1 : 0;
                var scSeg = mt.SegmentedControl(new[] { "当前鼠标所在屏（默认）", "所有屏幕" }, scIdx, idx =>
                {
                    Privacy.GlowScreens = idx == 1 ? GlowScreenScope.All : GlowScreenScope.Pointer;
                });
                scSeg.Margin = new Thickness(0, 0, 0, 10);
                c1.Children.Add(scSeg);

                Slider glowWidthSlider;
                TextBlock glowWidthBadge;
                c1.Children.Add(mt.SliderRow("顶边微光条长度（与「触发区域」同步）", 80, 360, cfg.GlowBarWidthDip, 4,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                    v => { cfg.GlowBarWidthDip = v; CommitTrigger(); }, out glowWidthSlider, out glowWidthBadge));
            }

            var previewGlow = mt.SecondaryButton("预览顶边微光呼吸", () => ctl.PreviewTopGlow(), 30);
            previewGlow.HorizontalAlignment = HorizontalAlignment.Left;
            previewGlow.Margin = new Thickness(0, 4, 0, 0);
            c1.Children.Add(previewGlow);
            root.Children.Add(mt.CardBox(c1));

            // Card 2: Security & Privacy Guards
            var c2 = new StackPanel();
            c2.Children.Add(mt.SectionHeader("隐私与同步边界"));
            var shieldPreviewHost = new ContentControl { Margin = new Thickness(0, 2, 0, 10) };
            bool shieldRevealed = false;
            Action refreshShield = null;
            refreshShield = delegate
            {
                shieldPreviewHost.Content = BuildSecretShieldLivePreview(shieldRevealed, delegate
                {
                    shieldRevealed = !shieldRevealed;
                    if (refreshShield != null) refreshShield();
                });
            };
            refreshShield();
            c2.Children.Add(shieldPreviewHost);

            CheckBox tCapture, tSec, tShot, tOtpPlain;
            string capLabel = Privacy.IsUpdateBadgeUnread(SettingsCatalog.BadgeOnboardCaptureGuard)
                ? "防投屏 / 防录屏隐藏窗口  ● 必看" : "防投屏 / 防录屏隐藏窗口";
            c2.Children.Add(WrapAcknowledgeArea(mt.ToggleRow(capLabel, "开启后会议投屏与录屏不会捕获暗盒与设置页（远控软件使用时请保持关闭）", Privacy.ExcludeFromCapture, v =>
            {
                Privacy.ExcludeFromCapture = v;
                ctl.RefreshCaptureProtection();
                refreshShield();
                AcknowledgeBadge(SettingsCatalog.BadgeOnboardCaptureGuard, true);
            }, out tCapture), SettingsCatalog.BadgeOnboardCaptureGuard));
            c2.Children.Add(mt.Hairline());
            string secLabel = Privacy.IsUpdateBadgeUnread(SettingsCatalog.BadgeOnboardSyncSecrets)
                ? "允许跨设备同步密钥 / Token 内容  ● 必看" : "允许跨设备同步密钥 / Token 内容";
            c2.Children.Add(WrapAcknowledgeArea(mt.ToggleRow(secLabel, "默认关闭：识别为密码/API Key 的条目仅留在本机暗盒并固定全遮罩", Privacy.SyncSecrets, v =>
            {
                Privacy.SyncSecrets = v;
                refreshShield();
                AcknowledgeBadge(SettingsCatalog.BadgeOnboardSyncSecrets, true);
            }, out tSec), SettingsCatalog.BadgeOnboardSyncSecrets));
            c2.Children.Add(mt.Hairline());
            string shotLabel = Privacy.IsUpdateBadgeUnread(SettingsCatalog.BadgeSyncScreenshotsDefault)
                ? "自动同步本机截图与图片  ● 新" : "自动同步本机截图与图片";
            c2.Children.Add(WrapAcknowledgeArea(mt.ToggleRow(shotLabel, "默认开启：本机截图与图片自动加密同步到其他设备，可随时关闭", Privacy.SyncScreenshots, v =>
            {
                Privacy.SyncScreenshots = v;
                AcknowledgeBadge(SettingsCatalog.BadgeSyncScreenshotsDefault, true);
            }, out tShot), SettingsCatalog.BadgeSyncScreenshotsDefault));
            if (Privacy.AdvancedSettingsMode)
            {
                c2.Children.Add(mt.Hairline());
                c2.Children.Add(mt.ToggleRow("提示胶囊中显示明文验证码", "默认关闭：避免旁人看到屏幕上的验证码数字", Privacy.ShowPlaintextOtpInToast, v => Privacy.ShowPlaintextOtpInToast = v, out tOtpPlain));
                c2.Children.Add(mt.Hairline());
                CheckBox tFav;
                c2.Children.Add(mt.ToggleRow("链接卡片显示网站图标", "自动拉取链接对应的站点 Favicon（默认关闭保护浏览隐私）", Privacy.LoadFavicons, v => Privacy.LoadFavicons = v, out tFav));
            }
            root.Children.Add(mt.CardBox(c2));

            // Card 3: Excluded Apps ("不记录这些 App", matches macOS GeneralTab.privacyAndExclusionsPane)
            var exclCard = new StackPanel();
            exclCard.Children.Add(mt.SectionHeader("不记录这些 App"));
            exclCard.Children.Add(mt.SubText("从这些 Windows 进程复制的内容将完全跳过记录与同步，适合密码管理器与私密客户端。"));
            var excluded = Privacy.ExcludedApps;
            if (excluded.Count == 0)
            {
                exclCard.Children.Add(new TextBlock
                {
                    Text = "当前未排除任何应用；可点击下方常用预设、选择 .exe 或手动输入进程名添加。",
                    FontSize = 11.2,
                    Foreground = ModernTheme.B(mt.TextMuted),
                    Margin = new Thickness(0, 2, 0, 8)
                });
            }
            else
            {
                for (int i = 0; i < excluded.Count; i++)
                {
                    if (i > 0) exclCard.Children.Add(mt.Hairline());
                    string proc = excluded[i];
                    var row = new DockPanel { Margin = new Thickness(0, 3, 0, 3) };
                    var rmBtn = mt.SecondaryButton("移除", delegate
                    {
                        var next = Privacy.ExcludedApps;
                        next.RemoveAll(x => string.Equals(x, proc, StringComparison.OrdinalIgnoreCase));
                        Privacy.ExcludedApps = next;
                        SwitchTab(PageGeneral);
                    }, 24);
                    DockPanel.SetDock(rmBtn, Dock.Right);
                    row.Children.Add(rmBtn);
                    row.Children.Add(new TextBlock
                    {
                        Text = proc + ".exe",
                        FontFamily = ModernTheme.MonoFont,
                        FontSize = 12,
                        FontWeight = FontWeights.Medium,
                        Foreground = ModernTheme.B(mt.TextPrimary),
                        VerticalAlignment = VerticalAlignment.Center
                    });
                    exclCard.Children.Add(row);
                }
            }

            exclCard.Children.Add(mt.Hairline());
            var presetRow = new WrapPanel { Margin = new Thickness(0, 2, 0, 8) };
            string[] commonPwManagers = { "1Password", "KeePass", "Bitwarden", "Enpass" };
            for (int i = 0; i < commonPwManagers.Length; i++)
            {
                string pm = commonPwManagers[i];
                bool already = Privacy.IsProcessExcluded(pm);
                var chip = new Border
                {
                    CornerRadius = new CornerRadius(7),
                    Background = ModernTheme.B(already ? Color.FromArgb(0x20, mt.Brand.R, mt.Brand.G, mt.Brand.B) : mt.CardSubtle),
                    BorderBrush = ModernTheme.B(already ? mt.Brand : mt.Border),
                    BorderThickness = new Thickness(0.9),
                    Padding = new Thickness(8, 3, 8, 3),
                    Margin = new Thickness(0, 0, 6, 4),
                    Cursor = Cursors.Hand,
                    Child = new TextBlock
                    {
                        Text = (already ? "✓ " : "+ ") + pm,
                        FontSize = 10.8,
                        Foreground = ModernTheme.B(already ? mt.Brand : mt.TextPrimary)
                    }
                };
                chip.MouseLeftButtonUp += delegate
                {
                    var next = Privacy.ExcludedApps;
                    string norm = ExcludedAppMatcher.NormalizeName(pm);
                    if (next.Any(x => string.Equals(x, norm, StringComparison.OrdinalIgnoreCase)))
                        next.RemoveAll(x => string.Equals(x, norm, StringComparison.OrdinalIgnoreCase));
                    else
                        next.Add(norm);
                    Privacy.ExcludedApps = next;
                    SwitchTab(PageGeneral);
                };
                presetRow.Children.Add(chip);
            }
            exclCard.Children.Add(presetRow);

            var addExclRow = new Grid();
            addExclRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            addExclRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
            addExclRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            addExclRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
            addExclRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var pickExeBtn = mt.SecondaryButton("选择 .exe", delegate
            {
                var dlg = new Microsoft.Win32.OpenFileDialog
                {
                    Title = "选择不记录剪贴板的程序",
                    Filter = "应用程序 (*.exe)|*.exe|所有文件 (*.*)|*.*",
                    Multiselect = true
                };
                if (dlg.ShowDialog(this) == true)
                {
                    var next = Privacy.ExcludedApps;
                    for (int k = 0; k < dlg.FileNames.Length; k++)
                    {
                        string norm = ExcludedAppMatcher.NormalizeName(dlg.FileNames[k]);
                        if (norm.Length > 0 && !next.Any(x => string.Equals(x, norm, StringComparison.OrdinalIgnoreCase)))
                            next.Add(norm);
                    }
                    Privacy.ExcludedApps = next;
                    SwitchTab(PageGeneral);
                }
            }, 30);
            Grid.SetColumn(pickExeBtn, 0);
            addExclRow.Children.Add(pickExeBtn);

            TextBox exclBox;
            var exclInput = mt.RoundedInput(out exclBox, "输入进程名（如 1password.exe）", 30, false);
            Grid.SetColumn(exclInput, 2);
            addExclRow.Children.Add(exclInput);

            var addBtn = mt.PrimaryButton("添加", delegate
            {
                string norm = ExcludedAppMatcher.NormalizeName(exclBox.Text);
                if (norm.Length == 0) return;
                var next = Privacy.ExcludedApps;
                if (!next.Any(x => string.Equals(x, norm, StringComparison.OrdinalIgnoreCase)))
                {
                    next.Add(norm);
                    Privacy.ExcludedApps = next;
                }
                SwitchTab(PageGeneral);
            }, 30);
            Grid.SetColumn(addBtn, 4);
            addExclRow.Children.Add(addBtn);
            exclCard.Children.Add(addExclRow);
            root.Children.Add(mt.CardBox(exclCard));

            var revealCard = new StackPanel();
            revealCard.Children.Add(mt.SectionHeader("密钥显影时长"));
            revealCard.Children.Add(mt.SubText("显影只在当前卡片上短暂显示明文；选择「永久」后保持显示，直到卡片重新渲染。"));
            int revealIndex = cfg.SecretRevealSeconds == 0 ? 3 : (cfg.SecretRevealSeconds == 5 ? 1 : (cfg.SecretRevealSeconds == 7 ? 2 : 0));
            var revealPicker = mt.SegmentedControl(new[] { "3 秒", "5 秒", "7 秒", "永久" }, revealIndex, delegate(int index)
            {
                cfg.SecretRevealSeconds = index == 3 ? 0 : (index == 2 ? 7 : (index == 1 ? 5 : 3));
                CommitTrigger();
            });
            revealCard.Children.Add(revealPicker);
            root.Children.Add(mt.CardBox(revealCard));

            if (!Privacy.AdvancedSettingsMode)
            {
                root.Children.Add(BuildExpandAdvancedCard("高级微调包含：微光触发细项、多屏呼吸位置与明文验证码开关。"));
            }
            return root;
        }

        UIElement BuildFeedbackModeLivePreview(SyncFeedbackMode mode)
        {
            var bg = new LinearGradientBrush(
                mt.Dark ? Color.FromRgb(0x28, 0x2B, 0x35) : Color.FromRgb(0xEA, 0xED, 0xF5),
                mt.Dark ? Color.FromRgb(0x1F, 0x20, 0x26) : Color.FromRgb(0xF5, 0xEE, 0xE8),
                35);
            var desk = new Grid { Height = 54, Background = bg };
            desk.Children.Add(new Border
            {
                Height = 8,
                VerticalAlignment = VerticalAlignment.Top,
                Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x55, 0x00, 0x00, 0x00) : Color.FromArgb(0xB8, 0xFF, 0xFF, 0xFF))
            });

            if (mode == SyncFeedbackMode.BreathOnly)
            {
                var glow = new LinearGradientBrush { StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5) };
                glow.GradientStops.Add(new GradientStop(Color.FromArgb(0x18, mt.Brand.R, mt.Brand.G, mt.Brand.B), 0.0));
                glow.GradientStops.Add(new GradientStop(mt.Brand, 0.5));
                glow.GradientStops.Add(new GradientStop(Color.FromArgb(0x18, mt.Brand.R, mt.Brand.G, mt.Brand.B), 1.0));
                desk.Children.Add(new Border
                {
                    Width = 110,
                    Height = 4,
                    CornerRadius = new CornerRadius(2),
                    Background = glow,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, 9, 0, 0)
                });
                desk.Children.Add(new TextBlock
                {
                    Text = "顶边柔光一闪即逝，不弹窗、不抢焦点",
                    FontSize = 10.5,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Bottom,
                    Margin = new Thickness(0, 0, 0, 8)
                });
            }
            else if (mode == SyncFeedbackMode.Capsule)
            {
                var pillRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                pillRow.Children.Add(new Ellipse { Width = 6, Height = 6, Fill = ModernTheme.B(mt.Brand), Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
                pillRow.Children.Add(new TextBlock
                {
                    Text = "来自 Mac · 收到 1 项新内容（不泄露摘要）",
                    FontSize = 10.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(Color.FromRgb(0x1F, 0x20, 0x24))
                });
                desk.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ModernTheme.B(Color.FromArgb(0xF2, 0xFF, 0xFF, 0xFF)),
                    BorderBrush = ModernTheme.B(Color.FromArgb(0x28, 0x00, 0x00, 0x00)),
                    BorderThickness = new Thickness(0.8),
                    Padding = new Thickness(10, 4, 10, 4),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 6, 0, 0),
                    Child = pillRow
                });
            }
            else
            {
                desk.Children.Add(new TextBlock
                {
                    Text = "🔕 完全静默 · 内容静静入盒，零打扰",
                    FontSize = 11,
                    Foreground = ModernTheme.B(mt.TextMuted),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 5, 0, 0)
                });
            }

            return new Border
            {
                CornerRadius = new CornerRadius(9),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0.8),
                ClipToBounds = true,
                Child = desk
            };
        }

        UIElement BuildSecretShieldLivePreview(bool revealed, Action onToggleReveal)
        {
            bool hideCapture = Privacy.ExcludeFromCapture;
            bool syncSecrets = Privacy.SyncSecrets;

            var wrap = new StackPanel();
            var topRow = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var hint = new TextBlock
            {
                Text = revealed ? "已显影 · 再点隐藏" : "点按卡片试看显影",
                FontSize = 10,
                FontWeight = FontWeights.Medium,
                Foreground = ModernTheme.B(mt.Brand),
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(hint, Dock.Right);
            topRow.Children.Add(hint);
            topRow.Children.Add(new TextBlock
            {
                Text = "实时防窥预览",
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextMuted),
                VerticalAlignment = VerticalAlignment.Center
            });
            wrap.Children.Add(topRow);

            var cardRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            cardRow.Children.Add(new Border
            {
                Width = 32,
                Height = 32,
                CornerRadius = new CornerRadius(8),
                Background = ModernTheme.B(Color.FromArgb(0x28, 0xF5, 0x9E, 0x0B)),
                Margin = new Thickness(0, 0, 10, 0),
                Child = new TextBlock
                {
                    Text = revealed ? "🔓" : "🛡",
                    FontSize = 14,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            });

            var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var badgeLine = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
            badgeLine.Children.Add(new TextBlock
            {
                Text = revealed ? "sk-proj-9a8f2c4e1b7d" : "sk-proj-••••••••••••",
                FontFamily = ModernTheme.MonoFont,
                FontSize = 11.2,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(mt.TextPrimary),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 6, 0)
            });
            badgeLine.Children.Add(MakePreviewChip(revealed ? "临时显影" : "已打码", Color.FromRgb(0xD9, 0x77, 0x06), Color.FromArgb(0x24, 0xF5, 0x9E, 0x0B)));
            badgeLine.Children.Add(MakePreviewChip(hideCapture ? "录屏隐身" : "录屏可见",
                hideCapture ? mt.Success : mt.TextMuted,
                hideCapture ? Color.FromArgb(0x22, 0x22, 0xA0, 0x62) : (mt.Dark ? Color.FromArgb(0x1E, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x12, 0x00, 0x00, 0x00))));
            badgeLine.Children.Add(MakePreviewChip(syncSecrets ? "允许加密跨端" : "仅留本机",
                syncSecrets ? mt.Brand : mt.TextSecondary,
                syncSecrets ? Color.FromArgb(0x22, mt.Brand.R, mt.Brand.G, mt.Brand.B) : (mt.Dark ? Color.FromArgb(0x1E, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x12, 0x00, 0x00, 0x00))));
            info.Children.Add(badgeLine);
            info.Children.Add(new TextBlock
            {
                Text = hideCapture
                    ? "会议共享屏幕或录屏时自动隐藏暗盒；密钥条目默认固定长度遮罩"
                    : "当前录屏可见（适合远程协助）；开启下方防投屏开关可随时会议隐身",
                FontSize = 10.2,
                Foreground = ModernTheme.B(mt.TextMuted),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 3, 0, 0)
            });
            cardRow.Children.Add(info);

            var card = new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(10, 8, 10, 8),
                Background = ModernTheme.B(mt.CardSubtle),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0.8),
                Cursor = Cursors.Hand,
                Child = cardRow
            };
            card.MouseLeftButtonUp += delegate { if (onToggleReveal != null) onToggleReveal(); };
            wrap.Children.Add(card);
            return wrap;
        }

        Border MakePreviewChip(string text, Color fg, Color bg)
        {
            return new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ModernTheme.B(bg),
                Padding = new Thickness(6, 1.5, 6, 1.5),
                Margin = new Thickness(0, 0, 5, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = text,
                    FontSize = 9.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(fg)
                }
            };
        }

        // ------------------------------------------------------------------ Tab 3: 收藏分组（常驻库）

        UIElement BuildPinboardTab()
        {
            var root = new StackPanel();
            var banner = BuildTabUpdateBanner(3);
            if (banner != null) root.Children.Add(banner);

            // Card 0 (conditional): Vault lock banner — the file was NEVER overwritten.
            var pb0 = ctl.Pinboard;
            if (pb0.IsLocked)
            {
                var lb = new StackPanel();
                lb.Children.Add(mt.SectionHeader("⚠ 常驻库已锁定（本地文件未被改写）"));
                string kind = pb0.LockErrorKind ?? "error";
                string kindLabel = kind == "keyUnavailable" ? "本机密钥不可用（可能换了账户/机器）"
                    : kind == "keyMismatch" ? "数据密钥与文件不匹配"
                    : kind == "corrupt" ? "文件已损坏"
                    : kind == "io" ? "文件读写失败" : kind;
                lb.Children.Add(mt.SubText("读取 / 解密本机常驻库失败：" + kindLabel + "。\npinboard2.dat 与 pinboard.dat 均未被覆盖。可重试、从每日滚动备份恢复、导入 .pcvault 加密备份，或保留旧文件新建空库。"));

                var btnRow = new WrapPanel { Margin = new Thickness(0, 8, 0, 2) };
                var retry = mt.SecondaryButton("重试", () =>
                {
                    ctl.Pinboard.RetryLoad();
                    pageHost.Content = BuildPinboardTab();
                }, 30);
                retry.Margin = new Thickness(0, 0, 6, 6);
                btnRow.Children.Add(retry);

                var fromBak = mt.SecondaryButton("从备份恢复", () =>
                {
                    string used = ctl.Pinboard.RecoverFromBackup();
                    if (used == null)
                        ModernTheme.ShowConfirm(this, "从备份恢复", "没有可用的滚动备份", ".bak1~.bak3 均不存在或同样无法读取。", "知道了", false);
                    pageHost.Content = BuildPinboardTab();
                }, 30);
                fromBak.Margin = new Thickness(0, 0, 6, 6);
                btnRow.Children.Add(fromBak);

                var imp = mt.SecondaryButton("导入加密备份", () =>
                {
                    ImportPcVaultFlow();
                    pageHost.Content = BuildPinboardTab();
                }, 30);
                imp.Margin = new Thickness(0, 0, 6, 6);
                btnRow.Children.Add(imp);

                var fresh = mt.DangerButton("新建空库（保留旧文件）", () =>
                {
                    if (ModernTheme.ShowConfirm(this, "新建空库", "确定要新建一个空的本机常驻库？",
                        "无法读取的旧文件会被移为 pinboard2.dat.locked-<时间戳> 保留在 %APPDATA%\\PolaClip，不会被删除。之后新建的条目将写入新的加密库。", "新建空库", true))
                    {
                        ctl.Pinboard.NewEmptyVault();
                        pageHost.Content = BuildPinboardTab();
                    }
                }, 30);
                fresh.Margin = new Thickness(0, 0, 6, 6);
                btnRow.Children.Add(fresh);
                lb.Children.Add(btnRow);
                root.Children.Add(mt.CardBox(lb));
            }

            // Card 3: Persistent Pinboard Manager (groups + items + backup + diagnostics)
            var c3 = new StackPanel();
            var pinHeader = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            pinHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pinHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            pinHeader.Children.Add(mt.SectionHeader("常驻库管理（AES-256-GCM + DPAPI 加密持久化）"));
            var addGrpBtn = mt.SecondaryButton("+ 新建分组", () =>
            {
                string name, unused;
                if (ModernTheme.ShowInputDialog(this, "新建常驻分组", "分组名称（最多 12 字）", "", "例如：地址 / 常用语 / 代码", null, null, null, out name, out unused))
                {
                    var pb = ctl.Pinboard;
                    string hex = PinboardStore.PaletteHex[pb.Groups.Count % PinboardStore.PaletteHex.Length];
                    if (pb.AddGroup(name, hex) != null) pageHost.Content = BuildPinboardTab();
                }
            }, 26);
            addGrpBtn.FontSize = 11.5;
            Grid.SetColumn(addGrpBtn, 1);
            pinHeader.Children.Add(addGrpBtn);
            c3.Children.Add(pinHeader);
            c3.Children.Add(mt.SubText("「密钥」分组条目始终以固定长度遮罩显示 CONFIDENTIAL，仅备注名明文显示；点按 [复制] 一键隐匿复制（60 秒后自动清除），永不外发同步。库文件 pinboard2.dat 加密保存在 %APPDATA%\\PolaClip。"));

            var groups = ctl.Pinboard.Groups;
            for (int i = 0; i < groups.Count; i++)
            {
                var g = groups[i];
                var captured = g;
                var box = new StackPanel { Margin = new Thickness(0, 0, 0, 6) };

                var row = new Grid { Margin = new Thickness(0, 2, 0, 2) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                left.Children.Add(new Ellipse { Width = 8, Height = 8, Fill = ModernTheme.B(ModernTheme.ParseHex(g.ColorHex, mt.Cobalt)), Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center });
                left.Children.Add(new TextBlock
                {
                    Text = (g.IsSecretGroup ? "🔑 " : "") + g.Name + (g.IsBuiltIn ? "（内置）" : "") + "  ·  " + ctl.Pinboard.CountIn(g.Name) + " 条",
                    FontSize = 12.2, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary)
                });
                row.Children.Add(left);

                var headBtns = new StackPanel { Orientation = Orientation.Horizontal };
                if (!g.IsBuiltIn)
                {
                    var del = mt.DangerButton("删除分组", () =>
                    {
                        if (ModernTheme.ShowConfirm(this, "删除自定义分组", "删除分组「" + captured.Name + "」？",
                            "该分组中的已有条目不会丢失，会自动移入「常用」分组。", "删除分组", true))
                        {
                            ctl.Pinboard.DeleteGroup(captured.Id);
                            pageHost.Content = BuildPinboardTab();
                        }
                    }, 24);
                    del.FontSize = 11;
                    del.MinWidth = 56;
                    headBtns.Children.Add(del);
                }
                Grid.SetColumn(headBtns, 1);
                row.Children.Add(headBtns);
                box.Children.Add(row);

                // Item rows: remark title (editable) + fixed mask for secrets + [复制] [移动] [删除]
                var pinnedItems = ctl.Pinboard.ItemsIn(g.Name);
                foreach (var p in pinnedItems)
                {
                    var item = p;
                    var irow = new Grid { Margin = new Thickness(0, 2, 0, 2) };
                    irow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    irow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var ileft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                    var titleTb = new TextBlock
                    {
                        Text = string.IsNullOrEmpty(item.Title) ? "（无备注名）" : item.Title,
                        FontSize = 11.8, Foreground = ModernTheme.B(mt.TextPrimary),
                        TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 150,
                        VerticalAlignment = VerticalAlignment.Center,
                        ToolTip = item.Secret ? "备注名（明文显示）" : item.Title
                    };
                    ileft.Children.Add(titleTb);
                    if (item.Secret)
                    {
                        ileft.Children.Add(new TextBlock
                        {
                            Text = "••••••••••••", FontFamily = ModernTheme.MonoFont, FontSize = 11,
                            Foreground = ModernTheme.B(mt.TextMuted), VerticalAlignment = VerticalAlignment.Center,
                            Margin = new Thickness(8, 0, 0, 0)
                        });
                    }
                    irow.Children.Add(ileft);

                    var ibtns = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                    var copyBtn = mt.SecondaryButton("复制", () =>
                    {
                        bool ok = SecureClipboard.WriteText(item.Text, ClipboardPrivacy.ShouldConceal(true, item.Secret),
                            item.Secret ? SecretCopyPolicy.BurnSeconds : 0);
                        SetPinFeedback(ok ? (item.Secret ? SecretCopyPolicy.CopiedToast(item.Title) : "已复制「" + item.Title + "」") : "复制失败", !ok);
                    }, 22);
                    copyBtn.FontSize = 10.5;
                    copyBtn.Margin = new Thickness(4, 0, 0, 0);
                    copyBtn.Padding = new Thickness(8, 0, 8, 0);
                    ibtns.Children.Add(copyBtn);

                    var renameBtn = mt.SecondaryButton("重命名", () =>
                    {
                        string nextTitle, unused;
                        if (ModernTheme.ShowInputDialog(this, "重命名常驻条目", "备注名（会明文显示）", item.Title, "输入备注名…", null, null, null, out nextTitle, out unused))
                        {
                            if (item.Secret)
                            {
                                string err = PinboardStore.ValidateSecretTitle(nextTitle, item.Text);
                                if (err != null) { SetPinFeedback(err, true); return; }
                            }
                            if (ctl.Pinboard.RenameItem(item.Id, nextTitle)) pageHost.Content = BuildPinboardTab();
                        }
                    }, 22);
                    renameBtn.FontSize = 10.5;
                    renameBtn.Margin = new Thickness(4, 0, 0, 0);
                    renameBtn.Padding = new Thickness(8, 0, 8, 0);
                    ibtns.Children.Add(renameBtn);

                    Button moveBtn = null;
                    moveBtn = mt.SecondaryButton("移动 ▾", () =>
                    {
                        var moveMenu = new ContextMenu();
                        foreach (var tg in ctl.Pinboard.Groups)
                        {
                            if (tg.Name == item.GroupName) continue;
                            var target = tg;
                            var mi = new MenuItem { Header = target.Name };
                            mi.Click += delegate
                            {
                                ctl.Pinboard.MoveItem(item.Id, target.Name);
                                pageHost.Content = BuildPinboardTab();
                            };
                            moveMenu.Items.Add(mi);
                        }
                        if (moveMenu.Items.Count > 0)
                        {
                            moveMenu.PlacementTarget = moveBtn;
                            moveMenu.Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom;
                            moveMenu.IsOpen = true;
                        }
                    }, 22);
                    moveBtn.FontSize = 10.5;
                    moveBtn.Margin = new Thickness(4, 0, 0, 0);
                    moveBtn.Padding = new Thickness(8, 0, 8, 0);
                    ibtns.Children.Add(moveBtn);

                    var delBtn = mt.DangerButton("删除", () =>
                    {
                        string label = item.Secret ? "该密钥条目" : "「" + item.Title + "」";
                        if (ModernTheme.ShowConfirm(this, "删除常驻条目", "确定删除" + label + "？",
                            "将从本机常驻库中移除（删除会记录为墓碑，不再出现在任何分组）。", "删除", true))
                        {
                            ctl.Pinboard.RemoveItem(item.Id);
                            pageHost.Content = BuildPinboardTab();
                        }
                    }, 22);
                    delBtn.FontSize = 10.5;
                    delBtn.Margin = new Thickness(4, 0, 0, 0);
                    delBtn.Padding = new Thickness(8, 0, 8, 0);
                    ibtns.Children.Add(delBtn);

                    Grid.SetColumn(ibtns, 1);
                    irow.Children.Add(ibtns);

                    box.Children.Add(new Border
                    {
                        Background = ModernTheme.B(mt.CardSubtle),
                        CornerRadius = new CornerRadius(7),
                        Padding = new Thickness(10, 4, 6, 4),
                        Margin = new Thickness(0, 1, 0, 1),
                        Child = irow
                    });
                }

                if (pinnedItems.Count == 0)
                    box.Children.Add(mt.SubText("（空 — 右键卡片收入常驻，或暗盒内点 + 添加）", new Thickness(0, 0, 0, 2)));

                c3.Children.Add(new Border
                {
                    Background = ModernTheme.B(mt.CardSubtle),
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(10, 8, 10, 8),
                    Margin = new Thickness(0, 0, 0, 6),
                    Child = box
                });
            }

            // Diagnostics + encrypted backup transfer (.pcvault)
            c3.Children.Add(mt.Hairline());
            pinFeedback = new TextBlock { FontSize = 11.5, Margin = new Thickness(0, 6, 0, 4) };
            pinFeedback.Text = ctl.Pinboard.DiagnosticsLine();
            pinFeedback.Foreground = ModernTheme.B(mt.TextMuted);
            c3.Children.Add(pinFeedback);

            if (Privacy.AdvancedSettingsMode || pb0.IsLocked)
            {
                var ioRow = new WrapPanel { Margin = new Thickness(0, 2, 0, 0) };
                var expBtn = mt.SecondaryButton("导出 .pcvault 加密备份", ExportPcVaultFlow, 30);
                expBtn.Margin = new Thickness(0, 0, 6, 6);
                ioRow.Children.Add(expBtn);
                var impBtn2 = mt.SecondaryButton("导入 .pcvault 加密备份", () =>
                {
                    ImportPcVaultFlow();
                    pageHost.Content = BuildPinboardTab();
                }, 30);
                impBtn2.Margin = new Thickness(0, 0, 6, 6);
                ioRow.Children.Add(impBtn2);
                c3.Children.Add(ioRow);
            }
            root.Children.Add(mt.CardBox(c3));

            if (Privacy.AdvancedSettingsMode)
            {
                // Card 4: 常驻库保留策略 + 安全擦除
                var c4 = new StackPanel();
                c4.Children.Add(mt.SectionHeader("常驻库保留策略"));
                string retention = (Settings.GetString("pinboard.retention") ?? PinboardRetention.Keep).Trim();
                int rIdx = retention == PinboardRetention.ClearOnLaunch ? 1 : (retention == PinboardRetention.ClearOnUpgrade ? 2 : 0);
                var rSeg = mt.SegmentedControl(new[] { "保留（默认，更新/重启不清空）", "每次启动清空本机常驻库", "版本升级后清空（高敏模式）" }, rIdx, idx =>
                {
                    Settings.SetString("pinboard.retention",
                        idx == 1 ? PinboardRetention.ClearOnLaunch : (idx == 2 ? PinboardRetention.ClearOnUpgrade : PinboardRetention.Keep));
                });
                rSeg.Margin = new Thickness(0, 2, 0, 8);
                c4.Children.Add(rSeg);
                c4.Children.Add(mt.SubText("「每次启动清空」与「版本升级后清空」只影响本机常驻库，不会删除远端设备上已同步的内容。锁定的库不会被清空。"));

                var wipeBtn = mt.DangerButton("安全擦除本机常驻库", () =>
                {
                    if (ModernTheme.ShowConfirm(this, "安全擦除本机常驻库", "确定永久擦除本机常驻库？",
                        "将删除 pinboard2.dat、旧版 pinboard.dat、全部滚动备份 (.bak1~.bak3) 与隔离文件。此操作只影响本机，不会擦除已配对的其他设备上的内容。", "永久擦除", true))
                    {
                        ctl.Pinboard.WipeLocalVault();
                        pageHost.Content = BuildPinboardTab();
                    }
                }, 30);
                wipeBtn.HorizontalAlignment = HorizontalAlignment.Left;
                wipeBtn.Margin = new Thickness(0, 6, 0, 0);
                c4.Children.Add(wipeBtn);
                root.Children.Add(mt.CardBox(c4));
            }
            else
            {
                root.Children.Add(BuildExpandAdvancedCard("高级视图包含：.pcvault 加密备份导入导出，以及常驻库保留与安全擦除策略。"));
            }
            return root;
        }

        TextBlock pinFeedback;

        void SetPinFeedback(string msg, bool error)
        {
            if (pinFeedback == null) return;
            pinFeedback.Text = msg;
            pinFeedback.Foreground = ModernTheme.B(error ? mt.Danger : mt.Success);
        }

        /// Export the vault as a password-protected .pcvault (PBKDF2-HMAC-SHA256 600k + AES-256-GCM).
        async void ExportPcVaultFlow()
        {
            string pwd, confirm;
            if (!ModernTheme.ShowInputDialog(this, "导出加密备份", "备份密码（用于解密此备份，请牢记）", "", "输入备份密码…", "确认密码", "", "再次输入…", out pwd, out confirm))
                return;
            if (!PinSyncCore.ValidVaultPassphrase(pwd)) { SetPinFeedback("备份密码至少需要 8 个字符", true); return; }
            if (pwd != confirm) { SetPinFeedback("两次输入的密码不一致", true); return; }
            var dlg = new Microsoft.Win32.SaveFileDialog
            {
                Title = "导出 .pcvault 加密备份",
                Filter = "PolaClip 加密备份 (*.pcvault)|*.pcvault",
                FileName = "polaclip-backup-" + DateTime.Now.ToString("yyyyMMdd", CultureInfo.InvariantCulture) + ".pcvault",
                DefaultExt = ".pcvault"
            };
            if (dlg.ShowDialog(this) != true) return;
            await RunVaultOperation("正在导出加密备份…", "已导出加密备份到 " + dlg.FileName, "导出失败", () =>
            {
                string error;
                return ctl.Pinboard.ExportEncrypted(dlg.FileName, pwd, out error) ? null : error;
            });
        }

        /// Import a .pcvault encrypted backup (replaces local vault contents, unlocks if locked).
        async void ImportPcVaultFlow()
        {
            var dlg = new Microsoft.Win32.OpenFileDialog
            {
                Title = "导入 .pcvault 加密备份",
                Filter = "PolaClip 加密备份 (*.pcvault)|*.pcvault|所有文件 (*.*)|*.*"
            };
            if (dlg.ShowDialog(this) != true) return;
            string pwd, unused;
            if (!ModernTheme.ShowInputDialog(this, "导入加密备份", "备份密码", "", "输入导出时设置的备份密码…", null, null, null, out pwd, out unused))
                return;
            await RunVaultOperation("正在读取加密备份…", "已从加密备份恢复常驻库", "导入失败", () =>
            {
                string error;
                return ctl.Pinboard.ImportEncryptedFile(dlg.FileName, pwd, out error) ? null : error;
            });
        }

        async System.Threading.Tasks.Task RunVaultOperation(string progress, string success, string failure, Func<string> work)
        {
            IsEnabled = false;
            SetPinFeedback(progress, false);
            try
            {
                string error = await PinboardStore.RunVaultWork(work).ConfigureAwait(false);
                Dispatcher.Invoke(new Action(() => SetPinFeedback(error == null ? success : failure + "：" + error, error != null)));
            }
            catch (Exception ex)
            {
                Dispatcher.Invoke(new Action(() => SetPinFeedback(failure + "：" + ex.Message, true)));
            }
            finally { Dispatcher.Invoke(new Action(() => IsEnabled = true)); }
        }
    }
}
