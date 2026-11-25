using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace PolaClip
{
    /// Colors for the warm-archival (light) and charcoal (dark) paper.
    sealed class Theme
    {
        public bool Dark;
        public Color Panel, PanelEdge, Paper, PaperEdge, Ink, Muted, Rule, Table;

        public static bool SystemIsDark()
        {
            try
            {
                using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    object v = k == null ? null : k.GetValue("AppsUseLightTheme");
                    return v is int && (int)v == 0;
                }
            }
            catch (Exception) { return false; }
        }

        public static Theme Current()
        {
            bool dark = SystemIsDark();
            return dark
                ? new Theme
                {
                    Dark = true,
                    Panel = Color.FromArgb(0xF0, 0x1B, 0x1A, 0x18), PanelEdge = Color.FromArgb(0x55, 0xFF, 0xFF, 0xFF),
                    Paper = Color.FromRgb(0x2B, 0x2A, 0x28), PaperEdge = Color.FromRgb(0x3A, 0x38, 0x35),
                    Ink = Color.FromRgb(0xED, 0xE8, 0xDE), Muted = Color.FromRgb(0xA3, 0x9C, 0x8E),
                    Rule = Color.FromRgb(0x3F, 0x4B, 0x63), Table = Color.FromRgb(0x1B, 0x1A, 0x18)
                }
                : new Theme
                {
                    Dark = false,
                    Panel = Color.FromArgb(0xEE, 0xE9, 0xE2, 0xD3), PanelEdge = Color.FromArgb(0x99, 0xFF, 0xFF, 0xFF),
                    Paper = Color.FromRgb(0xF7, 0xF4, 0xEE), PaperEdge = Color.FromRgb(0xE4, 0xDD, 0xCF),
                    Ink = Color.FromRgb(0x2A, 0x27, 0x23), Muted = Color.FromRgb(0x7A, 0x73, 0x65),
                    Rule = Color.FromRgb(0xB8, 0xC6, 0xDE), Table = Color.FromRgb(0xE9, 0xE2, 0xD3)
                };
        }
    }

    /// The film sprocket strip along a card's left edge: a color-coded band with punched holes.
    sealed class SprocketStrip : FrameworkElement
    {
        readonly Brush band;
        readonly Brush hole;
        readonly bool outline;

        public SprocketStrip(Color stripColor, Color holeColor)
        {
            band = new SolidColorBrush(stripColor);
            hole = new SolidColorBrush(holeColor);
            outline = stripColor == Colors.White;
            Width = 15;
            SnapsToDevicePixels = true;
        }

        protected override void OnRender(DrawingContext dc)
        {
            dc.DrawRectangle(band, null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (outline)
                dc.DrawLine(new Pen(new SolidColorBrush(Color.FromRgb(0xC9, 0xC2, 0xB4)), 1), new Point(ActualWidth - 0.5, 0), new Point(ActualWidth - 0.5, ActualHeight));
            for (double y = 6; y + 8 <= ActualHeight - 4; y += 15)
                dc.DrawRoundedRectangle(hole, null, new Rect((ActualWidth - 6) / 2, y, 6, 8), 1.6, 1.6);
        }
    }

    /// Builds the Polaroid-style card for one ClipItem and wires click / drag / reveal behaviour.
    sealed class CardFactory
    {
        readonly Theme theme;
        readonly Action<ClipItem, FrameworkElement> onCopy;
        readonly Action<ClipItem> onSendMenu;
        readonly Action<bool> onDragState;
        readonly Dictionary<long, DateTime> revealed = new Dictionary<long, DateTime>();
        readonly HashSet<long> developed = new HashSet<long>();
        public const double SecretRevealSeconds = 3;

        public CardFactory(Theme theme, Action<ClipItem, FrameworkElement> onCopy, Action<ClipItem> onSendMenu, Action<bool> onDragState)
        {
            this.theme = theme;
            this.onCopy = onCopy;
            this.onSendMenu = onSendMenu;
            this.onDragState = onDragState;
        }

        static SolidColorBrush B(Color c) { return new SolidColorBrush(c); }

        public FrameworkElement Build(ClipItem item, int index, bool animateIn)
        {
            double tilt = index % 2 == 0 ? -1.5 : 1.5;
            var rot = new RotateTransform(tilt);
            var lift = new TranslateTransform(0, 0);
            var tg = new TransformGroup();
            tg.Children.Add(rot);
            tg.Children.Add(lift);

            var card = new Border
            {
                Background = B(theme.Paper),
                BorderBrush = B(theme.PaperEdge),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(3),
                Margin = new Thickness(10, 6, 10, 12),
                RenderTransform = tg,
                RenderTransformOrigin = new Point(0.5, 0.5),
                Effect = new DropShadowEffect { BlurRadius = 12, ShadowDepth = 2, Opacity = theme.Dark ? 0.55 : 0.28, Color = Colors.Black },
                Cursor = Cursors.Hand,
                SnapsToDevicePixels = true
            };

            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var strip = new SprocketStrip(DeviceStyle.Strip(item.Platform, item.Device), theme.Table);
            Grid.SetColumn(strip, 0);
            grid.Children.Add(strip);

            var body = new StackPanel { Margin = new Thickness(9, 8, 9, 4) };
            Grid.SetColumn(body, 1);
            grid.Children.Add(body);

            FrameworkElement photo = BuildPhoto(item);
            body.Children.Add(photo);
            body.Children.Add(BuildCaption(item));

            // the "✓ COPIED" ink stamp
            var stamp = new Border
            {
                BorderBrush = B(Color.FromRgb(0xC0, 0x39, 0x2B)),
                BorderThickness = new Thickness(2),
                CornerRadius = new CornerRadius(4),
                Background = B(Color.FromArgb(0xD8, theme.Paper.R, theme.Paper.G, theme.Paper.B)),
                Padding = new Thickness(10, 3, 10, 3),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = new RotateTransform(-9),
                Opacity = 0,
                IsHitTestVisible = false,
                Child = new TextBlock
                {
                    Text = "✓ COPIED", FontFamily = new FontFamily("Consolas"), FontWeight = FontWeights.Bold, FontSize = 16,
                    Foreground = B(Color.FromRgb(0xC0, 0x39, 0x2B))
                }
            };
            Grid.SetColumnSpan(stamp, 2);
            grid.Children.Add(stamp);
            card.Child = grid;
            card.Tag = new CardState { Item = item, Stamp = stamp, Photo = photo };

            // --- hover: straighten and lift 4 dip
            card.MouseEnter += delegate
            {
                rot.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(0, TimeSpan.FromMilliseconds(120)));
                lift.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(-4, TimeSpan.FromMilliseconds(120)));
            };
            card.MouseLeave += delegate
            {
                rot.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(tilt, TimeSpan.FromMilliseconds(160)));
                lift.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(0, TimeSpan.FromMilliseconds(160)));
            };

            // --- click = copy (a drag past the system threshold = drag out instead)
            Point? down = null;
            card.MouseLeftButtonDown += (s, e) => { down = e.GetPosition(card); };
            card.MouseMove += (s, e) =>
            {
                if (e.LeftButton != MouseButtonState.Pressed || down == null) return;
                Point p = e.GetPosition(card);
                if (Math.Abs(p.X - down.Value.X) < SystemParameters.MinimumHorizontalDragDistance &&
                    Math.Abs(p.Y - down.Value.Y) < SystemParameters.MinimumVerticalDragDistance) return;
                down = null;
                StartDrag(item, card);
            };
            card.MouseLeftButtonUp += (s, e) =>
            {
                if (down == null) return;
                down = null;
                OnClick(item, card);
            };
            card.MouseRightButtonUp += (s, e) => { e.Handled = true; if (onSendMenu != null) onSendMenu(item); };

            if (animateIn) PlayDevelop(item, card, photo, index);
            return card;
        }

        sealed class CardState
        {
            public ClipItem Item;
            public Border Stamp;
            public FrameworkElement Photo;
        }

        // ------------------------------------------------------------------ photo area

        FrameworkElement BuildPhoto(ClipItem item)
        {
            if (item.Kind == ClipKind.Image) return BuildImage(item);
            if (item.Secret) return BuildSecret(item);
            if (item.IsLink) return BuildLink(item);
            return BuildText(item);
        }

        FrameworkElement BuildImage(ClipItem item)
        {
            var box = new Border { Background = B(theme.Dark ? Color.FromRgb(0x1E, 0x1D, 0x1B) : Color.FromRgb(0xCF, 0xC7, 0xB6)), CornerRadius = new CornerRadius(2), MinHeight = 90, MaxHeight = 230 };
            try
            {
                var bi = new BitmapImage();
                bi.BeginInit();
                bi.CacheOption = BitmapCacheOption.OnLoad;
                bi.DecodePixelWidth = 640;
                bi.StreamSource = new MemoryStream(item.Png);
                bi.EndInit();
                bi.Freeze();
                // photo area follows the picture's own ratio, clamped (MinHeight / MaxHeight)
                box.Child = new Image { Source = bi, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
            }
            catch (Exception)
            {
                box.Child = new TextBlock { Text = "📷", FontSize = 28, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            }
            return box;
        }

        FrameworkElement BuildText(ClipItem item)
        {
            // index-card ruled lines via a tiled drawing brush, 19 dip per line
            var lineBrush = B(theme.Rule);
            var tile = new DrawingBrush(new GeometryDrawing(null, new Pen(lineBrush, 0.8), new LineGeometry(new Point(0, 18.5), new Point(100, 18.5))))
            {
                TileMode = TileMode.Tile, Viewport = new Rect(0, 0, 100, 19), ViewportUnits = BrushMappingMode.Absolute,
                Viewbox = new Rect(0, 0, 100, 19), ViewboxUnits = BrushMappingMode.Absolute
            };
            string preview = item.Text.Length > 400 ? item.Text.Substring(0, 400) : item.Text;
            var tb = new TextBlock
            {
                Text = preview,
                FontFamily = new FontFamily("Consolas, Cascadia Mono, Microsoft YaHei UI"),
                FontSize = 12.5,
                LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
                LineHeight = 19,
                TextWrapping = TextWrapping.Wrap,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxHeight = 57,
                Foreground = B(theme.Ink)
            };
            return new Border { Background = tile, Padding = new Thickness(2, 0, 2, 0), Child = tb };
        }

        FrameworkElement BuildLink(ClipItem item)
        {
            string url = item.Text.Trim();
            string host = url;
            try { host = new Uri(url).Host; } catch (Exception) { }
            var panel = new StackPanel();
            panel.Children.Add(new TextBlock { Text = "🔗 " + host, FontSize = 17, FontWeight = FontWeights.SemiBold, Foreground = B(theme.Ink), TextTrimming = TextTrimming.CharacterEllipsis });
            panel.Children.Add(new TextBlock { Text = url, FontSize = 11, Foreground = B(theme.Muted), TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 3, 0, 0), MaxHeight = 30, TextWrapping = TextWrapping.Wrap });
            return new Border
            {
                CornerRadius = new CornerRadius(2), Padding = new Thickness(10, 12, 10, 12),
                // ~8% site tint, fading away
                Background = new LinearGradientBrush(Color.FromArgb(0x24, 0x2F, 0x6F, 0xEB), Color.FromArgb(0x06, 0x2F, 0x6F, 0xEB), 45),
                Child = panel
            };
        }

        FrameworkElement BuildSecret(ClipItem item)
        {
            var mask = new TextBlock { FontFamily = new FontFamily("Consolas"), FontSize = 15, Foreground = B(theme.Ink), Margin = new Thickness(0, 22, 0, 0), TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap, Tag = "mask" };
            var stampTxt = new Border
            {
                BorderBrush = B(Color.FromRgb(0xC0, 0x39, 0x2B)), BorderThickness = new Thickness(2), CornerRadius = new CornerRadius(3),
                Padding = new Thickness(6, 1, 6, 1), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
                RenderTransformOrigin = new Point(0, 0.5), RenderTransform = new RotateTransform(-6),
                Child = new TextBlock { Text = "CONFIDENTIAL", FontFamily = new FontFamily("Consolas"), FontWeight = FontWeights.Bold, FontSize = 12, Foreground = B(Color.FromRgb(0xC0, 0x39, 0x2B)) }
            };
            var g = new Grid { MinHeight = 66 };
            g.Children.Add(stampTxt);
            g.Children.Add(mask);
            var back = new Border { Background = B(theme.Dark ? Color.FromRgb(0x1E, 0x1D, 0x1B) : Color.FromRgb(0xE9, 0xE3, 0xD6)), CornerRadius = new CornerRadius(2), Padding = new Thickness(8, 8, 8, 8), Child = g };
            ApplyMask(item, mask);
            return back;
        }

        void ApplyMask(ClipItem item, TextBlock mask)
        {
            DateTime until;
            if (revealed.TryGetValue(item.Id, out until) && until > DateTime.UtcNow)
            {
                mask.Text = item.Text.Length > 120 ? item.Text.Substring(0, 120) + "…" : item.Text;
            }
            else
            {
                revealed.Remove(item.Id);
                mask.Text = new string('•', Math.Min(16, Math.Max(6, item.Text.Length)));
            }
        }

        FrameworkElement BuildCaption(ClipItem item)
        {
            var g = new Grid { Margin = new Thickness(2, 9, 2, 3) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var hand = new FontFamily("Segoe Print, Ink Free, Segoe UI");
            string who = item.IsLocal ? Loc.L("This PC", "Este PC", "本机") : item.Device;
            var left = new TextBlock { Text = DeviceStyle.Glyph(item.Platform, item.Device) + " " + who, FontFamily = hand, FontSize = 12, Foreground = B(theme.Muted), TextTrimming = TextTrimming.CharacterEllipsis };
            string meta = item.At.ToString("HH:mm", CultureInfo.InvariantCulture);
            if (item.Kind == ClipKind.Text && !item.Secret) meta += " · " + item.Text.Length + " 字";
            else if (item.Kind == ClipKind.Image) meta += " · " + Math.Max(1, (item.Png == null ? 0 : item.Png.Length) / 1024) + " KB";
            var right = new TextBlock { Text = meta, FontFamily = hand, FontSize = 11, Foreground = B(theme.Muted), Margin = new Thickness(8, 0, 0, 0) };
            Grid.SetColumn(right, 1);
            g.Children.Add(left);
            g.Children.Add(right);
            return g;
        }

        // ------------------------------------------------------------------ behaviour

        void OnClick(ClipItem item, Border card)
        {
            var state = (CardState)card.Tag;
            if (item.Secret)
            {
                DateTime until;
                bool open = revealed.TryGetValue(item.Id, out until) && until > DateTime.UtcNow;
                if (!open)
                {
                    // first click turns the print over for three seconds
                    revealed[item.Id] = DateTime.UtcNow.AddSeconds(SecretRevealSeconds);
                    var mask = FindMask(state.Photo);
                    if (mask != null) ApplyMask(item, mask);
                    var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(SecretRevealSeconds + 0.05) };
                    t.Tick += delegate
                    {
                        t.Stop();
                        DateTime u;
                        if (revealed.TryGetValue(item.Id, out u) && u <= DateTime.UtcNow.AddMilliseconds(80))
                        {
                            revealed.Remove(item.Id);
                            var m = FindMask(state.Photo);
                            if (m != null) ApplyMask(item, m);
                        }
                    };
                    t.Start();
                    return;
                }
            }
            if (onCopy != null) onCopy(item, card);
        }

        static TextBlock FindMask(FrameworkElement photo)
        {
            var b = photo as Border;
            var g = b == null ? null : b.Child as Grid;
            if (g == null) return null;
            foreach (UIElement c in g.Children)
            {
                var tb = c as TextBlock;
                if (tb != null && "mask".Equals(tb.Tag)) return tb;
            }
            return null;
        }

        public static void FlashStamp(FrameworkElement card)
        {
            var b = card as Border;
            var st = b == null ? null : b.Tag as CardState;
            if (st == null) return;
            var stamp = st.Stamp;
            var scale = new ScaleTransform(1.5, 1.5);
            var group = new TransformGroup();
            group.Children.Add(scale);
            group.Children.Add(new RotateTransform(-9));
            stamp.RenderTransform = group;
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(1.5, 1, TimeSpan.FromMilliseconds(120)));
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(1.5, 1, TimeSpan.FromMilliseconds(120)));
            var fade = new DoubleAnimationUsingKeyFrames();
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, KeyTime.FromTimeSpan(TimeSpan.Zero)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(1, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(120))));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(1, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(760))));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(1000))));
            stamp.BeginAnimation(UIElement.OpacityProperty, fade);
        }

        void StartDrag(ClipItem item, Border card)
        {
            string pinned = null;
            var data = new DataObject();
            data.SetData("PolaClipItem", item.Id.ToString(CultureInfo.InvariantCulture));
            if (item.Kind == ClipKind.Text) data.SetText(item.Text, TextDataFormat.UnicodeText);
            else
            {
                try
                {
                    var bi = new BitmapImage();
                    bi.BeginInit();
                    bi.CacheOption = BitmapCacheOption.OnLoad;
                    bi.StreamSource = new MemoryStream(item.Png);
                    bi.EndInit();
                    bi.Freeze();
                    data.SetImage(bi);
                }
                catch (Exception) { }
                try
                {
                    // Also offer the image as a real file (WeChat / Explorer take FileDrop). The file lives in the bounded
                    // SyncTemp LRU and is pinned so it cannot be evicted while the target is still reading it.
                    string path = SyncTemp.Store.PutPinned(item.TempName, item.Png, TimeSpan.FromMinutes(10));
                    var files = new System.Collections.Specialized.StringCollection();
                    files.Add(path);
                    data.SetFileDropList(files);
                    pinned = item.TempName;
                }
                catch (Exception) { }
            }
            if (onDragState != null) onDragState(true);
            try { DragDrop.DoDragDrop(card, data, DragDropEffects.Copy); }
            catch (Exception) { }
            finally
            {
                if (onDragState != null) onDragState(false);
                // Targets may finish copying the file just after the drop returns: keep it pinned a while longer.
                if (pinned != null) SyncTemp.Store.PinFor(pinned, TimeSpan.FromMinutes(2));
            }
        }

        /// "吐片显影": a new print drops in from the top as a sepia negative and develops to color in ~1.2 s.
        /// Developing never blocks clicking or dragging (the overlay is not hit-testable).
        void PlayDevelop(ClipItem item, Border card, FrameworkElement photo, int index)
        {
            if (!developed.Add(item.Id)) return;
            if ((DateTime.Now - item.At).TotalSeconds > 3) return;
            var drop = new TranslateTransform(0, -26);
            var tg = card.RenderTransform as TransformGroup;
            if (tg != null) tg.Children.Add(drop);
            var begin = TimeSpan.FromMilliseconds(Math.Min(index, 6) * 40);
            drop.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(-26, 0, TimeSpan.FromMilliseconds(220)) { BeginTime = begin, EasingFunction = new BackEase { Amplitude = 0.3, EasingMode = EasingMode.EaseOut } });
            card.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(180)) { BeginTime = begin });

            var host = photo as Border;
            if (host == null) return;
            var inner = host.Child;
            var wrap = new Grid();
            host.Child = null;
            wrap.Children.Add(inner);
            var negative = new Border { Background = B(Color.FromArgb(0xE6, 0x6B, 0x5B, 0x49)), CornerRadius = new CornerRadius(2), IsHitTestVisible = false };
            wrap.Children.Add(negative);
            host.Child = wrap;
            var dev = new DoubleAnimation(1, 0, TimeSpan.FromMilliseconds(1200)) { BeginTime = begin, EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } };
            dev.Completed += delegate
            {
                // collapse the temporary wrapper again
                wrap.Children.Remove(inner);
                host.Child = inner;
            };
            negative.BeginAnimation(UIElement.OpacityProperty, dev);
        }
    }
}
