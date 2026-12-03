using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using WpfColor = System.Windows.Media.Color;

namespace PolaClip
{
    /// Resumable silent/manual software update dialog matching macOS UpdateWindowController.
    sealed class UpdateWindow : Window
    {
        static UpdateWindow current;
        readonly Controller controller;
        readonly AppUpdaterEngine updater = AppUpdaterHost.Shared;
        readonly Border host = new Border();

        public static void ShowSingleton(Controller controller, bool checkNow)
        {
            if (current != null)
            {
                current.Activate();
                if (checkNow) current.updater.CheckForUpdatesAsync(true);
                return;
            }
            current = new UpdateWindow(controller);
            current.Show();
            current.Activate();
            if (checkNow) current.updater.CheckForUpdatesAsync(true);
        }

        UpdateWindow(Controller controller)
        {
            this.controller = controller;
            Title = "PolaClip · 检查与安装更新";
            Width = 540;
            Height = 560;
            MinWidth = 480;
            MinHeight = 440;
            ResizeMode = ResizeMode.NoResize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            FontFamily = ModernTheme.UiFont;
            ShowInTaskbar = false;

            Content = host;
            Rebuild();

            updater.StateChanged += OnUpdaterStateChanged;
            KeyDown += delegate(object sender, KeyEventArgs e)
            {
                if (e.Key == Key.Escape) Close();
            };
            Closed += delegate
            {
                updater.StateChanged -= OnUpdaterStateChanged;
                if (current == this) current = null;
            };
            SourceInitialized += delegate
            {
                try { Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle); } catch (Exception) { }
            };
        }

        void OnUpdaterStateChanged(object sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(Rebuild));
        }

        void Rebuild()
        {
            var mt = ModernTheme.Current();
            Background = ModernTheme.B(mt.Canvas);
            Foreground = ModernTheme.B(mt.TextPrimary);

            var root = new Grid { Margin = new Thickness(24, 22, 24, 20) };
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var header = BuildHeader(mt);
            Grid.SetRow(header, 0);
            root.Children.Add(header);

            var body = BuildBody(mt);
            Grid.SetRow(body, 1);
            root.Children.Add(body);

            var footer = BuildFooter(mt);
            Grid.SetRow(footer, 2);
            root.Children.Add(footer);

            host.Child = root;
        }

        UIElement BuildHeader(ModernTheme mt)
        {
            var dp = new DockPanel { Margin = new Thickness(0, 0, 0, 14) };
            var mark = ModernTheme.BuildBrandMark(38);
            mark.Margin = new Thickness(0, 0, 12, 0);
            DockPanel.SetDock(mark, Dock.Left);
            dp.Children.Add(mark);

            UpdateInfo info = updater.CurrentInfo;
            string versionPillText = info != null && info.Artifact != null
                ? ("v" + info.CurrentVersion + " → v" + info.Artifact.LatestVersion + " (Build " + info.Artifact.LatestBuild.ToString(CultureInfo.InvariantCulture) + ")")
                : AppVersionInfo.VersionDisplay;

            var pill = new Border
            {
                Background = ModernTheme.B(WpfColor.FromArgb(0x20, mt.Brand.R, mt.Brand.G, mt.Brand.B)),
                BorderBrush = ModernTheme.B(WpfColor.FromArgb(0x48, mt.Brand.R, mt.Brand.G, mt.Brand.B)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(9, 4, 9, 4),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = versionPillText,
                    FontFamily = ModernTheme.MonoFont,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(mt.Brand)
                }
            };
            DockPanel.SetDock(pill, Dock.Right);
            dp.Children.Add(pill);

            var titles = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            string headline = updater.IsReadyToInstall
                ? "新版本已就绪，重启即生效"
                : (updater.HasUpdate ? "发现新版本 PolaClip" : "PolaClip 软件更新");
            string sub = updater.IsSilentBackgroundDownload
                ? "后台静默预下载进行中 · 支持 HTTP Range 断点续传"
                : "HTTP Range 断点续传 · SHA-256 完整性校验 · 常驻钉板与配对不受影响";
            titles.Children.Add(new TextBlock
            {
                Text = headline,
                FontSize = 17,
                FontWeight = FontWeights.Bold,
                Foreground = ModernTheme.B(mt.TextPrimary)
            });
            titles.Children.Add(new TextBlock
            {
                Text = sub,
                FontSize = 11.2,
                Foreground = ModernTheme.B(mt.TextSecondary),
                Margin = new Thickness(0, 2, 0, 0)
            });
            dp.Children.Add(titles);
            return dp;
        }

        UIElement BuildBody(ModernTheme mt)
        {
            var sp = new StackPanel { Margin = new Thickness(0, 0, 4, 8) };
            UpdateInfo info = updater.CurrentInfo;

            if (updater.State == AppUpdateState.Checking)
            {
                sp.Children.Add(mt.CardBox(new StackPanel
                {
                    Children =
                    {
                        new TextBlock { Text = "正在连接更新源检查最新版本…", FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary) },
                        new TextBlock { Text = AppUpdaterEngine.DefaultManifestUrl, FontFamily = ModernTheme.MonoFont, FontSize = 10.5, Foreground = ModernTheme.B(mt.TextMuted), Margin = new Thickness(0, 5, 0, 0) }
                    }
                }, new Thickness(16), new Thickness(0, 4, 0, 8)));
            }
            else if (info != null && info.Releases.Count > 0)
            {
                for (int i = 0; i < info.Releases.Count; i++)
                {
                    ReleaseNotesEntry rel = info.Releases[i];
                    var cardSp = new StackPanel();
                    var titleRow = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
                    if (!string.IsNullOrEmpty(rel.Date))
                    {
                        var dt = new TextBlock { Text = rel.Date, FontFamily = ModernTheme.MonoFont, FontSize = 10.5, Foreground = ModernTheme.B(mt.TextMuted), VerticalAlignment = VerticalAlignment.Center };
                        DockPanel.SetDock(dt, Dock.Right);
                        titleRow.Children.Add(dt);
                    }
                    titleRow.Children.Add(new TextBlock
                    {
                        Text = "v" + rel.Version + " · Build " + rel.Build.ToString(CultureInfo.InvariantCulture),
                        FontSize = 13,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ModernTheme.B(mt.TextPrimary)
                    });
                    cardSp.Children.Add(titleRow);

                    // Visual highlights cards
                    for (int h = 0; h < rel.Highlights.Count; h++)
                    {
                        ReleaseHighlight hl = rel.Highlights[h];
                        var hlBox = new Border
                        {
                            Background = ModernTheme.B(mt.Dark ? WpfColor.FromArgb(0x18, 0xFF, 0xFF, 0xFF) : WpfColor.FromRgb(0xF6, 0xF7, 0xFA)),
                            CornerRadius = new CornerRadius(10),
                            Padding = new Thickness(10, 8, 10, 8),
                            Margin = new Thickness(0, 0, 0, 6)
                        };
                        var hsp = new StackPanel();
                        var hTop = new StackPanel { Orientation = Orientation.Horizontal };
                        if (!string.IsNullOrEmpty(hl.Badge))
                        {
                            hTop.Children.Add(new Border
                            {
                                Background = ModernTheme.B(WpfColor.FromArgb(0x22, mt.Brand.R, mt.Brand.G, mt.Brand.B)),
                                CornerRadius = new CornerRadius(5),
                                Padding = new Thickness(5, 1, 5, 1),
                                Margin = new Thickness(0, 0, 6, 0),
                                Child = new TextBlock { Text = hl.Badge, FontSize = 9.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Brand) }
                            });
                        }
                        hTop.Children.Add(new TextBlock { Text = hl.Title, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.TextPrimary) });
                        hsp.Children.Add(hTop);
                        if (!string.IsNullOrEmpty(hl.Caption))
                            hsp.Children.Add(new TextBlock { Text = hl.Caption, FontSize = 11, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 3, 0, 0) });
                        hlBox.Child = hsp;
                        cardSp.Children.Add(hlBox);
                    }

                    AddBulletGroup(cardSp, mt, "新增功能", rel.Features, mt.Brand);
                    AddBulletGroup(cardSp, mt, "体验优化", rel.Improvements, mt.Success);
                    AddBulletGroup(cardSp, mt, "问题修复", rel.Fixes, mt.TextSecondary);

                    sp.Children.Add(mt.CardBox(cardSp, new Thickness(14, 12, 14, 12), new Thickness(0, 0, 0, 10)));
                }
            }
            else if (updater.State == AppUpdateState.UpToDate)
            {
                var upCard = new StackPanel();
                upCard.Children.Add(new TextBlock { Text = "✓ 当前已是最新版本", FontSize = 14.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Success) });
                upCard.Children.Add(new TextBlock
                {
                    Text = "当前运行 " + AppVersionInfo.VersionDisplay + "。" + (string.IsNullOrEmpty(updater.LastCheckedAt) ? "" : (" 上次检查时间：" + updater.LastCheckedAt + "。")),
                    FontSize = 12,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 6, 0, 0)
                });
                upCard.Children.Add(new TextBlock
                {
                    Text = "若已开启「有新版本时自动静默下载」，后续发布新版本时会在后台断点续传预下载并校验 SHA-256，就绪后仅在暗盒顶栏轻提示「重启更新」。",
                    FontSize = 11.2,
                    Foreground = ModernTheme.B(mt.TextMuted),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 8, 0, 0)
                });
                sp.Children.Add(mt.CardBox(upCard, new Thickness(16), new Thickness(0, 4, 0, 8)));
            }
            else if (updater.State == AppUpdateState.Error)
            {
                var errCard = new StackPanel();
                errCard.Children.Add(new TextBlock { Text = "更新检查或下载遇到问题", FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(mt.Warning) });
                errCard.Children.Add(new TextBlock
                {
                    Text = string.IsNullOrEmpty(updater.ErrorMessage) ? "网络异常，请稍后重试。" : updater.ErrorMessage,
                    FontSize = 11.8,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 6, 0, 0)
                });
                sp.Children.Add(mt.CardBox(errCard, new Thickness(16), new Thickness(0, 4, 0, 8)));
            }
            else
            {
                sp.Children.Add(mt.CardBox(new TextBlock
                {
                    Text = "点击下方「重新检查」拉取最新版本清单，或等待后台自动检测。",
                    FontSize = 12.2,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    TextWrapping = TextWrapping.Wrap
                }, new Thickness(16), new Thickness(0, 4, 0, 8)));
            }

            return new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Content = sp
            };
        }

        static void AddBulletGroup(StackPanel host, ModernTheme mt, string label, List<string> items, WpfColor dotColor)
        {
            if (items == null || items.Count == 0) return;
            host.Children.Add(new TextBlock
            {
                Text = label,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = ModernTheme.B(dotColor),
                Margin = new Thickness(0, 6, 0, 3)
            });
            for (int i = 0; i < items.Count; i++)
            {
                var row = new Grid { Margin = new Thickness(0, 0, 0, 3) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.Children.Add(new TextBlock { Text = "•", FontSize = 11.5, Foreground = ModernTheme.B(dotColor) });
                var tb = new TextBlock { Text = items[i], FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), TextWrapping = TextWrapping.Wrap, LineHeight = 17 };
                Grid.SetColumn(tb, 1);
                row.Children.Add(tb);
                host.Children.Add(row);
            }
        }

        UIElement BuildFooter(ModernTheme mt)
        {
            var stack = new StackPanel { Margin = new Thickness(0, 10, 0, 0) };

            if (updater.State == AppUpdateState.Downloading)
            {
                var barTrack = new Border
                {
                    Height = 6,
                    CornerRadius = new CornerRadius(3),
                    Background = ModernTheme.B(mt.Dark ? WpfColor.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : WpfColor.FromArgb(0x1A, 0x00, 0x00, 0x00)),
                    Margin = new Thickness(0, 0, 0, 5)
                };
                var pct = Math.Max(0.02, Math.Min(1.0, updater.DownloadProgress));
                var fillGrid = new Grid();
                fillGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(pct, GridUnitType.Star) });
                fillGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(0.001, 1.0 - pct), GridUnitType.Star) });
                fillGrid.Children.Add(new Border { CornerRadius = new CornerRadius(3), Background = ModernTheme.B(mt.Brand) });
                barTrack.Child = fillGrid;
                stack.Children.Add(barTrack);

                var infoRow = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
                var pctText = new TextBlock
                {
                    Text = ((int)Math.Round(updater.DownloadProgress * 100.0)).ToString(CultureInfo.InvariantCulture) + "%",
                    FontFamily = ModernTheme.MonoFont,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(mt.Brand)
                };
                DockPanel.SetDock(pctText, Dock.Right);
                infoRow.Children.Add(pctText);

                string note = string.IsNullOrEmpty(updater.DownloadStatusNote)
                    ? "正在下载安装包（支持断点续传）…"
                    : updater.DownloadStatusNote;
                infoRow.Children.Add(new TextBlock
                {
                    Text = note + "  " + UpdateVersionComparer.FormatMB(updater.ReceivedBytes) + " / " + UpdateVersionComparer.FormatMB(updater.TotalBytes),
                    FontFamily = ModernTheme.MonoFont,
                    FontSize = 10.8,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    TextTrimming = TextTrimming.CharacterEllipsis
                });
                stack.Children.Add(infoRow);
            }
            else if (updater.State == AppUpdateState.Verifying || updater.State == AppUpdateState.Installing)
            {
                stack.Children.Add(new TextBlock
                {
                    Text = string.IsNullOrEmpty(updater.DownloadStatusNote) ? "正在校验 SHA-256 完整性…" : updater.DownloadStatusNote,
                    FontSize = 11.5,
                    Foreground = ModernTheme.B(mt.TextSecondary),
                    Margin = new Thickness(0, 0, 0, 10)
                });
            }

            if (updater.HasUpdate)
            {
                int recentCount = controller != null ? controller.HistoryCount : 0;
                bool warn = recentCount > 0;
                var notice = new Border
                {
                    CornerRadius = new CornerRadius(9),
                    Padding = new Thickness(11, 8, 11, 8),
                    Margin = new Thickness(0, 0, 0, 12),
                    Background = ModernTheme.B(warn
                        ? WpfColor.FromArgb(0x1E, mt.Warning.R, mt.Warning.G, mt.Warning.B)
                        : (mt.Dark ? WpfColor.FromArgb(0x14, 0xFF, 0xFF, 0xFF) : WpfColor.FromArgb(0x0C, 0x00, 0x00, 0x00))),
                    Child = new TextBlock
                    {
                        Text = warn
                            ? ("提示：更新重启会清空本机「最近」临时记录（当前 " + recentCount.ToString(CultureInfo.InvariantCulture) + " 项）；重要内容请先拖入「常用 / 钉板」常驻保留，设置与多设备配对不受影响。")
                            : "提示：更新重启仅清理临时缓存，「常用」「密钥」等常驻钉板、设置与多设备配对均不受影响。",
                        FontSize = 11,
                        Foreground = ModernTheme.B(warn ? mt.TextPrimary : mt.TextSecondary),
                        TextWrapping = TextWrapping.Wrap,
                        LineHeight = 16
                    }
                };
                stack.Children.Add(notice);
            }

            var actions = new DockPanel();
            var rightBtns = new StackPanel { Orientation = Orientation.Horizontal };
            DockPanel.SetDock(rightBtns, Dock.Right);

            if (updater.State == AppUpdateState.Available)
            {
                actions.Children.Add(mt.SecondaryButton("重新检查", delegate { updater.CheckForUpdatesAsync(true); }, 32));
                var later = mt.SecondaryButton("稍后", delegate { Close(); }, 32);
                later.Margin = new Thickness(0, 0, 8, 0);
                rightBtns.Children.Add(later);
                string sz = updater.CurrentInfo != null && updater.CurrentInfo.Artifact != null && updater.CurrentInfo.Artifact.SizeBytes > 0
                    ? ("（" + UpdateVersionComparer.FormatMB(updater.CurrentInfo.Artifact.SizeBytes) + "）")
                    : "";
                rightBtns.Children.Add(mt.PrimaryButton("下载更新" + sz, delegate { updater.StartDownload(false); }, 32));
            }
            else if (updater.State == AppUpdateState.Downloading)
            {
                var bg = mt.SecondaryButton("后台继续", delegate { Close(); }, 32);
                bg.Margin = new Thickness(0, 0, 8, 0);
                rightBtns.Children.Add(bg);
                rightBtns.Children.Add(mt.SecondaryButton("取消下载", delegate { updater.CancelDownload(true); }, 32));
            }
            else if (updater.State == AppUpdateState.ReadyToInstall)
            {
                var later = mt.SecondaryButton("稍后重启", delegate { Close(); }, 32);
                later.Margin = new Thickness(0, 0, 8, 0);
                rightBtns.Children.Add(later);
                rightBtns.Children.Add(mt.PrimaryButton("立即重启并更新", delegate
                {
                    string err;
                    if (!AppUpdaterHost.TryInstallAndRelaunch(out err))
                        ModernTheme.ShowConfirm(this, "更新失败", "无法启动更新替换脚本", err, "知道了", false);
                }, 32));
            }
            else
            {
                actions.Children.Add(mt.SecondaryButton("重新检查", delegate { updater.CheckForUpdatesAsync(true); }, 32));
                rightBtns.Children.Add(mt.PrimaryButton("关闭", delegate { Close(); }, 32));
            }

            actions.Children.Add(rightBtns);
            stack.Children.Add(actions);
            return stack;
        }
    }
}
