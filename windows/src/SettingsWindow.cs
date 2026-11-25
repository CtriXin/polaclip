using System;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace PolaClip
{
    /// Settings: edge trigger (4 live sliders), cross-device sync, and preferences.
    /// While the "Edge trigger" tab is open the real screen edges light up so what you set is what you get.
    sealed class SettingsWindow : Window
    {
        static SettingsWindow current;

        readonly Controller ctl;
        readonly EdgeConfig cfg;
        readonly TabControl tabs = new TabControl();
        readonly TabItem edgeTab = new TabItem { Header = "侧边触发" };
        readonly CrossSync sync = CrossSync.Instance;
        bool loading;

        // sync tab
        readonly CheckBox enableBox = new CheckBox { Content = "开启跨设备同步", FontWeight = FontWeights.SemiBold };
        readonly Ellipse statusDot = new Ellipse { Width = 8, Height = 8, Margin = new Thickness(8, 0, 4, 0) };
        readonly TextBlock statusLabel = new TextBlock { FontSize = 12, Foreground = Brushes.Gray };
        readonly WrapPanel devicesPanel = new WrapPanel { Margin = new Thickness(0, 6, 0, 6) };
        readonly RadioButton clientRadio = new RadioButton { Content = "连接主机", Margin = new Thickness(0, 0, 14, 0) };
        readonly RadioButton hostRadio = new RadioButton { Content = "本机作主机（免服务器）" };
        readonly TextBlock guideLabel = new TextBlock { FontSize = 12, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 4) };
        readonly TextBlock feedbackLabel = new TextBlock { FontSize = 12, Foreground = new SolidColorBrush(Color.FromRgb(26, 127, 55)), Margin = new Thickness(0, 4, 0, 0) };
        readonly TextBox hubBox = new TextBox { Margin = new Thickness(0, 2, 0, 6) };
        readonly PasswordBox tokenBox = new PasswordBox { Margin = new Thickness(0, 2, 0, 6) };
        readonly TextBox deviceBox = new TextBox { Margin = new Thickness(0, 2, 0, 6) };
        readonly TextBox pairBox = new TextBox { Margin = new Thickness(0, 0, 8, 0), VerticalContentAlignment = VerticalAlignment.Center, Height = 30, ToolTip = "粘贴 polaclip:// 或 clipsync:// 配对码、Hub 链接（含 /#pair=…）或 JSON" };

        public static void ShowSingleton(Controller ctl, int tab)
        {
            if (current != null)
            {
                current.tabs.SelectedIndex = tab;
                current.Activate();
                return;
            }
            current = new SettingsWindow(ctl, tab);
            current.Closed += delegate { current = null; };
            current.Show();
            current.Activate();
        }

        SettingsWindow(Controller ctl, int tab)
        {
            this.ctl = ctl;
            cfg = EdgeConfig.Load();
            Title = "PolaClip 设置";
            Width = 480;
            SizeToContent = SizeToContent.Height;
            ResizeMode = ResizeMode.NoResize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            Background = new SolidColorBrush(Color.FromRgb(0xF7, 0xF4, 0xEE));
            try { Icon = System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(ctl.TrayIcon.Handle, Int32Rect.Empty, System.Windows.Media.Imaging.BitmapSizeOptions.FromEmptyOptions()); }
            catch (Exception) { }

            edgeTab.Content = BuildEdgeTab();
            tabs.Items.Add(edgeTab);
            tabs.Items.Add(new TabItem { Header = "跨设备同步", Content = BuildSyncTab() });
            tabs.Items.Add(new TabItem { Header = "偏好", Content = BuildPrefsTab() });
            tabs.Items.Add(new TabItem { Header = "隐私", Content = BuildPrivacyTab() });
            tabs.Margin = new Thickness(10);
            tabs.SelectionChanged += (s, e) =>
            {
                if (e.OriginalSource == tabs) ctl.SetAdjustMode(tabs.SelectedItem == edgeTab);
            };
            Content = tabs;
            tabs.SelectedIndex = tab;
            Loaded += delegate { ctl.SetAdjustMode(tabs.SelectedItem == edgeTab); };
            Closed += delegate { ctl.SetAdjustMode(false); sync.Changed -= OnSyncChanged; };
            sync.Changed += OnSyncChanged;
            RefreshSyncFromModel();
        }

        // ------------------------------------------------------------------ edge tab

        UIElement BuildEdgeTab()
        {
            var p = new StackPanel { Margin = new Thickness(14) };
            p.Children.Add(new TextBlock { Text = "把鼠标贴到屏幕边缘的触发条上，自上而下轻拉一下，抽屉就会滑出。", TextWrapping = TextWrapping.Wrap, Foreground = Brushes.Gray, FontSize = 12, Margin = new Thickness(0, 0, 0, 10) });

            var sideRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 8) };
            sideRow.Children.Add(new TextBlock { Text = "触发边：", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) });
            var left = new RadioButton { Content = "左侧（默认）", Margin = new Thickness(0, 0, 12, 0), IsChecked = cfg.Side == "left" };
            var right = new RadioButton { Content = "右侧", Margin = new Thickness(0, 0, 12, 0), IsChecked = cfg.Side == "right" };
            var both = new RadioButton { Content = "双侧", IsChecked = cfg.Side == "both" };
            Action<string> setSide = v => { if (loading) return; cfg.Side = v; Commit(); };
            left.Checked += delegate { setSide("left"); };
            right.Checked += delegate { setSide("right"); };
            both.Checked += delegate { setSide("both"); };
            sideRow.Children.Add(left); sideRow.Children.Add(right); sideRow.Children.Add(both);
            p.Children.Add(sideRow);

            AddSlider(p, "垂直位置（触发条中心，% 屏高）", 10, 90, cfg.CenterPct, "{0:0}%", v => cfg.CenterPct = v);
            AddSlider(p, "触发条长度（% 屏高，默认 50% = 屏高 25%–75%）", 10, 100, cfg.LengthPct, "{0:0}%", v => cfg.LengthPct = v);
            AddSlider(p, "命中宽度（视觉 6pt，有效命中）", 6, 40, cfg.HitWidthDip, "{0:0} pt", v => cfg.HitWidthDip = v);
            AddSlider(p, "灵敏度 / 下拉距离（默认 56pt）", 30, 140, cfg.TriggerDip, "{0:0} pt", v => cfg.TriggerDip = v);

            var inner = new CheckBox { Content = "副屏衔接的内侧边缘也启用（默认关闭，防穿屏误触）", IsChecked = cfg.InnerEdges, Margin = new Thickness(0, 6, 0, 6) };
            inner.Checked += delegate { if (!loading) { cfg.InnerEdges = true; Commit(); } };
            inner.Unchecked += delegate { if (!loading) { cfg.InnerEdges = false; Commit(); } };
            p.Children.Add(inner);

            var row = new StackPanel { Orientation = Orientation.Horizontal };
            var reset = new Button { Content = "恢复默认", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 4, 8, 0) };
            reset.Click += delegate
            {
                cfg.ResetDefaults();
                Commit();
                edgeTab.Content = BuildEdgeTab();
            };
            var test = new Button { Content = "试拉一下 ↓", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 4, 0, 0) };
            test.Click += delegate { ctl.OpenDrawerDemo(); };
            row.Children.Add(reset); row.Children.Add(test);
            p.Children.Add(row);
            p.Children.Add(new TextBlock { Text = "调节时，屏幕边缘会同步亮起 10pt 蓝色光带，两端有刻度，虚线框是真实命中区。", FontSize = 11.5, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 10, 0, 0) });
            return p;
        }

        void AddSlider(StackPanel host, string title, double min, double max, double value, string fmt, Action<double> set)
        {
            var label = new TextBlock { Text = title, FontSize = 12.5, Margin = new Thickness(0, 6, 0, 0) };
            var val = new TextBlock { FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Right, Text = string.Format(fmt, value) };
            var top = new Grid();
            top.Children.Add(label);
            top.Children.Add(val);
            var slider = new Slider { Minimum = min, Maximum = max, Value = value, IsSnapToTickEnabled = false, Margin = new Thickness(0, 2, 0, 2) };
            slider.ValueChanged += (s, e) =>
            {
                val.Text = string.Format(fmt, slider.Value);
                if (loading) return;
                set(Math.Round(slider.Value));
                Commit();
            };
            host.Children.Add(top);
            host.Children.Add(slider);
        }

        void Commit()
        {
            cfg.Save();
            ctl.ApplyEdgeConfig(cfg);
        }

        // ------------------------------------------------------------------ sync tab

        UIElement BuildSyncTab()
        {
            var root = new StackPanel { Margin = new Thickness(14) };
            var topRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            topRow.Children.Add(enableBox);
            topRow.Children.Add(statusDot);
            topRow.Children.Add(statusLabel);
            root.Children.Add(topRow);

            var roleRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 4) };
            roleRow.Children.Add(clientRadio);
            roleRow.Children.Add(hostRadio);
            root.Children.Add(roleRow);
            root.Children.Add(devicesPanel);

            // 1-click pairing: the prominent button reads the clipboard; the box next to it takes a typed / pasted code too.
            root.Children.Add(new TextBlock { Text = "配对码", FontSize = 11.5, Foreground = Brushes.Gray, Margin = new Thickness(0, 4, 0, 2) });
            var pairRow = new DockPanel { LastChildFill = true, Margin = new Thickness(0, 0, 0, 6) };
            var importClip = new Button
            {
                Content = "从剪贴板导入配对码",
                Padding = new Thickness(14, 5, 14, 5),
                FontWeight = FontWeights.SemiBold,
                Foreground = Brushes.White,
                Background = new SolidColorBrush(Color.FromRgb(0x09, 0x69, 0xDA)),
                BorderBrush = new SolidColorBrush(Color.FromRgb(0x07, 0x55, 0xB0)),
                Height = 30
            };
            importClip.Click += delegate
            {
                string clip = "";
                try { clip = Clipboard.ContainsText() ? Clipboard.GetText() : ""; }
                catch (Exception) { feedbackLabel.Text = "读取剪贴板失败，请重试或把配对码粘贴到左侧输入框"; return; }
                DoImport(clip, "剪贴板中没有有效的配对码（支持 polaclip:// 、clipsync:// 、/#pair=… 链接或 JSON）");
            };
            DockPanel.SetDock(importClip, Dock.Right);
            pairRow.Children.Add(importClip);
            var pairImport = new Button { Content = "导入", Padding = new Thickness(10, 5, 10, 5), Margin = new Thickness(0, 0, 8, 0), Height = 30 };
            pairImport.Click += delegate { DoImport(pairBox.Text, "输入框中没有有效的配对码"); };
            DockPanel.SetDock(pairImport, Dock.Right);
            pairRow.Children.Add(pairImport);
            pairRow.Children.Add(pairBox);
            root.Children.Add(pairRow);

            var btnRow = new WrapPanel { Margin = new Thickness(0, 4, 0, 4) };
            btnRow.Children.Add(MakeBtn("复制配对码", () =>
            {
                if (string.IsNullOrEmpty(sync.Token)) { feedbackLabel.Text = "请先配置或开启本机作主机"; return; }
                ClipboardWatcher.IgnoreNext();
                try { Clipboard.SetText(sync.PairingCode); feedbackLabel.Text = "已复制配对码，去另一台设备粘贴即可"; }
                catch (Exception) { feedbackLabel.Text = "写入剪贴板失败"; }
            }));
            btnRow.Children.Add(MakeBtn("打开网页端", () => { try { Process.Start(sync.PairingWebURL); } catch (Exception) { } }));
            btnRow.Children.Add(MakeBtn("安装 Tailscale ↗", () => { try { Process.Start("https://tailscale.com/download"); } catch (Exception) { } }));
            var leave = MakeBtn("退出同步并清除配对", ConfirmLeave);
            leave.Foreground = new SolidColorBrush(Color.FromRgb(0xCF, 0x22, 0x2E));
            btnRow.Children.Add(leave);
            root.Children.Add(btnRow);
            root.Children.Add(guideLabel);
            root.Children.Add(feedbackLabel);

            var details = new StackPanel { Margin = new Thickness(0, 6, 0, 0) };
            details.Children.Add(new TextBlock { Text = "Hub 地址（多地址用逗号分隔）", FontSize = 11.5, Foreground = Brushes.Gray });
            details.Children.Add(hubBox);
            details.Children.Add(new TextBlock { Text = "访问 Token", FontSize = 11.5, Foreground = Brushes.Gray });
            details.Children.Add(tokenBox);
            details.Children.Add(new TextBlock { Text = "本机设备名", FontSize = 11.5, Foreground = Brushes.Gray });
            details.Children.Add(deviceBox);
            details.Children.Add(MakeBtn("保存并重连", () =>
            {
                sync.HubURL = hubBox.Text;
                sync.Token = tokenBox.Password;
                sync.DeviceName = deviceBox.Text;
                sync.Restart();
                feedbackLabel.Text = "已保存并重连";
                RefreshStatus();
            }));
            root.Children.Add(new Expander { Header = "连接设置", Margin = new Thickness(0, 8, 0, 0), IsExpanded = string.IsNullOrEmpty(sync.Token), Content = details });

            enableBox.Checked += (s, e) => { if (!loading) { sync.Enabled = true; RefreshStatus(); } };
            enableBox.Unchecked += (s, e) => { if (!loading) { sync.Enabled = false; RefreshStatus(); } };
            clientRadio.Checked += (s, e) => { if (!loading) { sync.HostMode = false; RefreshSyncFromModel(); } };
            hostRadio.Checked += (s, e) => { if (!loading) { sync.HostMode = true; RefreshSyncFromModel(); } };
            return root;
        }

        void DoImport(string text, string failMessage)
        {
            if (sync.ImportPairing(text))
            {
                pairBox.Text = "";
                RefreshSyncFromModel();
                feedbackLabel.Text = "已配对并连接";
            }
            else feedbackLabel.Text = failMessage;
        }

        void ConfirmLeave()
        {
            var r = MessageBox.Show(this,
                "将停止同步，并清除本机保存的 Hub 地址、访问 Token 与在线设备列表。\n之后需要重新导入配对码才能再次同步。\n\n确定退出同步并清除配对吗？",
                "退出同步并清除配对", MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel);
            if (r != MessageBoxResult.OK) return;
            sync.LeaveSyncGroup();
            RefreshSyncFromModel();
            feedbackLabel.Text = SyncProtocol.LeftStatus;
        }

        void ConfirmKick(RemoteDevice dev)
        {
            var r = MessageBox.Show(this, "断开 " + dev.Name + "？它将停止同步，需要重新配对才能再次加入。", "断开设备",
                MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel);
            if (r != MessageBoxResult.OK) return;
            feedbackLabel.Text = "正在断开 " + dev.Name + "…";
            sync.KickDevice(dev.Key, ok => Dispatcher.BeginInvoke(new Action(() =>
                feedbackLabel.Text = ok ? "已断开 " + dev.Name : dev.Name + " 已不在线，或主机不支持断开")));
        }

        Button MakeBtn(string text, Action onClick)
        {
            var b = new Button { Content = text, Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(0, 0, 6, 6) };
            b.Click += delegate { onClick(); };
            return b;
        }

        void OnSyncChanged() { Dispatcher.BeginInvoke(new Action(RefreshStatus)); }

        void RefreshSyncFromModel()
        {
            loading = true;
            enableBox.IsChecked = sync.Enabled;
            clientRadio.IsChecked = !sync.HostMode;
            hostRadio.IsChecked = sync.HostMode;
            hubBox.Text = sync.HostMode ? sync.ShareableHubURL : sync.HubURL;
            hubBox.IsEnabled = !sync.HostMode;
            tokenBox.Password = sync.Token;
            deviceBox.Text = sync.DeviceName;
            loading = false;
            RefreshStatus();
        }

        void RefreshStatus()
        {
            statusLabel.Text = sync.StatusSummary;
            switch (sync.State)
            {
                case SyncState.Connected: statusDot.Fill = new SolidColorBrush(Color.FromRgb(46, 160, 67)); break;
                case SyncState.Connecting: statusDot.Fill = Brushes.Orange; break;
                case SyncState.Error: statusDot.Fill = Brushes.Crimson; break;
                default: statusDot.Fill = Brushes.Gray; break;
            }
            devicesPanel.Children.Clear();
            foreach (var dev in sync.OnlineDevices)
            {
                var item = new StackPanel { Orientation = Orientation.Horizontal };
                bool isSelf = !SyncProtocol.CanKick(dev, sync.DeviceId, sync.DeviceName);
                item.Children.Add(new TextBlock { Text = DeviceStyle.Glyph(dev.Platform, dev.Name) + " " + dev.Name + (isSelf ? "（本机）" : ""), FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center });
                if (!isSelf)
                {
                    var captured = dev;
                    var kick = new Button { Content = "断开", FontSize = 11, Padding = new Thickness(6, 0, 6, 0), Margin = new Thickness(8, 0, 0, 0), Foreground = new SolidColorBrush(Color.FromRgb(0xCF, 0x22, 0x2E)) };
                    kick.Click += delegate { ConfirmKick(captured); };
                    item.Children.Add(kick);
                }
                devicesPanel.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = new SolidColorBrush(Color.FromArgb(26, 9, 105, 218)),
                    Padding = new Thickness(8, 2, 8, 2),
                    Margin = new Thickness(0, 0, 6, 4),
                    Child = item
                });
            }
            if (sync.HostMode)
                guideLabel.Text = sync.HasTailscale ? "已检测到 Tailscale：复制配对码粘贴到其他设备即可互通。" : "同 Wi-Fi 可直连；跨网建议装免费 Tailscale 组网。";
            else if (string.IsNullOrEmpty(sync.Token) || string.IsNullOrEmpty(sync.HubURL))
                guideLabel.Text = "在另一台设备复制配对码后，点上方「从剪贴板导入配对码」即可；手机端用相机扫码。";
            else
                guideLabel.Text = "已配对。" + (sync.HubSupportsTargets ? "主机支持定向发送。" : "") + "手机可用相机扫 Mac 端二维码，或点「打开网页端」查看同步记录。";
        }

        // ------------------------------------------------------------------ preferences tab

        UIElement BuildPrefsTab()
        {
            var p = new StackPanel { Margin = new Thickness(14) };
            p.Children.Add(Pref("远端内容仅进抽屉，不自动覆盖本机剪贴板（推荐，防双机互相覆盖）", "sync.nonClobber", true));
            p.Children.Add(Pref("手机验证码自动复制到剪贴板，60 秒后自动焚毁（不写入历史）", "otp.autoCopy", true));
            p.Children.Add(Pref("启用侧边触发条（关闭后仍可用 Ctrl+Alt+P 或托盘图标唤出）", "edge.enabled", true, () => ctl.ApplyEdgeConfig(EdgeConfig.Load())));
            p.Children.Add(Pref("音效（压印 / 滑出声）", "sound", true));

            var img = new CheckBox { Content = "同步图片（≤10MB）", IsChecked = sync.SyncImages, Margin = new Thickness(0, 4, 0, 4) };
            img.Checked += delegate { sync.SyncImages = true; };
            img.Unchecked += delegate { sync.SyncImages = false; };
            p.Children.Add(img);

            var login = new CheckBox { Content = "开机自动启动（仅当前用户，无需管理员）", IsChecked = Settings.OpensAtLogin, Margin = new Thickness(0, 4, 0, 4) };
            login.Checked += delegate { try { Settings.OpensAtLogin = true; } catch (Exception) { } };
            login.Unchecked += delegate { try { Settings.OpensAtLogin = false; } catch (Exception) { } };
            p.Children.Add(login);

            p.Children.Add(new TextBlock
            {
                Text = "快捷键：Ctrl+Alt+P 呼出 / 收起抽屉；Esc 立即收起。\n数据位置：%APPDATA%\\PolaClip（与 Clipline 完全独立）。",
                FontSize = 11.5, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 12, 0, 0)
            });
            return p;
        }

        // ------------------------------------------------------------------ privacy tab (DESIGN_SPEC §5)

        UIElement BuildPrivacyTab()
        {
            var p = new StackPanel { Margin = new Thickness(14) };
            p.Children.Add(new TextBlock
            {
                Text = "防投屏 / 防旁窥：抽屉永远不会因为截图、复制或远端同步到达而自动弹出。选择你希望看到多隐晦的提示：",
                TextWrapping = TextWrapping.Wrap, Foreground = Brushes.Gray, FontSize = 12, Margin = new Thickness(0, 0, 0, 10)
            });

            var mode = Privacy.Mode;
            var breath = new RadioButton { Content = "仅边条呼吸灯 — 只有边缘光点与托盘小点，不出现任何文字", IsChecked = mode == SyncFeedbackMode.BreathOnly, Margin = new Thickness(0, 3, 0, 3) };
            var capsule = new RadioButton { Content = "脱敏微胶囊（默认）— 约 180px 小胶囊，仅显示设备名与固定短语", IsChecked = mode == SyncFeedbackMode.Capsule, Margin = new Thickness(0, 3, 0, 3) };
            var silent = new RadioButton { Content = "完全静音 — 无任何视觉 / 声音提示", IsChecked = mode == SyncFeedbackMode.Silent, Margin = new Thickness(0, 3, 0, 3) };
            breath.Checked += delegate { Privacy.Mode = SyncFeedbackMode.BreathOnly; };
            capsule.Checked += delegate { Privacy.Mode = SyncFeedbackMode.Capsule; };
            silent.Checked += delegate { Privacy.Mode = SyncFeedbackMode.Silent; };
            p.Children.Add(breath);
            p.Children.Add(capsule);
            p.Children.Add(silent);

            var plain = new CheckBox
            {
                Content = "提示胶囊中显示明文验证码（默认关闭；开启后他人可能从屏幕上看到数字）",
                IsChecked = Privacy.ShowPlaintextOtpInToast, Margin = new Thickness(0, 14, 0, 4)
            };
            plain.Checked += delegate { Privacy.ShowPlaintextOtpInToast = true; };
            plain.Unchecked += delegate { Privacy.ShowPlaintextOtpInToast = false; };
            p.Children.Add(plain);

            p.Children.Add(new TextBlock
            {
                Text = "本机截图 / 复制图片：边条 0.8 秒微光吸纳脉冲 +「已收入拍立贴」。\n远端到达：边缘 3pt 光点与托盘小点轻呼吸；胶囊只写「来自 <设备名> · 收到新照片 / 收到 1 项新内容」，不含缩略图或正文。\n验证码：自动写入剪贴板（带隐藏标记）、60 秒未改动即焚毁、不入历史；提示默认「验证码已就绪 · 60秒后自动清除」。",
                FontSize = 11.5, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 12, 0, 0)
            });
            return p;
        }

        static CheckBox Pref(string text, string key, bool def, Action after = null)
        {
            var c = new CheckBox { Content = text, IsChecked = Settings.Get(key, def), Margin = new Thickness(0, 4, 0, 4) };
            c.Checked += delegate { Settings.Set(key, true); if (after != null) after(); };
            c.Unchecked += delegate { Settings.Set(key, false); if (after != null) after(); };
            return c;
        }
    }
}
