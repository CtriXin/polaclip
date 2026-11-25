using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace PolaClip
{
    /// Modern Win11 x Dieter Rams Settings Center with frameless 4-tab segmented icon navigation:
    /// 0: 通用与暗盒 | 1: 触发区域 | 2: 跨设备同步 | 3: 常驻与隐私
    /// Zero Win98 controls, auto dark/light + DWM rounded chrome + WDA_EXCLUDEFROMCAPTURE.
    sealed class SettingsWindow : Window
    {
        static SettingsWindow current;

        readonly Controller ctl;
        readonly CrossSync sync = CrossSync.Instance;
        readonly ModernTheme mt = ModernTheme.Current();
        EdgeConfig cfg;
        bool loading;
        int activeTab;

        // Top nav & content host
        readonly List<Border> navButtons = new List<Border>();
        readonly List<TextBlock> navLabels = new List<TextBlock>();
        readonly ContentControl pageHost = new ContentControl();

        // Sync tab live bindings
        CheckBox syncEnableToggle;
        Ellipse statusDot;
        TextBlock statusLabel;
        TextBlock transportBadgeText;
        Border transportBadge;
        WrapPanel devicesPanel;
        TextBlock feedbackLabel;
        TextBlock maskedPairingText;
        TextBlock maskedPinText;
        Button revealPairBtn;
        TextBox pairBox;
        TextBox hubBox;
        PasswordBox tokenBox;
        TextBox deviceBox;
        CheckBox hostModeToggle;
        StackPanel hostPinRow;
        bool pairingRevealed;
        DispatcherTimer revealTimer;

        public static void ShowSingleton(Controller ctl, int tab)
        {
            if (current != null)
            {
                if (current.WindowState == WindowState.Minimized) current.WindowState = WindowState.Normal;
                current.SwitchTab(tab);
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

        SettingsWindow(Controller ctl, int tab)
        {
            this.ctl = ctl;
            cfg = EdgeConfig.Load();

            Title = "PolaClip 设置";
            Width = 568;
            Height = 670;
            MinWidth = 540;
            MinHeight = 560;
            ResizeMode = ResizeMode.CanResize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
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
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var navBar = BuildTopNavBar();
            Grid.SetRow(navBar, 0);
            root.Children.Add(navBar);

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Padding = new Thickness(20, 12, 20, 20),
                Content = pageHost
            };
            Grid.SetRow(scroll, 1);
            root.Children.Add(scroll);
            var glassHost = new Border { Child = root };
            Content = glassHost;

            SourceInitialized += delegate
            {
                ModernTheme.ApplyGlassBackdrop(this, glassHost, mt.Dark);
            };
            Loaded += delegate { SwitchTab(tab); };
            Closed += delegate
            {
                ctl.SetAdjustMode(false);
                sync.Changed -= OnSyncChanged;
                if (revealTimer != null) revealTimer.Stop();
            };
            sync.Changed += OnSyncChanged;
        }

        // ------------------------------------------------------------------ Top Frameless Segmented Icon Nav

        Border BuildTopNavBar()
        {
            var outer = new Border
            {
                Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x88, 0x20, 0x23, 0x2B) : Color.FromArgb(0xB8, 0xFF, 0xFF, 0xFF)),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(0, 0, 0, 1),
                Padding = new Thickness(18, 12, 18, 12)
            };

            var strip = new Border
            {
                Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x99, 0x16, 0x18, 0x1D) : Color.FromArgb(0xB0, 0xEB, 0xEE, 0xF3)),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(3),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(1)
            };

            var grid = new Grid();
            string[] icons = new[] { "◫", "⌖", "⇄", "🛡" };
            string[] titles = new[] { "通用与暗盒", "触发区域", "跨设备同步", "常驻与隐私" };

            for (int i = 0; i < titles.Length; i++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                int idx = i;
                var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                var ic = new TextBlock { Text = icons[i], FontSize = 13, Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center };
                var lb = new TextBlock { Text = titles[i], FontFamily = ModernTheme.UiFont, FontSize = 12.2, VerticalAlignment = VerticalAlignment.Center };
                row.Children.Add(ic);
                row.Children.Add(lb);

                var btn = new Border
                {
                    CornerRadius = new CornerRadius(7.5),
                    Padding = new Thickness(8, 7, 8, 7),
                    BorderThickness = new Thickness(1),
                    Cursor = Cursors.Hand,
                    Child = row
                };
                btn.MouseLeftButtonUp += delegate { SwitchTab(idx); };
                Grid.SetColumn(btn, i);
                grid.Children.Add(btn);
                navButtons.Add(btn);
                navLabels.Add(lb);
            }

            strip.Child = grid;
            outer.Child = strip;
            return outer;
        }

        void SwitchTab(int tab)
        {
            activeTab = Math.Max(0, Math.Min(3, tab));
            for (int i = 0; i < navButtons.Count; i++)
            {
                bool on = i == activeTab;
                navButtons[i].Background = on ? ModernTheme.B(mt.Brand) : Brushes.Transparent;
                navButtons[i].BorderBrush = on ? ModernTheme.B(mt.Brand) : Brushes.Transparent;
                navLabels[i].Foreground = on ? Brushes.White : ModernTheme.B(mt.TextSecondary);
                navLabels[i].FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium;
                var sp = navButtons[i].Child as StackPanel;
                if (sp != null && sp.Children.Count > 0 && sp.Children[0] is TextBlock)
                    ((TextBlock)sp.Children[0]).Foreground = on ? Brushes.White : ModernTheme.B(mt.TextSecondary);
            }

            ctl.SetAdjustMode(activeTab == 1);

            switch (activeTab)
            {
                case 0: pageHost.Content = BuildGeneralTab(); break;
                case 1: pageHost.Content = BuildTriggerTab(); break;
                case 2: pageHost.Content = BuildSyncTab(); RefreshSyncFromModel(); break;
                case 3: pageHost.Content = BuildPinboardPrivacyTab(); break;
            }
        }

        // ------------------------------------------------------------------ Tab 0: 通用与暗盒

        UIElement BuildGeneralTab()
        {
            var root = new StackPanel();

            // Card 1: Tray appearance & copy behavior
            var c1 = new StackPanel();
            c1.Children.Add(mt.SectionHeader("拍立得暗盒外观与复制"));
            c1.Children.Add(mt.SubText("卡片尺寸与默认复制行为（右键任意文字卡片随时可切换原文 / 去 Markdown 复制）。"));

            c1.Children.Add(new TextBlock { Text = "暗盒卡片尺寸", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 6) });
            int szIdx = cfg.CardSize == TrayCardSize.Small ? 0 : (cfg.CardSize == TrayCardSize.Large ? 2 : 1);
            var sizeSeg = mt.SegmentedControl(new[] { "小 · 紧凑", "中 · 推荐", "大 · 舒展" }, szIdx, idx =>
            {
                cfg.CardSize = idx == 0 ? TrayCardSize.Small : (idx == 2 ? TrayCardSize.Large : TrayCardSize.Medium);
                CommitTrigger();
            });
            sizeSeg.Margin = new Thickness(0, 0, 0, 12);
            c1.Children.Add(sizeSeg);

            CheckBox tMd, tNonClob, tOtp, tSound;
            c1.Children.Add(mt.ToggleRow("点击卡片默认去 Markdown 标记复制", "自动去除 **粗体**、# 标题、代码块围栏与链接语法，粘贴到微信/飞书更干净", Privacy.StripMarkdownByDefault, v => Privacy.StripMarkdownByDefault = v, out tMd));
            c1.Children.Add(mt.Hairline());
            c1.Children.Add(mt.ToggleRow("远端内容仅进暗盒，不覆盖本机剪贴板", "推荐开启：防止多台设备互相冲掉正在使用的剪贴板内容", Settings.Get("sync.nonClobber", true), v => Settings.Set("sync.nonClobber", v), out tNonClob));
            c1.Children.Add(mt.Hairline());
            c1.Children.Add(mt.ToggleRow("验证码自动写入剪贴板并 60 秒后焚毁", "附带 Windows 隐私排除标记，不写入 Win+V 历史与云剪贴板", Settings.Get("otp.autoCopy", true), v => Settings.Set("otp.autoCopy", v), out tOtp));
            c1.Children.Add(mt.Hairline());
            c1.Children.Add(mt.ToggleRow("胶片音效（显影轻响 / 滑出声）", "在完全静音模式下会自动关闭", Settings.Get("sound", true), v => Settings.Set("sound", v), out tSound));
            root.Children.Add(mt.CardBox(c1));

            // Card 2: System startup & shortcuts
            var c2 = new StackPanel();
            c2.Children.Add(mt.SectionHeader("系统集成与快捷键"));
            CheckBox tLogin;
            c2.Children.Add(mt.ToggleRow("开机自动启动 PolaClip", "仅当前用户生效，无需管理员权限", Settings.OpensAtLogin, v => { try { Settings.OpensAtLogin = v; } catch (Exception) { } }, out tLogin));
            c2.Children.Add(mt.Hairline());

            var actionRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 8) };
            var openBtn = mt.PrimaryButton("立即呼出暗盒", () => ctl.OpenDrawerDemo(), 34);
            openBtn.Margin = new Thickness(0, 0, 10, 0);
            actionRow.Children.Add(openBtn);
            actionRow.Children.Add(mt.SecondaryButton("打开数据目录", () =>
            {
                try { System.IO.Directory.CreateDirectory(Settings.Dir); Process.Start("explorer.exe", Settings.Dir); }
                catch (Exception) { }
            }, 34));
            c2.Children.Add(actionRow);

            c2.Children.Add(mt.SubText("全局快捷键：Ctrl + Alt + P 随时呼出 / 收起暗盒；Esc 立即收起。\n配置与加密常驻库位置：%APPDATA%\\PolaClip。", new Thickness(0, 4, 0, 0)));
            root.Children.Add(mt.CardBox(c2));
            return root;
        }

        // ------------------------------------------------------------------ Tab 1: 触发区域

        UIElement BuildTriggerTab()
        {
            var root = new StackPanel();

            var c1 = new StackPanel();
            c1.Children.Add(mt.SectionHeader("暗盒停靠与触发位置"));
            c1.Children.Add(mt.SubText("调节本页参数时，屏幕边缘会同步亮起蓝色光带与虚线命中区，所见即所得。"));

            CheckBox tEnable;
            c1.Children.Add(mt.ToggleRow("启用屏幕边缘触发条", "关闭后仍可通过 Ctrl+Alt+P 或系统托盘图标呼出暗盒", Settings.Get("edge.enabled", true), v =>
            {
                Settings.Set("edge.enabled", v);
                ctl.ApplyEdgeConfig(EdgeConfig.Load());
            }, out tEnable));
            c1.Children.Add(mt.Hairline());

            int pIdx = cfg.Placement == PlacementMode.Top ? 0 : (cfg.Placement == PlacementMode.Left ? 1 : (cfg.Placement == PlacementMode.Right ? 2 : 3));
            var placeSeg = mt.SegmentedControl(new[] { "顶部正中（推荐）", "左侧", "右侧", "双侧" }, pIdx, idx =>
            {
                cfg.Placement = idx == 0 ? PlacementMode.Top : (idx == 1 ? PlacementMode.Left : (idx == 2 ? PlacementMode.Right : PlacementMode.Both));
                CommitTrigger();
                pageHost.Content = BuildTriggerTab();
            });
            placeSeg.Margin = new Thickness(0, 2, 0, 12);
            c1.Children.Add(placeSeg);

            // Dwell duration slider (50ms - 600ms, default 0.16 s) + quick presets
            Slider dwellSlider;
            TextBlock dwellBadge;
            c1.Children.Add(mt.SliderRow("悬停停留时长", 50, 600, cfg.DwellMs, 10,
                v => (v / 1000.0).ToString("0.00", CultureInfo.InvariantCulture) + " s",
                v => { if (!loading) { cfg.DwellMs = v; CommitTrigger(); } }, out dwellSlider, out dwellBadge));

            var presetRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 8) };
            Action<string, double> addPreset = (label, ms) =>
            {
                var b = mt.SecondaryButton(label, () => { dwellSlider.Value = ms; }, 26);
                b.FontSize = 11;
                b.Padding = new Thickness(10, 0, 10, 0);
                b.Margin = new Thickness(0, 0, 6, 0);
                presetRow.Children.Add(b);
            };
            addPreset("极速 0.08 s", 80);
            addPreset("跟手 0.16 s", 160);
            addPreset("稳妥 0.35 s", 350);
            c1.Children.Add(presetRow);
            root.Children.Add(mt.CardBox(c1));

            // Card 2: Placement-specific geometry sliders
            var c2 = new StackPanel();
            Slider s1, s2, s3, s4;
            TextBlock b1, b2, b3, b4;
            if (cfg.Placement == PlacementMode.Top)
            {
                c2.Children.Add(mt.SectionHeader("顶边居中触发条几何"));
                c2.Children.Add(mt.SubText("鼠标移到屏幕最顶边居中热区并停顿片刻，60fps 蓝色进度光带充满即滑出横向拍立得暗盒。"));
                c2.Children.Add(mt.SliderRow("热区宽度（% 屏宽）", 15, 60, cfg.TopWidthPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}%", v),
                    v => { if (!loading) { cfg.TopWidthPct = v; CommitTrigger(); } }, out s1, out b1));
                c2.Children.Add(mt.SliderRow("水平中心位置（% 屏宽）", 25, 75, cfg.TopCenterPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}%", v),
                    v => { if (!loading) { cfg.TopCenterPct = v; CommitTrigger(); } }, out s2, out b2));
                c2.Children.Add(mt.SliderRow("顶边命中深度", 4, 18, cfg.TopHitHeightDip, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                    v => { if (!loading) { cfg.TopHitHeightDip = v; CommitTrigger(); } }, out s3, out b3));
            }
            else
            {
                c2.Children.Add(mt.SectionHeader("侧边触发条几何与手势"));
                int smIdx = cfg.SideMode == SideTriggerMode.Hover ? 0 : 1;
                var smSeg = mt.SegmentedControl(new[] { "贴边悬停触发", "拉链下拉触发" }, smIdx, idx =>
                {
                    cfg.SideMode = idx == 0 ? SideTriggerMode.Hover : SideTriggerMode.Zipper;
                    CommitTrigger();
                    pageHost.Content = BuildTriggerTab();
                });
                smSeg.Margin = new Thickness(0, 2, 0, 10);
                c2.Children.Add(smSeg);

                c2.Children.Add(mt.SliderRow("垂直位置（% 屏高）", 10, 90, cfg.CenterPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}%", v),
                    v => { if (!loading) { cfg.CenterPct = v; CommitTrigger(); } }, out s1, out b1));
                c2.Children.Add(mt.SliderRow("触发条长度（% 屏高）", 10, 100, cfg.LengthPct, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0}%", v),
                    v => { if (!loading) { cfg.LengthPct = v; CommitTrigger(); } }, out s2, out b2));
                c2.Children.Add(mt.SliderRow("有效命中宽度", 6, 40, cfg.HitWidthDip, 1,
                    v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                    v => { if (!loading) { cfg.HitWidthDip = v; CommitTrigger(); } }, out s3, out b3));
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

            var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 0) };
            var testBtn = mt.PrimaryButton("试呼出暗盒", () => ctl.OpenDrawerDemo(), 32);
            testBtn.Margin = new Thickness(0, 0, 8, 0);
            btnRow.Children.Add(testBtn);
            btnRow.Children.Add(mt.SecondaryButton("恢复默认几何", () =>
            {
                cfg.ResetDefaults();
                CommitTrigger();
                pageHost.Content = BuildTriggerTab();
            }, 32));
            c2.Children.Add(btnRow);
            root.Children.Add(mt.CardBox(c2));
            return root;
        }

        void CommitTrigger()
        {
            cfg.Save();
            ctl.ApplyEdgeConfig(cfg);
        }

        // ------------------------------------------------------------------ Tab 2: 跨设备同步 (Sydney E2EE + LAN Direct)

        UIElement BuildSyncTab()
        {
            var root = new StackPanel();
            pairingRevealed = false;

            // Card 1: Status + E2EE 1-click room creation
            var c1 = new StackPanel();
            var topHeader = new Grid { Margin = new Thickness(0, 0, 0, 8) };
            topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var stLeft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            stLeft.Children.Add(new TextBlock { Text = "跨设备加密同步", FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center });
            statusDot = new Ellipse { Width = 8, Height = 8, Fill = Brushes.Gray, Margin = new Thickness(10, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center };
            statusLabel = new TextBlock { FontSize = 11.8, Foreground = ModernTheme.B(mt.TextSecondary), VerticalAlignment = VerticalAlignment.Center };
            stLeft.Children.Add(statusDot);
            stLeft.Children.Add(statusLabel);
            topHeader.Children.Add(stLeft);

            syncEnableToggle = mt.ToggleSwitch(sync.Enabled, v => { if (!loading) { sync.Enabled = v; RefreshStatus(); } });
            Grid.SetColumn(syncEnableToggle, 1);
            topHeader.Children.Add(syncEnableToggle);
            c1.Children.Add(topHeader);

            transportBadgeText = new TextBlock { FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Success) };
            transportBadge = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x28, 0x2B, 0xB6, 0x73) : Color.FromArgb(0x1E, 0x22, 0xA0, 0x62)),
                Padding = new Thickness(9, 3, 9, 3),
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 0, 0, 8),
                Visibility = Visibility.Collapsed,
                Child = transportBadgeText
            };
            c1.Children.Add(transportBadge);

            // E2EE one-click room creation + import
            var e2eeActions = new WrapPanel { Margin = new Thickness(0, 2, 0, 8) };
            var createBtn = mt.PrimaryButton("一键创建 E2EE 云同步房间", () =>
            {
                if (!string.IsNullOrEmpty(sync.Token))
                {
                    if (!ModernTheme.ShowConfirm(this, "创建新 E2EE 房间", "将替换现有同步配对配置",
                        "目标中继服务器：\n" + E2eeRoomConfig.DefaultRelayBase + "\n\n🔒 全程 HTTPS + 本地 AES-256-GCM 端到端加密（密钥仅存本机 DPAPI）。\n创建新房间后，需将新邀请码粘贴到其他设备完成配对。",
                        "创建并启用", false))
                        return;
                }
                sync.CreateE2eeRoom(E2eeRoomConfig.DefaultRelayBase);
                RefreshSyncFromModel();
                SetFeedback("已创建 E2EE 加密房间！点下方「复制邀请码」粘贴到 Mac / 手机即可互通。", false);
            }, 34);
            createBtn.Margin = new Thickness(0, 0, 8, 6);
            e2eeActions.Children.Add(createBtn);

            var importClipBtn = mt.SecondaryButton("从剪贴板导入配对码", () =>
            {
                string clip = "";
                try { clip = Clipboard.ContainsText() ? Clipboard.GetText() : ""; }
                catch (Exception) { SetFeedback("读取剪贴板失败，请把配对码粘贴到下方输入框。", true); return; }
                ConfirmAndImport(clip, "剪贴板中没有有效的配对码（支持 polaclip://e2ee?... 或 polaclip://pair?...）");
            }, 34);
            importClipBtn.Margin = new Thickness(0, 0, 8, 6);
            e2eeActions.Children.Add(importClipBtn);
            c1.Children.Add(e2eeActions);

            // Manual paste box
            var pasteRow = new Grid { Margin = new Thickness(0, 2, 0, 10) };
            pasteRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pasteRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var pairInputBorder = mt.RoundedInput(out pairBox, "粘贴 polaclip://e2ee?... 或 polaclip://pair?... 配对链接", 34, true);
            pairInputBorder.Margin = new Thickness(0, 0, 8, 0);
            pasteRow.Children.Add(pairInputBorder);
            var pasteBtn = mt.SecondaryButton("导入", () => ConfirmAndImport(pairBox.Text, "输入框中没有有效的配对码"), 34);
            Grid.SetColumn(pasteBtn, 1);
            pasteRow.Children.Add(pasteBtn);
            c1.Children.Add(pasteRow);

            // Masked pairing info area (Falbe #5: masked by default, timed 30s reveal, Falbe #2: concealed copy + 60s burn)
            var secretBox = new StackPanel();
            var secretHeader = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            secretHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            secretHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            secretHeader.Children.Add(new TextBlock
            {
                Text = "当前配对邀请码（默认遮挡防旁窥）", FontSize = 11.5, FontWeight = FontWeights.Medium,
                Foreground = ModernTheme.B(mt.TextSecondary), VerticalAlignment = VerticalAlignment.Center
            });
            var secBtns = new StackPanel { Orientation = Orientation.Horizontal };
            revealPairBtn = mt.SecondaryButton("显示（30秒）", ToggleRevealPairing, 26);
            revealPairBtn.FontSize = 11;
            revealPairBtn.Margin = new Thickness(0, 0, 6, 0);
            var copyInviteBtn = mt.SecondaryButton("安全复制邀请码", CopyPairingSecure, 26);
            copyInviteBtn.FontSize = 11;
            secBtns.Children.Add(revealPairBtn);
            secBtns.Children.Add(copyInviteBtn);
            Grid.SetColumn(secBtns, 1);
            secretHeader.Children.Add(secBtns);
            secretBox.Children.Add(secretHeader);

            maskedPairingText = new TextBlock
            {
                FontFamily = ModernTheme.MonoFont, FontSize = 11.5, Foreground = ModernTheme.B(mt.TextPrimary),
                TextWrapping = TextWrapping.Wrap
            };
            secretBox.Children.Add(maskedPairingText);

            // Host 6-digit PIN row (masked by default too — Falbe #5)
            hostPinRow = new StackPanel { Margin = new Thickness(0, 8, 0, 0), Visibility = Visibility.Collapsed };
            var pinGrid = new Grid();
            pinGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pinGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            maskedPinText = new TextBlock { FontFamily = ModernTheme.MonoFont, FontSize = 14, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(mt.Brand), VerticalAlignment = VerticalAlignment.Center };
            pinGrid.Children.Add(maskedPinText);
            var pinBtns = new StackPanel { Orientation = Orientation.Horizontal };
            var copyPinBtn = mt.SecondaryButton("复制 PIN", CopyPinSecure, 26);
            copyPinBtn.FontSize = 11;
            copyPinBtn.Margin = new Thickness(0, 0, 6, 0);
            var rotPinBtn = mt.SecondaryButton("刷新", () => { sync.RotatePairPin(); RefreshStatus(); }, 26);
            rotPinBtn.FontSize = 11;
            pinBtns.Children.Add(copyPinBtn);
            pinBtns.Children.Add(rotPinBtn);
            Grid.SetColumn(pinBtns, 1);
            pinGrid.Children.Add(pinBtns);
            hostPinRow.Children.Add(pinGrid);
            secretBox.Children.Add(hostPinRow);

            c1.Children.Add(new Border
            {
                Background = ModernTheme.B(mt.CardSubtle),
                BorderBrush = ModernTheme.B(mt.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(12, 10, 12, 10),
                Margin = new Thickness(0, 0, 0, 10),
                Child = secretBox
            });

            // Online devices list + Kick buttons
            c1.Children.Add(new TextBlock { Text = "在线设备", FontSize = 11.5, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 4) });
            devicesPanel = new WrapPanel { Margin = new Thickness(0, 0, 0, 6) };
            c1.Children.Add(devicesPanel);

            feedbackLabel = new TextBlock { FontSize = 11.8, Foreground = ModernTheme.B(mt.Success), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 8) };
            c1.Children.Add(feedbackLabel);

            var bottomRow = new StackPanel { Orientation = Orientation.Horizontal };
            var leaveBtn = mt.DangerButton("退出同步并清除配对", ConfirmLeave, 32);
            leaveBtn.Margin = new Thickness(0, 0, 8, 0);
            bottomRow.Children.Add(leaveBtn);
            bottomRow.Children.Add(mt.SecondaryButton("安装 Tailscale ↗", () => { try { Process.Start("https://tailscale.com/download"); } catch (Exception) { } }, 32));
            c1.Children.Add(bottomRow);
            root.Children.Add(mt.CardBox(c1));

            // Card 2: Mandatory Privacy & Blind Relay Disclaimer
            var disc = new StackPanel();
            disc.Children.Add(new TextBlock { Text = "🔒 端到端加密与盲中继声明", FontSize = 12.2, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary), Margin = new Thickness(0, 0, 0, 4) });
            disc.Children.Add(new TextBlock
            {
                Text = "公共中继服务器（polaclip.evilsngx.ccwu.cc）仅做加密密文转发，不存储、不解密、不拦截任何数据；端到端加密密钥仅保存在你的设备本地，同局域网设备自动优先直连。",
                FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, LineHeight = 18
            });
            root.Children.Add(mt.CardBox(disc, new Thickness(14, 12, 14, 12)));

            // Card 3: Advanced / Local Host Mode
            var advContent = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
            advContent.Children.Add(mt.ToggleRow("本机作局域网主机（免服务器模式）", "适合纯内网或 Tailscale 直连；开启后将切换为局域网主机模式", sync.HostMode, v =>
            {
                if (!loading) { sync.HostMode = v; RefreshSyncFromModel(); }
            }, out hostModeToggle));
            advContent.Children.Add(mt.Hairline());

            advContent.Children.Add(new TextBlock { Text = "自定义 Hub 地址（仅直连客户端模式生效）", FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 0, 0, 4) });
            var hubIn = mt.RoundedInput(out hubBox, "例如 http://192.168.1.5:8766", 32, true);
            hubIn.Margin = new Thickness(0, 0, 0, 8);
            advContent.Children.Add(hubIn);

            advContent.Children.Add(new TextBlock { Text = "访问 Token", FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 0, 0, 4) });
            var tokIn = mt.RoundedPasswordInput(out tokenBox, "输入访问 Token", 32);
            tokIn.Margin = new Thickness(0, 0, 0, 8);
            advContent.Children.Add(tokIn);

            advContent.Children.Add(new TextBlock { Text = "本机设备名", FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 0, 0, 4) });
            var devIn = mt.RoundedInput(out deviceBox, Environment.MachineName.ToLowerInvariant(), 32);
            devIn.Margin = new Thickness(0, 0, 0, 10);
            advContent.Children.Add(devIn);

            advContent.Children.Add(mt.SecondaryButton("保存并重连", () =>
            {
                // Falbe audit #6: Host mode save NEVER overwrites HubURL
                if (!sync.HostMode && !sync.IsE2eeMode) sync.HubURL = hubBox.Text;
                if (!string.IsNullOrWhiteSpace(tokenBox.Password)) sync.Token = tokenBox.Password;
                sync.DeviceName = deviceBox.Text;
                sync.Restart();
                SetFeedback("已保存连接设置并重连。", false);
                RefreshStatus();
            }, 32));

            var exp = new Expander
            {
                Header = new TextBlock { Text = "高级：局域网主机 / 自建 Hub 设置", FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ModernTheme.B(mt.TextPrimary) },
                IsExpanded = false,
                Content = advContent
            };
            root.Children.Add(mt.CardBox(exp));
            return root;
        }

        /// Falbe audit #1: EVERY pairing import MUST display full target URL, HTTP warning, and replacement notice.
        void ConfirmAndImport(string rawText, string failMessage)
        {
            var info = SyncProtocol.ParsePairing(rawText);
            if (info == null) { SetFeedback(failMessage, true); return; }

            string securityNote = info.IsE2ee
                ? "🔒 端到端加密房间（AES-256-GCM）\n中继仅转发密文，密钥仅保留在本机 DPAPI 中。"
                : (info.IsPlainHttp
                    ? "⚠️ 明文 HTTP 连接（未启用 TLS）\n仅建议在受信任局域网或 Tailscale 加密隧道中使用。"
                    : "🔒 HTTPS 加密连接");

            string detail = "目标地址：\n" + info.DisplayEndpoint + "\n\n" + securityNote + "\n\n注意：确认导入后，将替换本机现有的同步配对配置。";
            if (!ModernTheme.ShowConfirm(this, "确认导入配对码", "是否替换现有配对并连接到该同步地址？", detail, "确认导入并连接", info.IsPlainHttp))
                return;

            if (sync.ApplyPairing(info))
            {
                if (pairBox != null) pairBox.Text = "";
                RefreshSyncFromModel();
                SetFeedback(info.IsE2ee ? "已导入 E2EE 房间并开始连接。" : "已导入配对并开始连接。", false);
            }
            else SetFeedback(failMessage, true);
        }

        void ToggleRevealPairing()
        {
            pairingRevealed = !pairingRevealed;
            if (revealTimer != null) revealTimer.Stop();
            if (pairingRevealed)
            {
                revealTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
                revealTimer.Tick += delegate
                {
                    revealTimer.Stop();
                    pairingRevealed = false;
                    RefreshStatus();
                };
                revealTimer.Start();
            }
            RefreshStatus();
        }

        /// Falbe audit #2: concealed clipboard write (3 Windows exclusion formats) + 60s auto-clear.
        void CopyPairingSecure()
        {
            string code = sync.PairingCode;
            if (string.IsNullOrEmpty(code)) { SetFeedback("当前尚未创建房间或配置同步。", true); return; }
            if (SecureClipboard.WriteText(code, true, 60))
                SetFeedback("已安全复制配对邀请码（已屏蔽 Win+V 与云历史，60 秒后自动清空）。", false);
            else
                SetFeedback("写入剪贴板失败。", true);
        }

        void CopyPinSecure()
        {
            string pin = sync.PairPin;
            if (string.IsNullOrEmpty(pin)) { SetFeedback("请先开启本机主机模式。", true); return; }
            if (SecureClipboard.WriteText(pin, true, 60))
                SetFeedback("已安全复制 6 位配对 PIN（60 秒后自动清空）。", false);
            else
                SetFeedback("写入剪贴板失败。", true);
        }

        void ConfirmLeave()
        {
            if (!ModernTheme.ShowConfirm(this, "退出同步并清除配对", "确定退出同步并清除本机配对信息？",
                "将停止同步，并清除本机保存的房间/Hub 地址、访问 Token、端到端加密密钥与在线设备列表。\n之后需要重新创建房间或导入配对码才能再次同步。",
                "退出并清除", true))
                return;
            sync.LeaveSyncGroup();
            RefreshSyncFromModel();
            SetFeedback(SyncProtocol.LeftStatus, false);
        }

        void ConfirmKick(RemoteDevice dev)
        {
            if (!ModernTheme.ShowConfirm(this, "断开远端设备", "确定断开「" + dev.Name + "」？",
                "该设备会立即收到撤销通知并停止自动重连，需重新配对才能再次加入。",
                "断开设备", true))
                return;
            SetFeedback("正在断开 " + dev.Name + "…", false);
            sync.KickDevice(dev.Key, ok => Dispatcher.BeginInvoke(new Action(() =>
                SetFeedback(ok ? "已断开 " + dev.Name : dev.Name + " 已不在线，或主机不支持断开", !ok))));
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
            loading = true;
            syncEnableToggle.IsChecked = sync.Enabled;
            if (hostModeToggle != null) hostModeToggle.IsChecked = sync.HostMode;
            if (hubBox != null)
            {
                hubBox.Text = sync.HostMode ? sync.ShareableHubURL : sync.HubURL;
                hubBox.IsEnabled = !sync.HostMode && !sync.IsE2eeMode;
            }
            if (tokenBox != null) tokenBox.Password = sync.Token;
            if (deviceBox != null) deviceBox.Text = sync.DeviceName;
            loading = false;
            RefreshStatus();
        }

        void RefreshStatus()
        {
            if (statusLabel == null) return;
            statusLabel.Text = sync.StatusSummary;
            switch (sync.State)
            {
                case SyncState.Connected: statusDot.Fill = ModernTheme.B(mt.Success); break;
                case SyncState.Connecting: statusDot.Fill = ModernTheme.B(mt.Warning); break;
                case SyncState.Error: statusDot.Fill = ModernTheme.B(mt.Danger); break;
                default: statusDot.Fill = ModernTheme.B(mt.TextMuted); break;
            }

            string tr = sync.TransportLabel;
            if (!string.IsNullOrEmpty(tr))
            {
                transportBadgeText.Text = tr;
                transportBadge.Visibility = Visibility.Visible;
            }
            else transportBadge.Visibility = Visibility.Collapsed;

            // Masked pairing string (Falbe #5)
            string code = sync.PairingCode;
            if (revealPairBtn != null) revealPairBtn.Content = pairingRevealed ? "隐藏" : "显示（30秒）";
            if (string.IsNullOrEmpty(code))
                maskedPairingText.Text = "尚未配对：点上方「一键创建 E2EE 云同步房间」或导入配对码。";
            else if (pairingRevealed)
                maskedPairingText.Text = code;
            else
                maskedPairingText.Text = sync.IsE2eeMode
                    ? "polaclip://e2ee?room=" + MaskMid(sync.E2eeRoomId) + "&auth=••••••••&key=••••••••"
                    : "polaclip://pair?hub=" + sync.ShareableHubURL + "&token=••••••••";

            // Masked 6-digit PIN when Host mode is on
            if (hostPinRow != null)
            {
                string pin = sync.PairPin;
                hostPinRow.Visibility = sync.HostMode && !string.IsNullOrEmpty(pin) ? Visibility.Visible : Visibility.Collapsed;
                if (maskedPinText != null && pin.Length == 6)
                    maskedPinText.Text = "局域网 6 位配对 PIN： " + (pairingRevealed ? (pin.Substring(0, 3) + " " + pin.Substring(3)) : "••• •••");
            }

            // Online devices
            devicesPanel.Children.Clear();
            if (sync.OnlineDevices.Count == 0)
            {
                devicesPanel.Children.Add(new TextBlock { Text = "暂无在线设备", FontSize = 11.5, Foreground = ModernTheme.B(mt.TextMuted) });
                return;
            }
            foreach (var dev in sync.OnlineDevices)
            {
                var item = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                bool isSelf = !SyncProtocol.CanKick(dev, sync.DeviceId, sync.DeviceName);
                string lanTag = !string.IsNullOrEmpty(dev.LanUrl) && !isSelf ? " ⚡" : "";
                item.Children.Add(new TextBlock
                {
                    Text = DeviceStyle.Glyph(dev.Platform, dev.Name) + " " + dev.Name + (isSelf ? "（本机）" : lanTag),
                    FontSize = 11.8, Foreground = ModernTheme.B(mt.TextPrimary), VerticalAlignment = VerticalAlignment.Center
                });
                if (!isSelf)
                {
                    var captured = dev;
                    var kick = mt.DangerButton("断开", () => ConfirmKick(captured), 22);
                    kick.FontSize = 10.5;
                    kick.MinWidth = 44;
                    kick.Padding = new Thickness(8, 0, 8, 0);
                    kick.Margin = new Thickness(8, 0, 0, 0);
                    item.Children.Add(kick);
                }
                devicesPanel.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ModernTheme.B(mt.CardSubtle),
                    BorderBrush = ModernTheme.B(mt.Border),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(10, 4, 10, 4),
                    Margin = new Thickness(0, 0, 6, 6),
                    Child = item
                });
            }
        }

        static string MaskMid(string s)
        {
            if (string.IsNullOrEmpty(s) || s.Length < 8) return "••••••••";
            return s.Substring(0, 4) + "••••" + s.Substring(s.Length - 4);
        }

        // ------------------------------------------------------------------ Tab 3: 常驻与隐私

        UIElement BuildPinboardPrivacyTab()
        {
            var root = new StackPanel();

            // Card 1: Restrained Top-Edge Breathing Glow
            var c1 = new StackPanel();
            c1.Children.Add(mt.SectionHeader("防投屏提醒与顶边微光呼吸"));
            c1.Children.Add(mt.SubText("暗盒默认不自动弹出。需要会议共享屏幕或录屏时，可在下方或托盘菜单一键开启「防投屏隐藏窗口（WDA_EXCLUDEFROMCAPTURE）」（默认关闭以兼容 UU 远程等远控软件）。"));

            int fbIdx = Privacy.Mode == SyncFeedbackMode.BreathOnly ? 0 : (Privacy.Mode == SyncFeedbackMode.Capsule ? 1 : 2);
            var fbSeg = mt.SegmentedControl(new[] { "顶边微光呼吸（默认）", "微光 + 脱敏胶囊", "完全静音" }, fbIdx, idx =>
            {
                Privacy.Mode = idx == 0 ? SyncFeedbackMode.BreathOnly : (idx == 1 ? SyncFeedbackMode.Capsule : SyncFeedbackMode.Silent);
            });
            fbSeg.Margin = new Thickness(0, 2, 0, 12);
            c1.Children.Add(fbSeg);

            CheckBox gText, gImg, gRem;
            c1.Children.Add(mt.ToggleRow("本机复制文字时轻闪", "默认关闭，保持日常写作打字零打扰", Privacy.GlowOnLocalText, v => Privacy.GlowOnLocalText = v, out gText));
            c1.Children.Add(mt.Hairline());
            c1.Children.Add(mt.ToggleRow("本机截图 / 复制图片时轻闪", "默认开启：屏幕顶边正中轻柔呼吸 0.55 秒暖朱红细光带", Privacy.GlowOnLocalImage, v => Privacy.GlowOnLocalImage = v, out gImg));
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
            c1.Children.Add(mt.SliderRow("顶边微光条长度", 80, 360, cfg.GlowBarWidthDip, 4,
                v => string.Format(CultureInfo.InvariantCulture, "{0:0} pt", v),
                v => { cfg.GlowBarWidthDip = v; cfg.Save(); }, out glowWidthSlider, out glowWidthBadge));

            var previewGlow = mt.SecondaryButton("预览顶边微光呼吸", () => ctl.PreviewTopGlow(), 30);
            previewGlow.HorizontalAlignment = HorizontalAlignment.Left;
            previewGlow.Margin = new Thickness(0, 4, 0, 0);
            c1.Children.Add(previewGlow);
            root.Children.Add(mt.CardBox(c1));

            // Card 2: Security & Privacy Guards (Falbe audit defaults)
            var c2 = new StackPanel();
            c2.Children.Add(mt.SectionHeader("隐私与同步边界"));
            CheckBox tCapture, tSec, tShot, tOtpPlain;
            c2.Children.Add(mt.ToggleRow("防投屏 / 防录屏隐藏窗口（WDA_EXCLUDEFROMCAPTURE）", "开启后会议投屏与录屏不会捕获暗盒与设置页（注意：使用 UU 远程 / ToDesk 等远控时会同步隐藏窗口，远控请保持关闭）", Privacy.ExcludeFromCapture, v =>
            {
                Privacy.ExcludeFromCapture = v;
                ctl.RefreshCaptureProtection();
            }, out tCapture));
            c2.Children.Add(mt.Hairline());
            c2.Children.Add(mt.ToggleRow("允许跨设备同步密钥 / Token 内容", "默认关闭：识别为密码/API Key 的条目仅留在本机暗盒并固定全遮罩", Privacy.SyncSecrets, v => Privacy.SyncSecrets = v, out tSec));
            c2.Children.Add(mt.Hairline());
            c2.Children.Add(mt.ToggleRow("自动同步本机截图与图片", "默认关闭：本机截图仅进本机暗盒，可随时右键或拖到设备口手动发送", Privacy.SyncScreenshots, v => Privacy.SyncScreenshots = v, out tShot));
            c2.Children.Add(mt.Hairline());
            c2.Children.Add(mt.ToggleRow("提示胶囊中显示明文验证码", "默认关闭：避免旁人看到屏幕上的验证码数字", Privacy.ShowPlaintextOtpInToast, v => Privacy.ShowPlaintextOtpInToast = v, out tOtpPlain));
            root.Children.Add(mt.CardBox(c2));

            // Card 3: Persistent Pinboard Group Management
            var c3 = new StackPanel();
            var pinHeader = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            pinHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pinHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            pinHeader.Children.Add(mt.SectionHeader("常驻分组（DPAPI 加密持久化）"));
            var addGrpBtn = mt.SecondaryButton("+ 新建分组", () =>
            {
                string name, unused;
                if (ModernTheme.ShowInputDialog(this, "新建常驻分组", "分组名称（最多 12 字）", "", "例如：地址 / 常用语 / 代码", null, null, null, out name, out unused))
                {
                    var pb = ctl.Pinboard;
                    string hex = PinboardStore.PaletteHex[pb.Groups.Count % PinboardStore.PaletteHex.Length];
                    if (pb.AddGroup(name, hex) != null) pageHost.Content = BuildPinboardPrivacyTab();
                }
            }, 26);
            addGrpBtn.FontSize = 11.5;
            Grid.SetColumn(addGrpBtn, 1);
            pinHeader.Children.Add(addGrpBtn);
            c3.Children.Add(pinHeader);
            c3.Children.Add(mt.SubText("「密钥」分组条目始终以固定长度遮罩显示 CONFIDENTIAL；所有常驻分组加密保存在 %APPDATA%\\PolaClip\\pinboard.dat。"));

            var groups = ctl.Pinboard.Groups;
            for (int i = 0; i < groups.Count; i++)
            {
                var g = groups[i];
                var row = new Grid { Margin = new Thickness(0, 3, 0, 3) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                left.Children.Add(new Ellipse { Width = 8, Height = 8, Fill = ModernTheme.B(ModernTheme.ParseHex(g.ColorHex, mt.Cobalt)), Margin = new Thickness(0, 0, 8, 0) });
                left.Children.Add(new TextBlock
                {
                    Text = g.Name + (g.IsBuiltIn ? "（内置）" : "") + "  ·  " + ctl.Pinboard.CountIn(g.Name) + " 条",
                    FontSize = 12.2, Foreground = ModernTheme.B(mt.TextPrimary)
                });
                row.Children.Add(left);

                if (!g.IsBuiltIn)
                {
                    var captured = g;
                    var del = mt.DangerButton("删除", () =>
                    {
                        if (ModernTheme.ShowConfirm(this, "删除自定义分组", "删除分组「" + captured.Name + "」？",
                            "该分组中的已有条目不会丢失，会自动移入「常用」分组。", "删除分组", true))
                        {
                            ctl.Pinboard.DeleteGroup(captured.Id);
                            pageHost.Content = BuildPinboardPrivacyTab();
                        }
                    }, 24);
                    del.FontSize = 11;
                    del.MinWidth = 48;
                    Grid.SetColumn(del, 1);
                    row.Children.Add(del);
                }

                c3.Children.Add(new Border
                {
                    Background = ModernTheme.B(mt.CardSubtle),
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(10, 6, 10, 6),
                    Margin = new Thickness(0, 0, 0, 5),
                    Child = row
                });
            }
            root.Children.Add(mt.CardBox(c3));
            return root;
        }
    }
}
