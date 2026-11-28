using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Windows;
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
        readonly ClipItem item;
        readonly List<SecretLine> lines;
        readonly StickyBurnState burn;
        readonly int originalLineCount;
        readonly FrameworkElement frame;
        readonly Grid root = new Grid();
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

        public FloatingStickyNoteWindow(ClipItem item, bool dark, double workHeight, double workWidth, Action<ClipItem> ocr)
        {
            this.item = item;
            lines = SecretLineParser.Parse(item.Text);
            originalLineCount = lines.Count;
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
            ResizeMode = ResizeMode.CanResizeWithGrip;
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
            frame.MouseLeftButtonDown += MoveNote;
            Content = frame;
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var header = new DockPanel { Background = Brushes.Transparent, Margin = new Thickness(12, 8, 12, 6) };
            var burnButton = MakeButton("🔥 焚毁", BurnWhole);
            DockPanel.SetDock(burnButton, Dock.Right);
            header.Children.Add(burnButton);
            header.Children.Add(new TextBlock { Text = "📌 桌面置顶", Foreground = muted, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
            root.Children.Add(header);

            var body = new ScrollViewer { Content = rows, Margin = new Thickness(12, 0, 12, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            Grid.SetRow(body, 1);
            root.Children.Add(body);
            if (item.Kind == ClipKind.Image) AddImage();
            else foreach (var line in lines) AddLine(line);

            var footer = new DockPanel { Background = Brushes.Transparent, Margin = new Thickness(12, 6, 12, 10) };
            var grip = new Thumb { Width = 16, Height = 16, Cursor = Cursors.SizeNWSE, Margin = new Thickness(4, 0, 0, 0) };
            var gripMark = new FrameworkElementFactory(typeof(TextBlock));
            gripMark.SetValue(TextBlock.TextProperty, "◢");
            gripMark.SetValue(TextBlock.ForegroundProperty, muted);
            grip.Template = new ControlTemplate(typeof(Thumb)) { VisualTree = gripMark };
            grip.DragDelta += (s, e) =>
            {
                double height = ActualHeight;
                SizeToContent = SizeToContent.Manual;
                Width = Math.Max(MinWidth, Width + e.HorizontalChange);
                Height = Math.Max(MinHeight, Math.Min(MaxHeight, height + e.VerticalChange));
            };
            DockPanel.SetDock(grip, Dock.Right);
            footer.Children.Add(grip);
            if (item.Kind == ClipKind.Image && ocr != null && item.Png != null && item.Png.Length > 0 && WindowsOcr.IsAvailable)
                AddFooterButton(footer, "OCR", delegate { ocr(item); });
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
            lampLabel = new TextBlock { FontSize = 8.5, FontWeight = FontWeights.SemiBold, Foreground = localAutoBurn ? accent : cardSecondary };
            lamp.Child = lampLabel;
            lamp.MouseLeftButtonUp += delegate { localAutoBurn = !localAutoBurn; UpdateBurnLamp(lamp); UpdateStatus(); };
            DockPanel.SetDock(lamp, Dock.Left);
            footer.Children.Add(lamp);
            status.Foreground = muted;
            status.VerticalAlignment = VerticalAlignment.Center;
            footer.Children.Add(status);
            Grid.SetRow(footer, 2);
            root.Children.Add(footer);
            UpdateBurnLamp(lamp);
            UpdateStatus();
        }

        void AddFooterButton(DockPanel panel, string label, Action action)
        {
            var button = MakeButton(label, action);
            DockPanel.SetDock(button, Dock.Right);
            panel.Children.Add(button);
        }

        Button MakeButton(string text, Action action)
        {
            var button = new Button { Content = text, Foreground = accent, Background = Brushes.Transparent, BorderBrush = Brushes.Transparent, Padding = new Thickness(5, 2, 5, 2) };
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
            AnimateBurn(root, frame, Close);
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
