using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace PolaClip
{
    sealed class ImageOcrOverlayWindow : Window
    {
        readonly IList<OcrRegion> regions;
        readonly Action<string> onExplode;
        readonly Action<string> onCopy;
        readonly Canvas canvas = new Canvas();
        readonly TextBlock selectionLabel = new TextBlock();
        readonly HashSet<int> selected = new HashSet<int>();
        readonly List<Border> regionBoxes = new List<Border>();
        Point dragStart;
        bool dragging;
        double scale = 1;

        public ImageOcrOverlayWindow(byte[] png, IList<OcrRegion> regions, Action<string> onExplode, Action<string> onCopy)
        {
            this.regions = regions ?? new List<OcrRegion>();
            this.onExplode = onExplode;
            this.onCopy = onCopy;
            Title = "图片文字选区";
            Width = 720;
            Height = 540;
            MinWidth = 520;
            MinHeight = 360;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            Topmost = true;

            var theme = ModernTheme.Current();
            var root = new Grid
            {
                Background = ModernTheme.B(theme.Canvas),
                Margin = new Thickness(12)
            };
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var imageHost = new Border
            {
                Background = ModernTheme.B(theme.Card),
                BorderBrush = ModernTheme.B(theme.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(10),
                Child = BuildImageSurface(png, theme)
            };
            root.Children.Add(imageHost);

            var footer = new Grid { Margin = new Thickness(0, 10, 0, 0) };
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            selectionLabel.Text = "拖选 OCR 区域 · 复杂排版建议核对";
            selectionLabel.Foreground = ModernTheme.B(theme.TextSecondary);
            selectionLabel.VerticalAlignment = VerticalAlignment.Center;
            footer.Children.Add(selectionLabel);
            var copy = theme.SecondaryButton("📋 复制选区", delegate
            {
                string text = SelectedText();
                if (!string.IsNullOrEmpty(text) && onCopy != null) onCopy(text);
            }, 32);
            copy.Margin = new Thickness(8, 0, 0, 0);
            Grid.SetColumn(copy, 1);
            footer.Children.Add(copy);
            var explode = theme.PrimaryButton("💥 分词炸开", delegate
            {
                string text = SelectedText();
                if (!string.IsNullOrEmpty(text) && onExplode != null) onExplode(text);
            }, 32);
            explode.Margin = new Thickness(8, 0, 0, 0);
            Grid.SetColumn(explode, 2);
            footer.Children.Add(explode);
            Grid.SetRow(footer, 1);
            root.Children.Add(footer);

            var shell = new Border
            {
                CornerRadius = new CornerRadius(16),
                Background = ModernTheme.B(theme.Canvas),
                BorderBrush = ModernTheme.B(theme.Border),
                BorderThickness = new Thickness(1),
                Child = root
            };
            Content = shell;
            SourceInitialized += delegate { Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle); };
            MouseLeftButtonDown += delegate { try { DragMove(); } catch (InvalidOperationException) { } };
        }

        FrameworkElement BuildImageSurface(byte[] png, ModernTheme theme)
        {
            if (png == null || png.Length == 0) return new TextBlock { Text = "图片无效", Foreground = ModernTheme.B(theme.TextMuted) };
            var image = new BitmapImage();
            using (var stream = new MemoryStream(png))
            {
                image.BeginInit();
                image.CacheOption = BitmapCacheOption.OnLoad;
                image.StreamSource = stream;
                image.EndInit();
                image.Freeze();
            }
            scale = Math.Min(1.0, Math.Min(650.0 / Math.Max(1, image.PixelWidth), 390.0 / Math.Max(1, image.PixelHeight)));
            double width = Math.Max(1, image.PixelWidth * scale);
            double height = Math.Max(1, image.PixelHeight * scale);
            var host = new Grid { Width = width, Height = height, ClipToBounds = true };
            host.Children.Add(new Image { Source = image, Stretch = Stretch.Fill });
            canvas.Width = width;
            canvas.Height = height;
            canvas.Background = Brushes.Transparent;
            canvas.MouseLeftButtonDown += OnCanvasMouseDown;
            canvas.MouseMove += OnCanvasMouseMove;
            canvas.MouseLeftButtonUp += OnCanvasMouseUp;
            host.Children.Add(canvas);
            for (int i = 0; i < regions.Count; i++)
            {
                var r = regions[i];
                var box = new Border
                {
                    BorderBrush = ModernTheme.B(Color.FromArgb(0xAA, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                    BorderThickness = new Thickness(1),
                    Background = ModernTheme.B(Color.FromArgb(0x18, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                    IsHitTestVisible = false
                };
                Canvas.SetLeft(box, r.X * scale);
                Canvas.SetTop(box, r.Y * scale);
                box.Width = Math.Max(2, r.Width * scale);
                box.Height = Math.Max(2, r.Height * scale);
                canvas.Children.Add(box);
                regionBoxes.Add(box);
            }
            return host;
        }

        void OnCanvasMouseDown(object sender, MouseButtonEventArgs e)
        {
            dragStart = e.GetPosition(canvas);
            dragging = true;
            selected.Clear();
            PaintSelected(dragStart, dragStart);
            canvas.CaptureMouse();
            e.Handled = true;
        }

        void OnCanvasMouseMove(object sender, MouseEventArgs e)
        {
            if (!dragging || e.LeftButton != MouseButtonState.Pressed) return;
            PaintSelected(dragStart, e.GetPosition(canvas));
        }

        void OnCanvasMouseUp(object sender, MouseButtonEventArgs e)
        {
            if (!dragging) return;
            dragging = false;
            canvas.ReleaseMouseCapture();
            PaintSelected(dragStart, e.GetPosition(canvas));
            e.Handled = true;
        }

        void PaintSelected(Point a, Point b)
        {
            double left = Math.Min(a.X, b.X);
            double top = Math.Min(a.Y, b.Y);
            double right = Math.Max(a.X, b.X);
            double bottom = Math.Max(a.Y, b.Y);
            if (right - left < 4 && bottom - top < 4)
            {
                int hit = HitRegion(a);
                if (hit >= 0) selected.Add(hit);
            }
            else
            {
                selected.Clear();
                for (int i = 0; i < regions.Count; i++)
                {
                    OcrRegion r = regions[i];
                    double x = r.X * scale;
                    double y = r.Y * scale;
                    double w = r.Width * scale;
                    double h = r.Height * scale;
                    if (x < right && x + w > left && y < bottom && y + h > top) selected.Add(i);
                }
            }
            for (int i = 0; i < regionBoxes.Count; i++)
            {
                bool on = selected.Contains(i);
                regionBoxes[i].Background = on
                    ? ModernTheme.B(Color.FromArgb(0x78, 0xFF, 0x5A, 0x36))
                    : Brushes.Transparent;
                regionBoxes[i].BorderThickness = new Thickness(on ? 2 : 1);
            }
            selectionLabel.Text = selected.Count == 0 ? "拖选 OCR 区域" : "已选 " + selected.Count + " 个区域";
        }

        int HitRegion(Point point)
        {
            for (int i = 0; i < regions.Count; i++)
            {
                OcrRegion r = regions[i];
                double x = r.X * scale;
                double y = r.Y * scale;
                if (point.X >= x && point.X <= x + r.Width * scale &&
                    point.Y >= y && point.Y <= y + r.Height * scale) return i;
            }
            return -1;
        }

        string SelectedText()
        {
            return TextTokenizer.SmartJoin(selected.OrderBy(i => i).Select(i => regions[i].Text));
        }
    }
}
