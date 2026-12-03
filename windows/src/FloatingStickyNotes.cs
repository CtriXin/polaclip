using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows;
using Microsoft.Win32;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace PolaClip
{
    enum StickyNoteMode
    {
        Lines,
        Whole,
        Explode
    }

    sealed class StickyDropDockWindow : Window
    {
        const string CardFormat = "PolaClipItem";

        public StickyDropDockWindow(Action pin)
        {
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowActivated = false;
            ShowInTaskbar = false;
            Topmost = true;
            AllowDrop = true;
            var brandColor = AccentPalette.Brand(AccentPalette.CurrentTheme, ModernTheme.SystemIsDark());
            var accent = new SolidColorBrush(brandColor);
            var surface = new Grid { Background = Brushes.Transparent };
            var frame = new Rectangle
            {
                RadiusX = 16, RadiusY = 16, Stroke = accent, StrokeThickness = 1.8,
                StrokeDashArray = new DoubleCollection { 5, 3 },
                Fill = new SolidColorBrush(Color.FromArgb(0xE8, 0x1E, 0x21, 0x29))
            };
            surface.Children.Add(frame);
            var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
            labels.Children.Add(new TextBlock { Text = "📌 拖到这里松手 · 贴成桌面置顶便利贴", FontSize = 16, FontWeight = FontWeights.SemiBold, Foreground = Brushes.White, TextAlignment = TextAlignment.Center });
            labels.Children.Add(new TextBlock { Text = "继续拖到其他应用可照常投放", Foreground = new SolidColorBrush(Color.FromArgb(0xCC, 0xFF, 0xFF, 0xFF)), TextAlignment = TextAlignment.Center, Margin = new Thickness(0, 6, 0, 0) });
            surface.Children.Add(labels);
            Content = surface;
            DragEnter += (s, e) => { frame.Fill = new SolidColorBrush(Color.FromArgb(0xEE, brandColor.R, brandColor.G, brandColor.B)); MarkDrop(e); };
            DragOver += (s, e) => MarkDrop(e);
            DragLeave += delegate { frame.Fill = new SolidColorBrush(Color.FromArgb(0xE8, 0x1E, 0x21, 0x29)); };
            Drop += (s, e) => { MarkDrop(e); if (e.Effects == DragDropEffects.Copy) pin(); };
        }

        static void MarkDrop(DragEventArgs e)
        {
            e.Effects = e.Data.GetDataPresent(CardFormat) ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        }

        public void ShowBelow(Window tray, EdgeZone zone)
        {
            Native.RECT rect;
            if (!Native.GetWindowRect(new WindowInteropHelper(tray).Handle, out rect)) return;
            var work = zone.Screen.WorkingArea;
            int width = Math.Min(work.Width, (int)Math.Round(520 * zone.Scale));
            int height = (int)Math.Round(96 * zone.Scale);
            int x = Math.Max(work.Left, Math.Min(work.Right - width, (rect.Left + rect.Right - width) / 2));
            int y = Math.Max(work.Top, Math.Min(work.Bottom - height, rect.Bottom));
            if (y < rect.Bottom && zone.Side != EdgeSide.Top)
            {
                int available = zone.Side == EdgeSide.Left ? work.Right - rect.Right : rect.Left - work.Left;
                if (available > 0)
                {
                    width = Math.Min(width, available);
                    x = zone.Side == EdgeSide.Left ? rect.Right : rect.Left - width;
                }
            }
            Width = width / zone.Scale;
            Height = 96;
            var handle = new WindowInteropHelper(this).EnsureHandle();
            Native.SetWindowPos(handle, Native.HWND_TOPMOST, x, y, width, height, Native.SWP_NOACTIVATE);
            Show();
        }
    }

    sealed class FloatingStickyNoteWindow : Window
    {
        const int BurnMilliseconds = 310;
        static readonly Random burnRng = new Random();
        readonly ClipItem item;
        readonly List<SecretLine> lines;
        readonly StickyBurnState burn;
        readonly int originalLineCount;
        readonly Grid shell = new Grid();
        readonly FrameworkElement frame;
        readonly Grid root = new Grid();
        EventHandler burnTick;
        PaperBurnEngine burnEngine;
        Image burnOverlay;
        DateTime burnStartUtc;
        readonly StackPanel rows = new StackPanel();
        readonly TextBlock status = new TextBlock();
        readonly Brush ink;
        readonly Brush muted;
        readonly Color brandColor;
        readonly Brush accent;
        readonly Brush cardSecondary;
        bool localAutoBurn;
        TextBlock lampLabel;
        bool animating;
        StickyNoteMode noteMode;
        readonly List<Border> tokenChips = new List<Border>();
        readonly List<string> tokens = new List<string>();
        bool paintingTokens;
        bool paintTokenValue;
        bool characterTokens;

        public FloatingStickyNoteWindow(ClipItem item, bool dark, double workHeight, double workWidth, Action<ClipItem> ocr)
            : this(item, dark, workHeight, workWidth, ocr, null, StickyNoteMode.Lines)
        {
        }

        public FloatingStickyNoteWindow(ClipItem item, bool dark, double workHeight, double workWidth, Action<ClipItem> ocr,
            Action<byte[]> ocrRegion, StickyNoteMode initialMode)
        {
            this.item = item;
            lines = SecretLineParser.Parse(item.Text);
            originalLineCount = lines.Count;
            noteMode = initialMode;
            burn = new StickyBurnState(Math.Max(1, lines.Count));
            localAutoBurn = StickySettings.GetAutoBurn(new AppSettingsStore());
            brandColor = AccentPalette.Brand(AccentPalette.CurrentTheme, dark);
            accent = ModernTheme.B(brandColor);
            ink = dark ? ModernTheme.B(Color.FromRgb(0xF0, 0xED, 0xE7)) : ModernTheme.B(Color.FromRgb(0x26, 0x24, 0x22));
            muted = dark ? ModernTheme.B(Color.FromRgb(0xA6, 0xAB, 0xB5)) : ModernTheme.B(Color.FromRgb(0x6E, 0x6A, 0x64));
            cardSecondary = dark ? new SolidColorBrush(Color.FromArgb(0x99, 0xFF, 0xFF, 0xFF)) : new SolidColorBrush(Color.FromArgb(0x99, 0x4A, 0x3E, 0x36));
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            Topmost = true;
            ResizeMode = ResizeMode.NoResize;
            SizeToContent = SizeToContent.Height;
            Width = Math.Min(workWidth, item.Kind == ClipKind.Image ? 468 : (item.Text ?? "").Length > 160 ? 468 : 348);
            MinWidth = Math.Min(220, Width);
            MinHeight = 110;
            MaxHeight = Math.Max(MinHeight, Math.Min(680, workHeight * 0.72));
            WindowStartupLocation = WindowStartupLocation.Manual;
            Title = "桌面置顶便利贴";

            frame = new Border
            {
                Margin = new Thickness(12),
                CornerRadius = new CornerRadius(14), BorderThickness = new Thickness(1),
                BorderBrush = ModernTheme.B(Color.FromArgb(0x66, brandColor.R, brandColor.G, brandColor.B)),
                Background = dark ? ModernTheme.B(Color.FromRgb(0x27, 0x2A, 0x32)) : ModernTheme.B(Color.FromRgb(0xF9, 0xF6, 0xF0)),
                Effect = new System.Windows.Media.Effects.DropShadowEffect
                {
                    Color = Colors.Black, BlurRadius = 18, ShadowDepth = 5, Direction = 270,
                    Opacity = dark ? 0.50 : 0.20
                },
                Child = root
            };
            shell.Children.Add(frame);
            AddResizeHandles(shell, workWidth);
            Content = shell;
            Closed += delegate
            {
                if (burnTick != null)
                {
                    CompositionTarget.Rendering -= burnTick;
                    burnTick = null;
                }
            };
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var header = new Grid { Background = Brushes.Transparent, Margin = new Thickness(12, 8, 12, 6) };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var burnButton = MakeButton("🔥 焚毁", BurnWhole);
            Grid.SetColumn(burnButton, 1);
            header.Children.Add(burnButton);
            var dragStrip = new Border
            {
                Background = Brushes.Transparent,
                Cursor = Cursors.SizeAll,
                Child = new TextBlock { Text = "📌 桌面置顶", Foreground = muted, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center }
            };
            dragStrip.MouseLeftButtonDown += MoveNote;
            Grid.SetColumn(dragStrip, 0);
            header.Children.Add(dragStrip);
            root.Children.Add(header);

            var body = new ScrollViewer { Content = rows, Margin = new Thickness(12, 0, 12, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            ModernTheme.Current().ApplyModernScrollBar(body);
            Grid.SetRow(body, 1);
            root.Children.Add(body);
            if (item.Kind == ClipKind.Image) AddImage();
            else RenderMode();

            var footer = new DockPanel { Background = Brushes.Transparent, Margin = new Thickness(12, 6, 12, 10) };
            if (item.Kind == ClipKind.Image && ocr != null && item.Png != null && item.Png.Length > 0 && WindowsOcr.IsAvailable)
                AddFooterButton(footer, "OCR", delegate { ocr(item); });
            if (item.Kind == ClipKind.Image && ocrRegion != null && item.Png != null && item.Png.Length > 0 && WindowsOcr.IsAvailable)
                AddFooterButton(footer, "OCR 选区", delegate { ocrRegion(item.Png); });
            AddFooterButton(footer, item.Kind == ClipKind.Image ? "复制图片" : originalLineCount > 1 ? "全部" : "复制", CopyAll);
            if (!item.Secret && item.PinGroup != PinboardStore.SecretGroupName && originalLineCount == 1 && CardActions.IsHttpLink(item.Text))
                AddFooterButton(footer, "打开链接", OpenLink);
            var lamp = new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(6, 3, 6, 3),
                Margin = new Thickness(4, 0, 4, 0),
                Cursor = Cursors.Hand,
                Background = new SolidColorBrush(localAutoBurn ? Color.FromArgb(0x22, 0xFF, 0x5A, 0x36) : Color.FromArgb(0x10, 0x00, 0x00, 0x00)),
                BorderBrush = new SolidColorBrush(localAutoBurn ? Color.FromArgb(0x78, 0xFF, 0x5A, 0x36) : Color.FromArgb(0x22, 0x00, 0x00, 0x00)),
                BorderThickness = new Thickness(0.7)
            };
            lampLabel = new TextBlock { FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = localAutoBurn ? accent : cardSecondary };
            lamp.Child = lampLabel;
            lamp.MouseLeftButtonUp += delegate { localAutoBurn = !localAutoBurn; UpdateBurnLamp(lamp); UpdateStatus(); };
            DockPanel.SetDock(lamp, Dock.Left);
            footer.Children.Add(lamp);
            if (item.Kind == ClipKind.Text)
            {
                var mode = BuildModeBar();
                DockPanel.SetDock(mode, Dock.Left);
                footer.Children.Add(mode);
            }
            status.Foreground = muted;
            status.VerticalAlignment = VerticalAlignment.Center;
            footer.Children.Add(status);
            Grid.SetRow(footer, 2);
            root.Children.Add(footer);
            UpdateBurnLamp(lamp);
            UpdateStatus();
        }

        void AddResizeHandles(Grid shell, double workWidth)
        {
            MaxWidth = Math.Max(MinWidth, workWidth);
            AddResizeHandle(shell, ResizeEdge.North, Cursors.SizeNS, HorizontalAlignment.Stretch, VerticalAlignment.Top, new Thickness(12, 0, 12, 0));
            AddResizeHandle(shell, ResizeEdge.South, Cursors.SizeNS, HorizontalAlignment.Stretch, VerticalAlignment.Bottom, new Thickness(12, 0, 12, 0));
            AddResizeHandle(shell, ResizeEdge.West, Cursors.SizeWE, HorizontalAlignment.Left, VerticalAlignment.Stretch, new Thickness(0, 12, 0, 12));
            AddResizeHandle(shell, ResizeEdge.East, Cursors.SizeWE, HorizontalAlignment.Right, VerticalAlignment.Stretch, new Thickness(0, 12, 0, 12));
            AddResizeHandle(shell, ResizeEdge.NorthWest, Cursors.SizeNWSE, HorizontalAlignment.Left, VerticalAlignment.Top, new Thickness(0));
            AddResizeHandle(shell, ResizeEdge.SouthEast, Cursors.SizeNWSE, HorizontalAlignment.Right, VerticalAlignment.Bottom, new Thickness(0));
            AddResizeHandle(shell, ResizeEdge.NorthEast, Cursors.SizeNESW, HorizontalAlignment.Right, VerticalAlignment.Top, new Thickness(0));
            AddResizeHandle(shell, ResizeEdge.SouthWest, Cursors.SizeNESW, HorizontalAlignment.Left, VerticalAlignment.Bottom, new Thickness(0));
        }

        void AddResizeHandle(Grid shell, ResizeEdge edge, Cursor cursor, HorizontalAlignment horizontal,
            VerticalAlignment vertical, Thickness margin)
        {
            var thumb = new Thumb
            {
                Width = edge == ResizeEdge.East || edge == ResizeEdge.West ? 10 : double.NaN,
                Height = edge == ResizeEdge.North || edge == ResizeEdge.South ? 10 : double.NaN,
                MinWidth = 10,
                MinHeight = 10,
                HorizontalAlignment = horizontal,
                VerticalAlignment = vertical,
                Margin = margin,
                Cursor = cursor,
                Background = Brushes.Transparent,
                Opacity = 0.01
            };
            if (edge == ResizeEdge.NorthWest || edge == ResizeEdge.NorthEast ||
                edge == ResizeEdge.SouthWest || edge == ResizeEdge.SouthEast)
            {
                thumb.Width = 14;
                thumb.Height = 14;
            }
            thumb.DragDelta += delegate(object sender, DragDeltaEventArgs e) { Resize(edge, e.HorizontalChange, e.VerticalChange); };
            shell.Children.Add(thumb);
        }

        void Resize(ResizeEdge edge, double dx, double dy)
        {
            SizeToContent = SizeToContent.Manual;
            double oldWidth = Math.Max(MinWidth, double.IsNaN(Width) ? ActualWidth : Width);
            double oldHeight = Math.Max(MinHeight, double.IsNaN(Height) ? ActualHeight : Height);
            double nextWidth = oldWidth;
            double nextHeight = oldHeight;
            if ((edge & ResizeEdge.West) != 0) nextWidth = oldWidth - dx;
            if ((edge & ResizeEdge.East) != 0) nextWidth = oldWidth + dx;
            if ((edge & ResizeEdge.North) != 0) nextHeight = oldHeight - dy;
            if ((edge & ResizeEdge.South) != 0) nextHeight = oldHeight + dy;
            nextWidth = Math.Max(MinWidth, Math.Min(MaxWidth, nextWidth));
            nextHeight = Math.Max(MinHeight, Math.Min(MaxHeight, nextHeight));
            if ((edge & ResizeEdge.West) != 0) Left += oldWidth - nextWidth;
            if ((edge & ResizeEdge.North) != 0) Top += oldHeight - nextHeight;
            Width = nextWidth;
            Height = nextHeight;
        }

        [Flags]
        enum ResizeEdge
        {
            North = 1,
            South = 2,
            West = 4,
            East = 8,
            NorthWest = North | West,
            NorthEast = North | East,
            SouthWest = South | West,
            SouthEast = South | East
        }

        void RenderMode()
        {
            rows.Children.Clear();
            tokenChips.Clear();
            tokens.Clear();
            if (noteMode == StickyNoteMode.Whole)
            {
                var whole = new TextBox
                {
                    Text = item.Text ?? "",
                    IsReadOnly = true,
                    BorderThickness = new Thickness(0),
                    Background = Brushes.Transparent,
                    Foreground = ink,
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 14,
                    TextWrapping = TextWrapping.Wrap,
                    AcceptsReturn = true,
                    Padding = new Thickness(3, 4, 3, 4)
                };
                rows.Children.Add(whole);
                return;
            }
            if (noteMode == StickyNoteMode.Explode)
            {
                BuildExplode();
                return;
            }
            foreach (var line in lines) AddLine(line);
        }

        Border BuildModeBar()
        {
            var host = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            string[] labels = { "逐行", "整段", "分词" };
            StickyNoteMode[] modes = { StickyNoteMode.Lines, StickyNoteMode.Whole, StickyNoteMode.Explode };
            for (int i = 0; i < labels.Length; i++)
            {
                int captured = i;
                var label = new TextBlock { Text = labels[i], FontSize = 10.5, VerticalAlignment = VerticalAlignment.Center };
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(9),
                    Padding = new Thickness(7, 3, 7, 3),
                    Margin = new Thickness(captured == 0 ? 0 : 2, 0, 0, 0),
                    Cursor = Cursors.Hand,
                    Child = label
                };
                Action paint = delegate
                {
                    bool active = noteMode == modes[captured];
                    pill.Background = active ? ModernTheme.B(brandColor) : Brushes.Transparent;
                    label.Foreground = active ? ModernTheme.B(AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, ModernTheme.SystemIsDark())) : muted;
                    label.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                };
                pill.MouseLeftButtonUp += delegate
                {
                    noteMode = modes[captured];
                    RenderMode();
                    paint();
                };
                paint();
                host.Children.Add(pill);
            }
            return new Border
            {
                CornerRadius = new CornerRadius(11),
                Background = new SolidColorBrush(Color.FromArgb(0x12, brandColor.R, brandColor.G, brandColor.B)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(0x55, brandColor.R, brandColor.G, brandColor.B)),
                BorderThickness = new Thickness(0.8),
                Padding = new Thickness(2),
                Margin = new Thickness(4, 0, 4, 0),
                Child = host
            };
        }

        void BuildExplode()
        {
            characterTokens = false;
            tokens.AddRange(TextTokenizer.Tokenize(item.Text ?? "", characterTokens));
            var tools = new DockPanel { Margin = new Thickness(0, 0, 0, 7) };
            var switcher = new Border
            {
                CornerRadius = new CornerRadius(9),
                Background = new SolidColorBrush(Color.FromArgb(0x18, brandColor.R, brandColor.G, brandColor.B)),
                Padding = new Thickness(2),
                Child = new StackPanel { Orientation = Orientation.Horizontal }
            };
            var switchHost = (StackPanel)switcher.Child;
            AddTokenModeButton(switchHost, "词", false);
            AddTokenModeButton(switchHost, "字", true);
            DockPanel.SetDock(switcher, Dock.Left);
            tools.Children.Add(switcher);

            var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            AddSmallPill(actions, "全选", delegate { SetAllTokens(true); });
            AddSmallPill(actions, "清空", delegate { SetAllTokens(false); });
            AddSmallPill(actions, "复制已选 (0)", delegate { CopySelectedTokens(); });
            AddSmallPill(actions, IsPolaCastInstalled() ? "🔊 拍立播" : "🔊 系统朗读", delegate { SpeakSelectedTokens(); });
            DockPanel.SetDock(actions, Dock.Right);
            tools.Children.Add(actions);
            rows.Children.Add(tools);

            var wrap = new WrapPanel { Orientation = Orientation.Horizontal };
            for (int i = 0; i < tokens.Count; i++)
            {
                var chip = MakeTokenChip(i);
                tokenChips.Add(chip);
                wrap.Children.Add(chip);
            }
            wrap.MouseLeftButtonUp += delegate { paintingTokens = false; wrap.ReleaseMouseCapture(); };
            rows.Children.Add(wrap);
        }

        void AddTokenModeButton(StackPanel host, string label, bool character)
        {
            var tb = new TextBlock { Text = label, FontSize = 10.5, Foreground = character == characterTokens ? accent : muted };
            var pill = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(7, 3, 7, 3), Cursor = Cursors.Hand, Child = tb };
            pill.MouseLeftButtonUp += delegate
            {
                characterTokens = character;
                RenderMode();
            };
            host.Children.Add(pill);
        }

        void AddSmallPill(Panel host, string label, Action action)
        {
            var pill = new Border
            {
                CornerRadius = new CornerRadius(9),
                Background = new SolidColorBrush(Color.FromArgb(0x18, brandColor.R, brandColor.G, brandColor.B)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(0x45, brandColor.R, brandColor.G, brandColor.B)),
                BorderThickness = new Thickness(0.7),
                Padding = new Thickness(6, 3, 6, 3),
                Margin = new Thickness(3, 0, 0, 0),
                Cursor = Cursors.Hand,
                Child = new TextBlock { Text = label, FontSize = 9.5, Foreground = accent }
            };
            pill.MouseLeftButtonUp += delegate { if (action != null) action(); };
            host.Children.Add(pill);
        }

        Border MakeTokenChip(int index)
        {
            var chip = new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = new SolidColorBrush(Color.FromArgb(0x12, brandColor.R, brandColor.G, brandColor.B)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(0x44, brandColor.R, brandColor.G, brandColor.B)),
                BorderThickness = new Thickness(0.7),
                Padding = new Thickness(7, 4, 7, 4),
                Margin = new Thickness(0, 0, 4, 4),
                Cursor = Cursors.Hand,
                Tag = false,
                Child = new TextBlock { Text = tokens[index], FontSize = 12.5, Foreground = ink }
            };
            chip.MouseLeftButtonDown += delegate(object sender, MouseButtonEventArgs e)
            {
                paintingTokens = true;
                paintTokenValue = !((bool)chip.Tag);
                SetToken(index, paintTokenValue);
                chip.CaptureMouse();
                e.Handled = true;
            };
            chip.MouseEnter += delegate { if (paintingTokens) SetToken(index, paintTokenValue); };
            chip.MouseMove += delegate { if (paintingTokens && Mouse.LeftButton == MouseButtonState.Pressed) SetToken(index, paintTokenValue); };
            chip.MouseLeftButtonUp += delegate { paintingTokens = false; chip.ReleaseMouseCapture(); };
            return chip;
        }

        void SetToken(int index, bool selectedValue)
        {
            if (index < 0 || index >= tokenChips.Count) return;
            var chip = tokenChips[index];
            chip.Tag = selectedValue;
            chip.Background = selectedValue
                ? new SolidColorBrush(Color.FromArgb(0xA8, brandColor.R, brandColor.G, brandColor.B))
                : new SolidColorBrush(Color.FromArgb(0x12, brandColor.R, brandColor.G, brandColor.B));
            var text = chip.Child as TextBlock;
            if (text != null) text.Foreground = selectedValue
                ? ModernTheme.B(AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, ModernTheme.SystemIsDark())) : ink;
        }

        void SetAllTokens(bool selectedValue)
        {
            for (int i = 0; i < tokenChips.Count; i++) SetToken(i, selectedValue);
        }

        List<string> SelectedTokens()
        {
            var result = new List<string>();
            for (int i = 0; i < tokenChips.Count; i++)
                if ((bool)tokenChips[i].Tag) result.Add(tokens[i]);
            return result;
        }

        void CopySelectedTokens()
        {
            List<string> selected = SelectedTokens();
            if (selected.Count == 0) return;
            CopyText(TextTokenizer.SmartJoin(selected));
        }

        static object sapiVoice;

        static bool IsPolaCastInstalled()
        {
            try
            {
                using (RegistryKey hkcu = Registry.CurrentUser.OpenSubKey(@"Software\Classes\polacast"))
                {
                    if (hkcu != null) return true;
                }
                using (RegistryKey hkcr = Registry.ClassesRoot.OpenSubKey("polacast"))
                {
                    if (hkcr != null) return true;
                }
            }
            catch
            {
            }
            return false;
        }

        static bool SpeakWithWindowsSapi(string text)
        {
            try
            {
                if (sapiVoice == null)
                {
                    Type t = Type.GetTypeFromProgID("SAPI.SpVoice");
                    if (t == null) return false;
                    sapiVoice = Activator.CreateInstance(t);
                }
                // 3 = SVSFlagsAsync (1) | SVSFPurgeBeforeSpeak (2)
                sapiVoice.GetType().InvokeMember("Speak", BindingFlags.InvokeMethod, null, sapiVoice, new object[] { text, 3 });
                return true;
            }
            catch
            {
                return false;
            }
        }

        void SpeakSelectedTokens()
        {
            string text = TextTokenizer.SmartJoin(SelectedTokens());
            if (string.IsNullOrEmpty(text)) text = item.Text ?? "";
            if (string.IsNullOrEmpty(text)) return;
            if (IsPolaCastInstalled())
            {
                try
                {
                    Process.Start(new ProcessStartInfo("polacast://speak?text=" + Uri.EscapeDataString(text)) { UseShellExecute = true });
                    status.Text = "已发送到拍立播朗读";
                    return;
                }
                catch (System.ComponentModel.Win32Exception)
                {
                }
            }
            if (SpeakWithWindowsSapi(text))
            {
                status.Text = "正在系统朗读";
            }
            else
            {
                status.Text = "当前系统无可用语音引擎";
            }
        }

        void AddFooterButton(DockPanel panel, string label, Action action)
        {
            var button = MakeButton(label, action);
            DockPanel.SetDock(button, Dock.Right);
            panel.Children.Add(button);
        }

        Button MakeButton(string text, Action action)
        {
            var button = new Button
            {
                Content = text,
                Foreground = accent,
                Background = new SolidColorBrush(Color.FromArgb(0x14, brandColor.R, brandColor.G, brandColor.B)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(0x55, brandColor.R, brandColor.G, brandColor.B)),
                BorderThickness = new Thickness(0.8),
                Padding = new Thickness(8, 3, 8, 3),
                Margin = new Thickness(3, 0, 0, 0),
                Cursor = Cursors.Hand
            };
            var template = new ControlTemplate(typeof(Button));
            var border = new FrameworkElementFactory(typeof(Border));
            border.SetValue(Border.CornerRadiusProperty, new CornerRadius(9));
            border.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Button.BackgroundProperty));
            border.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Button.BorderBrushProperty));
            border.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Button.BorderThicknessProperty));
            border.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Button.PaddingProperty));
            var content = new FrameworkElementFactory(typeof(ContentPresenter));
            content.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            content.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            border.AppendChild(content);
            template.VisualTree = border;
            button.Template = template;
            button.Click += delegate { if (!animating) action(); };
            return button;
        }

        void AddImage()
        {
            if (item.Png == null || item.Png.Length == 0) return;
            try
            {
                using (var stream = new MemoryStream(item.Png))
                {
                    var bitmap = new BitmapImage();
                    bitmap.BeginInit();
                    bitmap.CacheOption = BitmapCacheOption.OnLoad;
                    bitmap.StreamSource = stream;
                    bitmap.EndInit();
                    bitmap.Freeze();
                    rows.Children.Add(new Image { Source = bitmap, MaxWidth = 460, MaxHeight = 420, Stretch = Stretch.Uniform });
                }
            }
            catch (NotSupportedException) { }
            catch (FileFormatException) { }
        }

        void AddLine(SecretLine line)
        {
            var row = new Grid { Margin = new Thickness(0, 2, 0, 2) };
            var content = new DockPanel { Background = Brushes.Transparent };
            if (lines.Count > 1 || line.Label != null)
            {
                var copy = MakeButton("复制", delegate { CopyLine(line, row); });
                DockPanel.SetDock(copy, Dock.Right);
                copy.VerticalAlignment = VerticalAlignment.Top;
                content.Children.Add(copy);
            }
            content.Children.Add(new TextBlock { Text = line.RawLine, TextWrapping = TextWrapping.Wrap, Foreground = ink, FontSize = 14, Padding = new Thickness(3, 4, 3, 4) });
            row.Children.Add(content);
            rows.Children.Add(row);
        }

        void MoveNote(object sender, MouseButtonEventArgs e)
        {
            if (animating || e.LeftButton != MouseButtonState.Pressed) return;
            try { DragMove(); }
            catch (InvalidOperationException) { }
        }

        bool AutoBurn { get { return localAutoBurn; } }

        void UpdateBurnLamp(Border lamp)
        {
            lampLabel.Text = localAutoBurn && originalLineCount > 1 ? "● 逐行即焚 · 剩 " + burn.Remaining + " 项" : (localAutoBurn ? "● 逐行即焚" : (originalLineCount > 1 ? "○ 逐行即焚" : "○ 复制即焚"));
            lampLabel.Foreground = localAutoBurn ? accent : cardSecondary;
            lamp.Background = new SolidColorBrush(localAutoBurn ? Color.FromArgb(0x22, brandColor.R, brandColor.G, brandColor.B) : Color.FromArgb(0x10, 0x00, 0x00, 0x00));
            lamp.BorderBrush = new SolidColorBrush(localAutoBurn ? Color.FromArgb(0x78, brandColor.R, brandColor.G, brandColor.B) : Color.FromArgb(0x22, 0x00, 0x00, 0x00));
        }

        void UpdateStatus()
        {
            status.Text = "始终置顶";
        }

        bool CopyText(string value)
        {
            bool concealed = item.Secret || item.PinGroup == PinboardStore.SecretGroupName;
            return SecureClipboard.WriteText(value, concealed, concealed ? SecretCopyPolicy.BurnSeconds : 0);
        }

        void CopyLine(SecretLine line, Grid row)
        {
            if (!CopyText(line.CopyValue)) return;
            var outcome = burn.OnCopied(AutoBurn, false);
            UpdateBurnLampFromCopy();
            if (outcome == StickyBurnOutcome.Whole) BurnWhole();
            else if (outcome == StickyBurnOutcome.Line)
            {
                animating = true;
                lines.Remove(line);
                UpdateStatus();
                AnimateBurn(row, row, delegate { rows.Children.Remove(row); animating = false; });
            }
        }

        void UpdateBurnLampFromCopy()
        {
            if (lampLabel == null) return;
            lampLabel.Text = localAutoBurn && originalLineCount > 1 ? "● 逐行即焚 · 剩 " + burn.Remaining + " 项" : (localAutoBurn ? "● 逐行即焚" : (originalLineCount > 1 ? "○ 逐行即焚" : "○ 复制即焚"));
        }

        void CopyAll()
        {
            bool copied;
            if (item.Kind == ClipKind.Image) copied = SecureClipboard.WriteImage(item.Png, item.Secret);
            else if (originalLineCount == 1) copied = CopyText(lines[0].CopyValue);
            else copied = CopyText(lines.Count == originalLineCount
                ? item.Text : string.Join("\n", lines.ConvertAll(line => line.RawLine)));
            if (copied && burn.OnCopied(AutoBurn, true) == StickyBurnOutcome.Whole) BurnWhole();
        }

        void OpenLink()
        {
            try { Process.Start(new ProcessStartInfo(item.Text.Trim()) { UseShellExecute = true }); }
            catch (System.ComponentModel.Win32Exception) { status.Text = "无法打开链接"; }
        }

        void BurnWhole()
        {
            if (animating) return;
            animating = true;
            try
            {
                float seed = (float)(1.15 + burnRng.NextDouble() * 88.0);
                burnEngine = PaperBurnEngine.CreateFromVisual(frame, seed);
            }
            catch (Exception)
            {
                burnEngine = null;
            }
            if (burnEngine == null)
            {
                AnimateBurn(root, frame, Close);
                return;
            }

            // Disable hit-testing and replace live card with 60fps 2D FBM burning paper overlay
            IsHitTestVisible = false;
            var scale = new ScaleTransform(1.0, 1.0);
            var drift = new TranslateTransform(0.0, 0.0);
            var tg = new TransformGroup();
            tg.Children.Add(scale);
            tg.Children.Add(drift);

            burnOverlay = new Image
            {
                Source = burnEngine.Bitmap,
                Stretch = Stretch.Fill,
                Margin = frame.Margin,
                Width = frame.ActualWidth,
                Height = frame.ActualHeight,
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Top,
                IsHitTestVisible = false,
                RenderTransformOrigin = new Point(0.5, 0.15),
                RenderTransform = tg
            };
            RenderOptions.SetBitmapScalingMode(burnOverlay, BitmapScalingMode.Linear);
            shell.Children.Add(burnOverlay);
            frame.Visibility = Visibility.Hidden;

            burnStartUtc = DateTime.UtcNow;
            burnTick = delegate
            {
                double elapsed = (DateTime.UtcNow - burnStartUtc).TotalSeconds;
                float progress = (float)Math.Max(0.0, Math.Min(1.0, elapsed / PaperBurnEngine.DurationSeconds));
                try
                {
                    burnEngine.RenderFrame(progress, (float)elapsed);
                    double sc = 1.0 - 0.035 * progress;
                    scale.ScaleX = sc;
                    scale.ScaleY = sc;
                    drift.Y = -7.0 * progress;
                }
                catch (Exception)
                {
                    progress = 1.0f;
                }
                if (progress >= 1.0f)
                {
                    if (burnTick != null)
                    {
                        CompositionTarget.Rendering -= burnTick;
                        burnTick = null;
                    }
                    try { Close(); } catch (Exception) { }
                }
            };
            CompositionTarget.Rendering += burnTick;
        }

        static void AnimateBurn(Grid target, FrameworkElement surface, Action done)
        {
            var duration = TimeSpan.FromMilliseconds(BurnMilliseconds);
            var glow = new LinearGradientBrush { StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5) };
            glow.GradientStops.Add(new GradientStop(Colors.Transparent, 0));
            glow.GradientStops.Add(new GradientStop(Color.FromArgb(210, 242, 74, 34), 0.5));
            glow.GradientStops.Add(new GradientStop(Colors.Transparent, 1));
            var sweep = new TranslateTransform(-1, 0);
            glow.RelativeTransform = sweep;
            var ember = new Border { Background = glow, IsHitTestVisible = false };
            Grid.SetRowSpan(ember, Math.Max(1, target.RowDefinitions.Count));
            target.Children.Add(ember);
            sweep.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(-1, 1, duration));
            var scale = new ScaleTransform(1, 1);
            surface.RenderTransform = scale;
            surface.RenderTransformOrigin = new Point(0.5, 0.5);
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(1, 0.97, duration));
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(1, 0.9, duration));
            var fade = new DoubleAnimation(1, 0, duration);
            fade.Completed += delegate { done(); };
            surface.BeginAnimation(UIElement.OpacityProperty, fade);
        }
    }
}
