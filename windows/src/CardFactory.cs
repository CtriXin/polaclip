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
    /// Archival Polaroid paper palette matching the macOS PolaClip reference design.
    sealed class Theme
    {
        public bool Dark;
        public Color Panel, PanelEdge, Paper, PaperEdge, PhotoFrame, Ink, Muted, Rule, MarginRule, Table, Brand;

        public static bool SystemIsDark() { return ModernTheme.SystemIsDark(); }

        public static Theme Current()
        {
            bool dark = SystemIsDark();
            Color brand = AccentPalette.Brand(AccentPalette.CurrentTheme);
            return dark
                ? new Theme
                {
                    Dark = true,
                    Panel = Color.FromArgb(0xEE, 0x1D, 0x20, 0x28),
                    PanelEdge = Color.FromArgb(0x36, 0xFF, 0xFF, 0xFF),
                    Paper = Color.FromRgb(0x27, 0x2A, 0x32),
                    PaperEdge = Color.FromRgb(0x3B, 0x3E, 0x48),
                    PhotoFrame = Color.FromRgb(0x33, 0x36, 0x40),
                    Ink = Color.FromRgb(0xEB, 0xE6, 0xDE),
                    Muted = Color.FromRgb(0x9C, 0xA0, 0xAA),
                    Rule = Color.FromArgb(0x26, 0xE6, 0xDF, 0xD2),
                    MarginRule = Color.FromArgb(0x45, 0xFF, 0x5A, 0x36),
                    Table = Color.FromRgb(0x18, 0x1A, 0x20),
                    Brand = brand
                }
                : new Theme
                {
                    Dark = false,
                    Panel = Color.FromArgb(0xEC, 0xE9, 0xEE, 0xED),
                    PanelEdge = Color.FromArgb(0xB8, 0xFF, 0xFF, 0xFF),
                    Paper = Color.FromRgb(0xF9, 0xF6, 0xF0),
                    PaperEdge = Color.FromRgb(0xE6, 0xE1, 0xD7),
                    PhotoFrame = Color.FromRgb(0xFF, 0xFD, 0xF6),
                    Ink = Color.FromRgb(0x29, 0x26, 0x24),
                    Muted = Color.FromRgb(0x76, 0x79, 0x80),
                    Rule = Color.FromRgb(0xE8, 0xDF, 0xD0),
                    MarginRule = Color.FromArgb(0x55, 0xEB, 0x4D, 0x38),
                    Table = Color.FromRgb(0xEC, 0xEC, 0xEB),
                    Brand = brand
                };
        }
    }

    /// Single theme-accent micro-dash in the bottom-left Polaroid chin.
    sealed class TriColorStripe : StackPanel
    {
        public TriColorStripe() : this(AccentPalette.Brand(AccentPalette.CurrentTheme, ModernTheme.SystemIsDark())) { }
        public TriColorStripe(Color accent)
        {
            Orientation = Orientation.Horizontal;
            VerticalAlignment = VerticalAlignment.Center;
            Children.Add(new Border
            {
                Width = 14, Height = 2.4, CornerRadius = new CornerRadius(1.2),
                Background = ModernTheme.B(accent)
            });
        }
    }

    /// Builds archival warm-paper Polaroid cards matching the macOS visual standard:
    /// upright 0° alignment, clean cotton/index wells,
    /// single vermilion #FF5A36 bottom micro-dash and bottom-right peel,
    /// and Falbe-hardened uniform secret masking (fixed 12 bullets, re-masked by item.Id).
    sealed class CardFactory
    {
        public static int SecretRevealSeconds
        {
            get { return EdgeConfig.Load().SecretRevealSeconds; }
        }
        const string FixedSecretMask = "••••••••••••";

        readonly Theme theme;
        readonly Action<ClipItem, FrameworkElement> onCopy;
        readonly Action<ClipItem> onContextMenu;
        public Action OnNotSecret;
        readonly Action<bool> onDragState;
        public Action<ClipItem> ShowStickyDropDock;
        readonly Action<ClipItem, bool, FrameworkElement> onHover;
        readonly Action<ClipItem> onOcr;
        readonly Func<long, bool> isRecognizing;
        readonly Func<ClipItem, bool> isSelected;
        readonly Action<ClipItem, bool, bool> onSelect;
        public Func<bool> IsSelectionMode;
        public Action<ClipItem> OnToggleSelect;
        public Func<ClipItem, IList<ClipItem>> GetDragItems;
        public Func<ClipItem, bool> IsMarkdownStripped;
        public Action<ClipItem> OnToggleMarkdownStrip;
        public Action<ClipItem> ShowBigBang;
        public Action<ClipItem> ShowOcrRegions;

        // Shared across rebuilds so reveal expiry always finds and masks the LIVE card by item.Id (Falbe #4).
        static readonly Dictionary<long, DateTime> revealed = new Dictionary<long, DateTime>();
        static readonly Dictionary<long, WeakReference> liveMasks = new Dictionary<long, WeakReference>();
        static readonly HashSet<long> developed = new HashSet<long>();
        sealed class CachedImageThumb
        {
            public BitmapImage Image;
            public int PixelWidth;
            public int PixelHeight;
            public int ByteLength;
        }
        static readonly Dictionary<long, CachedImageThumb> imageThumbCache = new Dictionary<long, CachedImageThumb>();

        public CardFactory(Theme theme, Action<ClipItem, FrameworkElement> onCopy, Action<ClipItem> onContextMenu, Action<bool> onDragState, Action<ClipItem, bool, FrameworkElement> onHover, Action<ClipItem> onOcr, Func<long, bool> isRecognizing, Func<ClipItem, bool> isSelected, Action<ClipItem, bool, bool> onSelect)
        {
            this.theme = theme;
            this.onCopy = onCopy;
            this.onContextMenu = onContextMenu;
            this.onDragState = onDragState;
            this.onHover = onHover; this.onOcr = onOcr; this.isRecognizing = isRecognizing; this.isSelected = isSelected; this.onSelect = onSelect;
        }

        static SolidColorBrush B(Color c) { return ModernTheme.B(c); }

        internal static Brush CreatePhotoPaperBrush(PhotoPaperStyle style)
        {
            switch (style)
            {
                case PhotoPaperStyle.DarkroomFilm:
                    {
                        var g = new LinearGradientBrush(
                            Color.FromRgb(0x20, 0x21, 0x25),
                            Color.FromRgb(0x15, 0x16, 0x18),
                            90);
                        g.Freeze();
                        return g;
                    }
                case PhotoPaperStyle.VintagePolaroid:
                    {
                        var g = new LinearGradientBrush(
                            Color.FromRgb(0xFB, 0xF8, 0xF1),
                            Color.FromRgb(0xF1, 0xED, 0xE4),
                            90);
                        g.Freeze();
                        return g;
                    }
                case PhotoPaperStyle.PastelDream:
                    {
                        var g = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
                        g.GradientStops.Add(new GradientStop(Color.FromRgb(0xFC, 0xEC, 0xF2), 0.0));
                        g.GradientStops.Add(new GradientStop(Color.FromRgb(0xFC, 0xF7, 0xEB), 0.5));
                        g.GradientStops.Add(new GradientStop(Color.FromRgb(0xE6, 0xF3, 0xFD), 1.0));
                        g.Freeze();
                        return g;
                    }
                default:
                    {
                        var g = new LinearGradientBrush(
                            Color.FromRgb(0xFF, 0xFF, 0xFF),
                            Color.FromRgb(0xFC, 0xFC, 0xFB),
                            90);
                        g.Freeze();
                        return g;
                    }
            }
        }

        internal static Brush CreatePhotoPaperOutline(PhotoPaperStyle style, bool darkHost)
        {
            LinearGradientBrush g;
            if (style == PhotoPaperStyle.DarkroomFilm)
            {
                g = new LinearGradientBrush(
                    Color.FromArgb(0x36, 0xFF, 0xFF, 0xFF),
                    Color.FromArgb(0xA6, 0x00, 0x00, 0x00),
                    45);
            }
            else if (style == PhotoPaperStyle.LeicaWhite)
            {
                g = new LinearGradientBrush(
                    Color.FromArgb(0xF2, 0xFF, 0xFF, 0xFF),
                    Color.FromArgb(darkHost ? (byte)0x48 : (byte)0x20, 0x00, 0x00, 0x00),
                    45);
            }
            else
            {
                g = new LinearGradientBrush(
                    Color.FromArgb(darkHost ? (byte)0x56 : (byte)0xEB, 0xFF, 0xFF, 0xFF),
                    Color.FromArgb(darkHost ? (byte)0x56 : (byte)0x22, 0x00, 0x00, 0x00),
                    45);
            }
            g.Freeze();
            return g;
        }

        internal static FrameworkElement CreateFilmSprocketRow(int holeCount, double holeWidth, double holeHeight)
        {
            var g = new Grid { IsHitTestVisible = false };
            for (int i = 0; i < holeCount; i++)
            {
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var hole = new Border
                {
                    Width = holeWidth,
                    Height = holeHeight,
                    CornerRadius = new CornerRadius(0.75),
                    Background = B(Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF)),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                };
                Grid.SetColumn(hole, i);
                g.Children.Add(hole);
            }
            return g;
        }

        public FrameworkElement Build(ClipItem item, int index, bool horizontalTray, double cardWidth, double cardHeight, bool animateIn)
        {
            double tilt = 0;
            var rot = new RotateTransform(tilt);
            var lift = new TranslateTransform(0, 0);
            var tg = new TransformGroup();
            tg.Children.Add(rot);
            tg.Children.Add(lift);

            PhotoPaperStyle paperStyle = Settings.PhotoPaperStyle;
            bool isImageCard = item.Kind == ClipKind.Image;
            bool isTextSleeveCard = item.Kind == ClipKind.Text && !item.Secret && !item.IsLink;
            bool usesPaperStock = isImageCard || isTextSleeveCard;

            // Avoid per-card nested DropShadowEffect inside the transparent drawer window:
            // dozens of offscreen Gaussian blur surfaces severely hurt WPF frame rate.
            Brush restBorder = usesPaperStock ? CreatePhotoPaperOutline(paperStyle, theme.Dark) : B(theme.PaperEdge);
            Brush hoverBorder = B(Color.FromArgb(0xB8, theme.Brand.R, theme.Brand.G, theme.Brand.B));
            var card = new Border
            {
                Background = usesPaperStock ? CreatePhotoPaperBrush(paperStyle) : B(theme.Paper),
                BorderBrush = restBorder,
                BorderThickness = new Thickness(usesPaperStock ? 0.9 : 1),
                CornerRadius = new CornerRadius(usesPaperStock ? (paperStyle == PhotoPaperStyle.LeicaWhite ? 2.0 : 2.5) : 3.0),
                Margin = horizontalTray ? new Thickness(6, 8, 6, 10) : new Thickness(10, 6, 10, 10),
                RenderTransform = tg,
                RenderTransformOrigin = new Point(0.5, 0.5),
                Cursor = Cursors.Hand,
                SnapsToDevicePixels = true
            };
            if (horizontalTray)
            {
                card.Width = cardWidth;
                card.Height = cardHeight;
            }

            var rootGrid = new Grid();
            FrameworkElement photo;

            if (isImageCard)
            {
                if (paperStyle == PhotoPaperStyle.DarkroomFilm)
                {
                    var sprockets = CreateFilmSprocketRow(11, 5.5, 2.8);
                    sprockets.VerticalAlignment = VerticalAlignment.Top;
                    sprockets.Margin = new Thickness(7, 3.0, 7, 0);
                    rootGrid.Children.Add(sprockets);
                }

                var contentGrid = new Grid
                {
                    Margin = paperStyle == PhotoPaperStyle.DarkroomFilm
                        ? new Thickness(7, 9.5, 7, 5)
                        : new Thickness(7, 7, 7, 5)
                };
                contentGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
                contentGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

                int pxW, pxH;
                photo = BuildImageWithMetrics(item, horizontalTray, cardHeight, paperStyle, out pxW, out pxH);
                Grid.SetRow(photo, 0);
                contentGrid.Children.Add(photo);

                FrameworkElement chin = BuildImageChin(item, index, paperStyle, pxW, pxH);
                Grid.SetRow(chin, 1);
                contentGrid.Children.Add(chin);
                rootGrid.Children.Add(contentGrid);
            }
            else if (isTextSleeveCard)
            {
                var contentGrid = new Grid();
                contentGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                contentGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
                contentGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

                FrameworkElement header = BuildTextSleeveHeader(item, index, paperStyle);
                Grid.SetRow(header, 0);
                contentGrid.Children.Add(header);

                photo = BuildTextSleeveBody(item, horizontalTray, paperStyle);
                Grid.SetRow(photo, 1);
                contentGrid.Children.Add(photo);

                FrameworkElement sleeveChin = BuildTextSleeveChin(item, index, paperStyle);
                Grid.SetRow(sleeveChin, 2);
                contentGrid.Children.Add(sleeveChin);

                rootGrid.Children.Add(contentGrid);
            }
            else
            {
                var contentGrid = new Grid { Margin = new Thickness(7, 7, 7, 6) };
                contentGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
                contentGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

                photo = BuildPhoto(item, horizontalTray, cardHeight);
                Grid.SetRow(photo, 0);
                contentGrid.Children.Add(photo);

                FrameworkElement chin = BuildChin(item, index);
                Grid.SetRow(chin, 1);
                contentGrid.Children.Add(chin);
                rootGrid.Children.Add(contentGrid);
            }

            // Signature vermilion #FF5A36 bottom-right folded corner triangle.
            // Photo prints stay gallery-clean at rest and reveal the peel on hover (macOS parity).
            double restDogEarOpacity = (item.Secret || isImageCard) ? 0.0 : 0.92;
            var dogEar = new Polygon
            {
                Points = new PointCollection(new[] { new Point(6, 0), new Point(6, 6), new Point(0, 6) }),
                Fill = B(theme.Brand),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Bottom,
                IsHitTestVisible = false,
                Opacity = restDogEarOpacity,
                RenderTransformOrigin = new Point(1, 1),
                RenderTransform = new ScaleTransform(1, 1)
            };
            rootGrid.Children.Add(dogEar);

            // "✓ COPIED" vermilion ink stamp
            var stamp = new Border
            {
                BorderBrush = B(theme.Brand),
                BorderThickness = new Thickness(2.2),
                CornerRadius = new CornerRadius(4),
                Background = B(Color.FromArgb(0xF2, theme.Paper.R, theme.Paper.G, theme.Paper.B)),
                Padding = new Thickness(9, 3, 9, 3),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 10, 10, 0),
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = new RotateTransform(-8),
                Opacity = 0,
                IsHitTestVisible = false,
                Child = new TextBlock
                {
                    Text = "✓ COPIED",
                    FontFamily = ModernTheme.MonoFont,
                    FontWeight = FontWeights.Bold,
                    FontSize = 14,
                    Foreground = B(theme.Brand)
                }
            };
            rootGrid.Children.Add(stamp);

            bool itemSelected = isSelected != null && isSelected(item);
            bool inSelectionMode = IsSelectionMode != null && IsSelectionMode();
            var checkGlyph = new TextBlock
            {
                Text = "✓",
                Foreground = ModernTheme.B(itemSelected ? AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark) : theme.Muted),
                FontWeight = FontWeights.Bold,
                FontSize = 11.5,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                TextAlignment = TextAlignment.Center,
                Opacity = itemSelected ? 1.0 : 0.72
            };
            var selected = new Border
            {
                Width = 22, Height = 22,
                Background = ModernTheme.B(itemSelected ? theme.Brand : Color.FromArgb(theme.Dark ? (byte)0xD0 : (byte)0xE8, theme.Paper.R, theme.Paper.G, theme.Paper.B)),
                BorderBrush = ModernTheme.B(itemSelected ? theme.Brand : theme.PaperEdge),
                BorderThickness = new Thickness(1.3),
                CornerRadius = new CornerRadius(11),
                HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(8, 8, 0, 0),
                Cursor = Cursors.Hand,
                Opacity = (itemSelected || inSelectionMode) ? 1.0 : 0.0,
                IsHitTestVisible = true,
                ToolTip = itemSelected ? "取消选择此卡片" : "单选 / 多选此卡片",
                Child = checkGlyph
            };
            selected.MouseLeftButtonDown += (s, e) => { e.Handled = true; };
            selected.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                if (OnToggleSelect != null) OnToggleSelect(item);
                else if (onSelect != null) onSelect(item, true, false);
            };
            rootGrid.Children.Add(selected);

            card.Child = rootGrid;
            card.Tag = new CardState { Item = item, Stamp = stamp, Photo = photo };
            if (itemSelected) { card.BorderBrush = B(theme.Brand); card.BorderThickness = new Thickness(2); }

            // Hover: GPU-composited lift, peel from current scale, border highlight (no BlurRadius recompute)
            var ocrPill = photo == null ? null : photo.Tag as Border;
            bool ocrBusy = isRecognizing != null && isRecognizing(item.Id);
            var easeOut = new CubicEase { EasingMode = EasingMode.EaseOut };
            card.MouseEnter += delegate
            {
                if (onHover != null) onHover(item, true, card);
                lift.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(-4, TimeSpan.FromMilliseconds(130)) { EasingFunction = easeOut });
                if (!itemSelected) card.BorderBrush = hoverBorder;
                if (!item.Secret)
                {
                    var dogScale = (ScaleTransform)dogEar.RenderTransform;
                    dogScale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(2.5, TimeSpan.FromMilliseconds(160)) { EasingFunction = easeOut });
                    dogScale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(2.5, TimeSpan.FromMilliseconds(160)) { EasingFunction = easeOut });
                    if (isImageCard)
                        dogEar.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.92, TimeSpan.FromMilliseconds(130)) { EasingFunction = easeOut });
                }
                if (!itemSelected)
                {
                    selected.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(120)) { EasingFunction = easeOut });
                }
                if (ocrPill != null)
                {
                    ocrPill.IsHitTestVisible = true;
                    ocrPill.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(120)) { EasingFunction = easeOut });
                }
            };
            card.MouseLeave += delegate
            {
                if (onHover != null) onHover(item, false, card);
                lift.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(0, TimeSpan.FromMilliseconds(150)) { EasingFunction = easeOut });
                if (!itemSelected) card.BorderBrush = restBorder;
                if (!item.Secret)
                {
                    var dogScale = (ScaleTransform)dogEar.RenderTransform;
                    dogScale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(180)) { EasingFunction = easeOut });
                    dogScale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(180)) { EasingFunction = easeOut });
                    if (isImageCard)
                        dogEar.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.0, TimeSpan.FromMilliseconds(150)) { EasingFunction = easeOut });
                }
                if (!itemSelected && !(IsSelectionMode != null && IsSelectionMode()))
                {
                    selected.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.0, TimeSpan.FromMilliseconds(140)) { EasingFunction = easeOut });
                }
                if (ocrPill != null && !ocrBusy)
                {
                    ocrPill.IsHitTestVisible = false;
                    ocrPill.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.0, TimeSpan.FromMilliseconds(140)) { EasingFunction = easeOut });
                }
            };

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
            card.MouseRightButtonUp += (s, e) => { e.Handled = true; if (onContextMenu != null) onContextMenu(item); };

            if (animateIn) PlayDevelop(item, card, photo, index);
            return card;
        }

        sealed class CardState
        {
            public ClipItem Item;
            public Border Stamp;
            public FrameworkElement Photo;
        }

        // ------------------------------------------------------------------ photo / paper surface

        FrameworkElement BuildPhoto(ClipItem item, bool horizontalTray, double cardHeight)
        {
            if (item.Kind == ClipKind.Image) return BuildImage(item, horizontalTray, cardHeight);
            if (item.Secret) return BuildSecret(item);
            if (item.IsLink) return BuildLink(item);
            return BuildText(item, horizontalTray);
        }

        FrameworkElement BuildImage(ClipItem item, bool horizontalTray, double cardHeight)
        {
            int unusedW, unusedH;
            return BuildImageWithMetrics(item, horizontalTray, cardHeight, Settings.PhotoPaperStyle, out unusedW, out unusedH);
        }

        FrameworkElement BuildImageWithMetrics(ClipItem item, bool horizontalTray, double cardHeight, PhotoPaperStyle paperStyle, out int pixelWidth, out int pixelHeight)
        {
            pixelWidth = 0;
            pixelHeight = 0;
            bool isDarkPaper = paperStyle == PhotoPaperStyle.DarkroomFilm;
            var box = new Border
            {
                Background = B(isDarkPaper ? Color.FromRgb(0x0E, 0x0F, 0x12) : Color.FromRgb(0xF3, 0xF3, 0xF1)),
                BorderBrush = B(isDarkPaper
                    ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF)
                    : Color.FromArgb(paperStyle == PhotoPaperStyle.LeicaWhite ? (byte)0x16 : (byte)0x24, 0x00, 0x00, 0x00)),
                BorderThickness = new Thickness(0.6),
                CornerRadius = new CornerRadius(1.5),
                ClipToBounds = true,
                MinHeight = horizontalTray ? 80 : 96,
                MaxHeight = horizontalTray ? Math.Max(100, cardHeight - 56) : 210
            };
            try
            {
                int byteLen = item.Png == null ? 0 : item.Png.Length;
                CachedImageThumb cached;
                if (byteLen > 0 && imageThumbCache.TryGetValue(item.Id, out cached) && cached.ByteLength == byteLen && cached.Image != null)
                {
                    pixelWidth = cached.PixelWidth;
                    pixelHeight = cached.PixelHeight;
                    box.Child = new Image { Source = cached.Image, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
                }
                else
                {
                    if (byteLen > 0)
                    {
                        using (var probeStream = new MemoryStream(item.Png))
                        {
                            var decoder = BitmapDecoder.Create(probeStream, BitmapCreateOptions.DelayCreation, BitmapCacheOption.None);
                            if (decoder.Frames.Count > 0)
                            {
                                pixelWidth = decoder.Frames[0].PixelWidth;
                                pixelHeight = decoder.Frames[0].PixelHeight;
                            }
                        }
                    }
                    var bi = new BitmapImage();
                    bi.BeginInit();
                    bi.CacheOption = BitmapCacheOption.OnLoad;
                    bi.DecodePixelWidth = 420;
                    bi.StreamSource = new MemoryStream(item.Png);
                    bi.EndInit();
                    bi.Freeze();
                    if (pixelWidth <= 0) pixelWidth = bi.PixelWidth;
                    if (pixelHeight <= 0) pixelHeight = bi.PixelHeight;
                    if (byteLen > 0)
                    {
                        if (imageThumbCache.Count >= 120) imageThumbCache.Clear();
                        imageThumbCache[item.Id] = new CachedImageThumb
                        {
                            Image = bi,
                            PixelWidth = pixelWidth,
                            PixelHeight = pixelHeight,
                            ByteLength = byteLen
                        };
                    }
                    box.Child = new Image { Source = bi, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
                }
            }
            catch (Exception)
            {
                box.Child = new TextBlock { Text = "📷", FontSize = 26, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            }
            var wrap = new Grid(); wrap.Children.Add(box);
            bool rec = isRecognizing != null && isRecognizing(item.Id);
            Color onAccentFg = AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark);
            bool showRegionBtn = ShowOcrRegions != null && !rec;

            // 1:1 macOS unified split-capsule OCR pill: [🔍 识字 | ⬚ 框选] — revealed cleanly on hover (pinned while recognizing)
            var pillRow = new StackPanel { Orientation = Orientation.Horizontal };

            var ocrLeftRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            ocrLeftRow.Children.Add(new System.Windows.Shapes.Path
            {
                Data = Geometry.Parse("M1,3 L1,1 L3,1 M7,1 L9,1 L9,3 M9,7 L9,9 L7,9 M3,9 L1,9 L1,7 M3,4 L7,4 M3,6 L6,6"),
                Stroke = B(onAccentFg),
                StrokeThickness = 1.15,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                Width = 10, Height = 10,
                Stretch = Stretch.Uniform,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 3.5, 0)
            });
            if (rec)
            {
                ocrLeftRow.Children.Add(new TextBlock { Text = "识别中", Foreground = B(onAccentFg), FontFamily = ModernTheme.UiFont, FontSize = 10.2, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 3, 0) });
                for (int di = 0; di < 3; di++)
                {
                    var dot = new Ellipse
                    {
                        Width = 3.2, Height = 3.2,
                        Fill = B(onAccentFg),
                        Margin = new Thickness(1, 0, 1, 0),
                        VerticalAlignment = VerticalAlignment.Center,
                        RenderTransform = new TranslateTransform()
                    };
                    var bounce = new DoubleAnimation(0, -2.5, new Duration(TimeSpan.FromMilliseconds(360)))
                    {
                        AutoReverse = true,
                        RepeatBehavior = RepeatBehavior.Forever,
                        BeginTime = TimeSpan.FromMilliseconds(di * 120),
                        EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
                    };
                    dot.RenderTransform.BeginAnimation(TranslateTransform.YProperty, bounce);
                    ocrLeftRow.Children.Add(dot);
                }
            }
            else
            {
                ocrLeftRow.Children.Add(new TextBlock { Text = "识字", Foreground = B(onAccentFg), FontFamily = ModernTheme.UiFont, FontSize = 10.2, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
            }

            var ocrBtn = new Border
            {
                Background = B(theme.Brand),
                CornerRadius = showRegionBtn ? new CornerRadius(10, 0, 0, 10) : new CornerRadius(10),
                Padding = new Thickness(7.5, 3.5, 7.5, 3.5),
                Cursor = rec ? Cursors.Arrow : Cursors.Hand,
                IsEnabled = !rec,
                ToolTip = "离线识别图片中的文字并复制到剪贴板",
                Child = ocrLeftRow
            };
            ocrBtn.MouseLeftButtonDown += (s, e) => { e.Handled = true; };
            ocrBtn.MouseLeftButtonUp += (s, e) => { e.Handled = true; if (onOcr != null) onOcr(item); };
            pillRow.Children.Add(ocrBtn);

            if (showRegionBtn)
            {
                pillRow.Children.Add(new Border
                {
                    Width = 0.75,
                    Background = B(Color.FromArgb(0x52, 0xFF, 0xFF, 0xFF))
                });
                var regionRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                regionRow.Children.Add(new System.Windows.Shapes.Path
                {
                    Data = Geometry.Parse("M1.5,1.5 L8.5,1.5 L8.5,8.5 L1.5,8.5 Z"),
                    Stroke = Brushes.White,
                    StrokeThickness = 1.1,
                    StrokeDashArray = new DoubleCollection(new double[] { 2, 1.4 }),
                    Width = 9.5, Height = 9.5,
                    Stretch = Stretch.Uniform,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 0, 3, 0)
                });
                regionRow.Children.Add(new TextBlock { Text = "框选", Foreground = Brushes.White, FontFamily = ModernTheme.UiFont, FontSize = 10.2, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });

                var selectBtn = new Border
                {
                    Background = B(Color.FromArgb(0xB8, 0x10, 0x12, 0x16)),
                    CornerRadius = new CornerRadius(0, 10, 10, 0),
                    Padding = new Thickness(7, 3.5, 7.5, 3.5),
                    Cursor = Cursors.Hand,
                    ToolTip = "在图片上点击或拖动框选 OCR 文字（复杂排版建议用框选核查）",
                    Child = regionRow
                };
                selectBtn.MouseLeftButtonDown += (s, e) => { e.Handled = true; };
                selectBtn.MouseLeftButtonUp += (s, e) => { e.Handled = true; ShowOcrRegions(item); };
                pillRow.Children.Add(selectBtn);
            }

            var unifiedPill = new Border
            {
                CornerRadius = new CornerRadius(11),
                BorderBrush = B(Color.FromArgb(rec ? (byte)0xD8 : (byte)0x7A, 0xFF, 0xFF, 0xFF)),
                BorderThickness = new Thickness(0.85),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(5),
                ClipToBounds = true,
                Opacity = rec ? 1.0 : 0.0,
                IsHitTestVisible = rec,
                Child = pillRow
            };
            wrap.Children.Add(unifiedPill);
            wrap.Tag = unifiedPill;
            return wrap;
        }

        FrameworkElement BuildText(ClipItem item, bool horizontalTray)
        {
            var inner = new Grid();
            var stack = new StackPanel { Margin = new Thickness(10, 8, 8, 8) };
            if (!string.IsNullOrEmpty(item.Title))
            {
                stack.Children.Add(new TextBlock
                {
                    Text = item.Title,
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = B(theme.Brand),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    Margin = new Thickness(0, 0, 0, 2)
                });
            }

            bool isMd = item.LooksMarkdown;
            bool stripped = isMd && IsMarkdownStripped != null && IsMarkdownStripped(item);
            string displayRaw = stripped ? MarkdownStripper.Strip(item.Text) : item.Text;
            string preview = displayRaw.Length > 320 ? displayRaw.Substring(0, 320) : displayRaw;
            var tb = new TextBlock
            {
                Text = preview,
                FontFamily = ModernTheme.MonoFont,
                FontSize = horizontalTray ? 11.5 : 12.2,
                LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
                LineHeight = 17,
                TextWrapping = TextWrapping.Wrap,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxHeight = horizontalTray ? (string.IsNullOrEmpty(item.Title) ? 119 : 102) : 68,
                Foreground = B(theme.Ink)
            };
            stack.Children.Add(tb);
            if (ShowBigBang != null)
            {
                var actions = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Margin = new Thickness(0, 5, 0, 0)
                };
                actions.Children.Add(ActionPill("💥 分词炸开", theme.Brand, AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark),
                    delegate { ShowBigBang(item); }));
                stack.Children.Add(actions);
            }
            inner.Children.Add(stack);

            if (isMd && OnToggleMarkdownStrip != null)
            {
                var mdPill = new Border
                {
                    Background = B(stripped ? theme.Brand : Color.FromArgb(theme.Dark ? (byte)0xD4 : (byte)0xEA, theme.Paper.R, theme.Paper.G, theme.Paper.B)),
                    BorderBrush = B(stripped ? theme.Brand : Color.FromArgb(0x55, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                    BorderThickness = new Thickness(0.9),
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(7, 2.5, 7, 2.5),
                    HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalAlignment = VerticalAlignment.Bottom,
                    Margin = new Thickness(0, 0, 5, 5),
                    Cursor = Cursors.Hand,
                    Opacity = stripped ? 1.0 : 0.86,
                    ToolTip = stripped ? "已去除 Markdown 标记 · 点击还原原文" : "一键去除 Markdown 标记（同步影响悬浮预览与复制）",
                    Child = new TextBlock
                    {
                        Text = stripped ? "还原 MD" : "去 MD 格式",
                        FontFamily = ModernTheme.UiFont,
                        FontSize = 9.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = B(stripped ? AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark) : theme.Brand)
                    }
                };
                mdPill.MouseLeftButtonDown += (s, e) => { e.Handled = true; };
                mdPill.MouseLeftButtonUp += (s, e) => { e.Handled = true; OnToggleMarkdownStrip(item); };
                inner.Children.Add(mdPill);
            }

            return new Border
            {
                Background = B(theme.PhotoFrame),
                BorderBrush = B(theme.PaperEdge),
                BorderThickness = new Thickness(0.75),
                CornerRadius = new CornerRadius(2),
                ClipToBounds = true,
                Child = inner
            };
        }

        Border ActionPill(string label, Color background, Color foreground, Action action)
        {
            var pill = new Border
            {
                Background = B(Color.FromArgb(0x26, background.R, background.G, background.B)),
                BorderBrush = B(Color.FromArgb(0x88, background.R, background.G, background.B)),
                BorderThickness = new Thickness(0.8),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(7, 2.5, 7, 2.5),
                Cursor = Cursors.Hand,
                Child = new TextBlock
                {
                    Text = label,
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 9.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = B(foreground)
                }
            };
            pill.MouseEnter += delegate { pill.Background = B(Color.FromArgb(0x52, background.R, background.G, background.B)); };
            pill.MouseLeave += delegate { pill.Background = B(Color.FromArgb(0x26, background.R, background.G, background.B)); };
            pill.MouseLeftButtonDown += delegate(object sender, MouseButtonEventArgs e) { e.Handled = true; };
            pill.MouseLeftButtonUp += delegate(object sender, MouseButtonEventArgs e)
            {
                e.Handled = true;
                if (action != null) action();
            };
            return pill;
        }

        FrameworkElement BuildLink(ClipItem item)
        {
            string url = item.Text.Trim();
            string host = url;
            try { host = new Uri(url).Host; } catch (Exception) { }
            var panel = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            panel.Children.Add(new Border
            {
                Background = B(Color.FromArgb(theme.Dark ? (byte)0x28 : (byte)0x18, 0x3D, 0x8F, 0xFF)),
                BorderBrush = B(Color.FromArgb(theme.Dark ? (byte)0x62 : (byte)0x45, 0x3D, 0x8F, 0xFF)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(7, 2, 7, 2),
                HorizontalAlignment = HorizontalAlignment.Left,
                Child = new TextBlock
                {
                    Text = host,
                    FontFamily = ModernTheme.MonoFont,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = B(Color.FromRgb(0x3D, 0x8F, 0xFF)),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    MaxWidth = 210
                }
            });
            panel.Children.Add(new TextBlock
            {
                Text = url,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 10.5,
                Foreground = B(theme.Muted),
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(0, 4, 0, 0),
                MaxHeight = 46,
                TextWrapping = TextWrapping.Wrap
            });
            return new Border
            {
                CornerRadius = new CornerRadius(2),
                BorderBrush = B(theme.PaperEdge),
                BorderThickness = new Thickness(0.75),
                Padding = new Thickness(10, 10, 10, 10),
                Background = B(theme.Dark ? Color.FromRgb(0x1D, 0x22, 0x2B) : Color.FromRgb(0xF4, 0xF6, 0xFA)),
                Child = panel
            };
        }

        /// Falbe audit #4 + Vault v2 UX: bold remark title (备注名) on top, fixed uniform
        /// 12-bullet mask, a visible copy badge and a secondary 👁 reveal affordance.
        /// Primary click copies concealed — plaintext is never shown on screen unless the
        /// user explicitly asks for the 3-second reveal. No length/prefix/suffix leak.
        FrameworkElement BuildSecret(ClipItem item)
        {
            var head = new Grid();

            var stampTxt = new Border
            {
                BorderBrush = B(theme.Brand),
                BorderThickness = new Thickness(1.6),
                CornerRadius = new CornerRadius(3),
                Padding = new Thickness(5, 1, 5, 1),
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Top,
                RenderTransformOrigin = new Point(0, 0.5),
                RenderTransform = new RotateTransform(-5),
                Child = new TextBlock
                {
                    Text = "CONFIDENTIAL",
                    FontFamily = ModernTheme.MonoFont,
                    FontWeight = FontWeights.Bold,
                    FontSize = 10.5,
                    Foreground = B(theme.Brand)
                }
            };
            head.Children.Add(stampTxt);

            // Secondary action: 👁 reveal plaintext for SecretRevealSeconds on the card.
            var eye = new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(6, 1, 6, 1),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Cursor = Cursors.Hand,
                ToolTip = SecretRevealSeconds == 0
                    ? "显影明文（永久）"
                    : "显影明文 " + SecretRevealSeconds.ToString("0", CultureInfo.InvariantCulture) + " 秒",
                Background = B(theme.Dark ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x14, 0x00, 0x00, 0x00)),
                Child = new TextBlock { Text = "👁", FontSize = 11, Foreground = B(theme.Muted) }
            };
            eye.MouseLeftButtonUp += (s, e) => { e.Handled = true; RevealSecret(item); };
            head.Children.Add(eye);

            var stack = new StackPanel();
            stack.Children.Add(head);

            if (item.PinGroup != PinboardStore.SecretGroupName && SecretDetector.LooksSecret(item.Text))
            {
                var notSecret = new TextBlock { Text = "这不是密码（显示原文）", FontSize = 10, Foreground = B(theme.Brand), Cursor = Cursors.Hand, Margin = new Thickness(0, 4, 0, 0) };
                notSecret.MouseLeftButtonUp += (s, e) => { e.Handled = true; Privacy.MarkNotSecret(item.Text); if (OnNotSecret != null) OnNotSecret(); };
                stack.Children.Add(notSecret);
            }

            // Bold 备注名 (user-provided remark title — validated to never contain secret material)
            stack.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(item.Title) ? "密钥条目" : item.Title,
                FontFamily = ModernTheme.UiFont,
                FontSize = 13,
                FontWeight = FontWeights.Bold,
                Foreground = B(theme.Ink),
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(0, 8, 0, 0)
            });

            var mask = new TextBlock
            {
                FontFamily = ModernTheme.MonoFont,
                FontSize = 13.5,
                Foreground = B(theme.Ink),
                Margin = new Thickness(0, 6, 0, 0),
                TextTrimming = TextTrimming.CharacterEllipsis,
                TextWrapping = TextWrapping.NoWrap,
                Tag = "mask"
            };
            liveMasks[item.Id] = new WeakReference(mask);
            stack.Children.Add(mask);

            // Explicit secret actions: OTP and payload copy are both concealed.
            var foot = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
            string otp = Secrets.ExtractOtp(item.Text);
            if (!string.IsNullOrEmpty(otp))
                foot.Children.Add(ActionPill("复制验证码", theme.Brand, AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark),
                    delegate { SecureClipboard.WriteText(otp, true, SecretCopyPolicy.BurnSeconds); }));
            string value = Secrets.ExtractSecretValue(item.Text);
            if (!string.IsNullOrEmpty(value))
            {
                var copySecret = ActionPill("仅复制密文", theme.Brand, AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark),
                    delegate { SecureClipboard.WriteText(value, true, SecretCopyPolicy.BurnSeconds); });
                copySecret.Margin = new Thickness(5, 0, 0, 0);
                foot.Children.Add(copySecret);
            }
            foot.Children.Add(new TextBlock
            {
                Text = "点按卡片复制 · " + SecretCopyPolicy.BurnSeconds + " 秒焚毁",
                FontFamily = ModernTheme.UiFont,
                FontSize = 10,
                Foreground = B(theme.Muted),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(6, 0, 0, 0)
            });
            stack.Children.Add(foot);

            var back = new Border
            {
                Background = B(Color.FromRgb(0x1E, 0x1D, 0x1B)),
                BorderBrush = B(Color.FromRgb(0xB6, 0x70, 0x2B)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(8, 8, 8, 6),
                Child = stack,
                MinHeight = 76
            };
            ApplyMask(item, mask);
            return back;
        }

        static void ApplyMask(ClipItem item, TextBlock mask)
        {
            DateTime until;
            if (revealed.TryGetValue(item.Id, out until) && until > DateTime.UtcNow)
            {
                mask.Text = item.Text.Length > 64 ? item.Text.Substring(0, 64) + "…" : item.Text;
            }
            else
            {
                revealed.Remove(item.Id);
                mask.Text = FixedSecretMask;
            }
        }

        /// Bottom chin: left = source dot + app/device + tri-color micro-stripe; right = time + char count/index.
        FrameworkElement BuildChin(ClipItem item, int index)
        {
            var g = new Grid { Margin = new Thickness(2, 6, 6, 1) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            // Left stack: dot + label, tri-color stripe below
            var left = new StackPanel();
            var whoRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            Color dotColor = !string.IsNullOrEmpty(item.PinColorHex)
                ? ModernTheme.ParseHex(item.PinColorHex, theme.Brand)
                : (item.IsLocal ? Color.FromRgb(0xB8, 0xBC, 0xC4) : DeviceStyle.Strip(item.Platform, item.Device));
            whoRow.Children.Add(new Ellipse { Width = 5.5, Height = 5.5, Fill = B(dotColor), Margin = new Thickness(0, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center });

            string who;
            if (item.IsPinnedEntry) who = string.IsNullOrEmpty(item.PinGroup) ? "常驻" : item.PinGroup;
            else if (item.IsLocal) who = string.IsNullOrEmpty(item.SourceApp) ? "本机" : item.SourceApp;
            else who = string.IsNullOrEmpty(item.Device) ? "其他设备" : item.Device;

            whoRow.Children.Add(new TextBlock
            {
                Text = who,
                FontFamily = ModernTheme.UiFont,
                FontSize = 11,
                FontWeight = FontWeights.Medium,
                Foreground = B(theme.Muted),
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxWidth = 86,
                ToolTip = who
            });
            left.Children.Add(whoRow);
            var stripe = new TriColorStripe(theme.Brand) { Margin = new Thickness(0, 4, 0, 0) };
            left.Children.Add(stripe);
            g.Children.Add(left);

            // Right stack: time on top, char count or KB below (never reveal exact secret char count!)
            var right = new StackPanel { HorizontalAlignment = HorizontalAlignment.Right };
            right.Children.Add(new TextBlock
            {
                Text = item.At.ToString("HH:mm", CultureInfo.InvariantCulture),
                FontFamily = ModernTheme.MonoFont,
                FontSize = 11,
                Foreground = B(theme.Muted),
                HorizontalAlignment = HorizontalAlignment.Right
            });

            string subMeta;
            if (item.Secret) subMeta = "密钥";
            else if (item.Kind == ClipKind.Image) subMeta = Math.Max(1, (item.Png == null ? 0 : item.Png.Length) / 1024) + " KB";
            else subMeta = item.Text.Length.ToString("N0", CultureInfo.InvariantCulture) + " 字";

            right.Children.Add(new TextBlock
            {
                Text = subMeta,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 10,
                Foreground = B(Color.FromArgb(0xAA, theme.Muted.R, theme.Muted.G, theme.Muted.B)),
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 1, 0, 0)
            });
            Grid.SetColumn(right, 1);
            g.Children.Add(right);
            return g;
        }

        /// Gallery watermark chin for the 4 PhotoPaperStyle prints:
        /// Left: title/app + platform dot & source/time; Right: red P emblem + vertical divider + pixel dimensions / format.
        FrameworkElement BuildImageChin(ClipItem item, int index, PhotoPaperStyle style, int pixelWidth, int pixelHeight)
        {
            bool isDarkPaper = style == PhotoPaperStyle.DarkroomFilm;
            Color primaryInk = isDarkPaper ? Color.FromRgb(0xF0, 0xED, 0xE6) : Color.FromRgb(0x1C, 0x1C, 0x1E);
            Color mutedInk = isDarkPaper ? Color.FromRgb(0xAD, 0xA8, 0x9E) : Color.FromRgb(0x7E, 0x7E, 0x84);
            Color specInk = isDarkPaper ? Color.FromRgb(0xDE, 0xB8, 0x6B) : Color.FromRgb(0x36, 0x36, 0x3A);
            Color dividerColor = isDarkPaper ? Color.FromArgb(0x2C, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x22, 0x00, 0x00, 0x00);

            var g = new Grid { Margin = new Thickness(1, 6, 1, 1) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            string titleText;
            if (!string.IsNullOrEmpty(item.Title)) titleText = item.Title;
            else if (item.IsPinnedEntry && !string.IsNullOrEmpty(item.PinGroup)) titleText = item.PinGroup;
            else if (!string.IsNullOrEmpty(item.SourceApp)) titleText = item.SourceApp;
            else titleText = "PolaClip";

            string originShort = item.IsLocal ? "本机" : (string.IsNullOrEmpty(item.Device) ? "其他设备" : item.Device);
            Color dotColor = !string.IsNullOrEmpty(item.PinColorHex)
                ? ModernTheme.ParseHex(item.PinColorHex, theme.Brand)
                : (item.IsLocal ? Color.FromRgb(0x9E, 0xA4, 0xAE) : DeviceStyle.Strip(item.Platform, item.Device));

            var left = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) };
            left.Children.Add(new TextBlock
            {
                Text = titleText,
                FontFamily = ModernTheme.UiFont,
                FontSize = 9.5,
                FontWeight = FontWeights.Bold,
                Foreground = B(primaryInk),
                TextTrimming = TextTrimming.CharacterEllipsis,
                ToolTip = titleText
            });
            var metaRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 1.5, 0, 0) };
            metaRow.Children.Add(new Ellipse { Width = 4.5, Height = 4.5, Fill = B(dotColor), Margin = new Thickness(0, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center });
            metaRow.Children.Add(new TextBlock
            {
                Text = originShort + " · " + item.At.ToString("HH:mm", CultureInfo.InvariantCulture),
                FontFamily = ModernTheme.MonoFont,
                FontSize = 7.8,
                Foreground = B(mutedInk),
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxWidth = 86
            });
            left.Children.Add(metaRow);
            g.Children.Add(left);

            var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var emblem = new Border
            {
                Width = 13,
                Height = 13,
                CornerRadius = new CornerRadius(6.5),
                Background = B(Color.FromRgb(0xFF, 0x5A, 0x36)),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = "P",
                    FontFamily = new FontFamily("Georgia, Times New Roman"),
                    FontStyle = FontStyles.Italic,
                    FontWeight = FontWeights.ExtraBold,
                    FontSize = 8.2,
                    Foreground = Brushes.White,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };
            right.Children.Add(emblem);
            right.Children.Add(new Border
            {
                Width = 0.85,
                Height = 15,
                Background = B(dividerColor),
                Margin = new Thickness(4.5, 0, 4.5, 0),
                VerticalAlignment = VerticalAlignment.Center
            });

            var specStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            string dimText = (pixelWidth > 0 && pixelHeight > 0)
                ? (pixelWidth.ToString(CultureInfo.InvariantCulture) + "×" + pixelHeight.ToString(CultureInfo.InvariantCulture))
                : (Math.Max(1, (item.Png == null ? 0 : item.Png.Length) / 1024).ToString(CultureInfo.InvariantCulture) + " KB");
            specStack.Children.Add(new TextBlock
            {
                Text = dimText,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 8.0,
                FontWeight = FontWeights.SemiBold,
                Foreground = B(specInk)
            });
            string fmtText = index < 9
                ? ("PNG · " + (index + 1).ToString("00", CultureInfo.InvariantCulture))
                : "PNG";
            specStack.Children.Add(new TextBlock
            {
                Text = fmtText,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 7.2,
                Foreground = B(mutedInk),
                Margin = new Thickness(0, 0.5, 0, 0)
            });
            right.Children.Add(specStack);

            Grid.SetColumn(right, 1);
            g.Children.Add(right);
            return g;
        }

        /// Photo-paper sleeve archive label header linked to the 4 PhotoPaperStyle themes.
        FrameworkElement BuildTextSleeveHeader(ClipItem item, int index, PhotoPaperStyle style)
        {
            bool isDarkPaper = style == PhotoPaperStyle.DarkroomFilm;
            Color tabBg;
            Color labelInk;
            Color serialInk;
            Color dashColor;
            Color notchBorder;
            if (isDarkPaper)
            {
                tabBg = Color.FromArgb(0x2E, 0xFF, 0xFF, 0xFF);
                labelInk = Color.FromRgb(0xDE, 0xB8, 0x6B);
                serialInk = Color.FromRgb(0xA4, 0xA0, 0x97);
                dashColor = Color.FromArgb(0x36, 0xFF, 0xFF, 0xFF);
                notchBorder = Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF);
            }
            else if (style == PhotoPaperStyle.VintagePolaroid)
            {
                tabBg = Color.FromArgb(0x16, 0x8C, 0x6D, 0x46);
                labelInk = Color.FromRgb(0xC9, 0x45, 0x24);
                serialInk = Color.FromRgb(0x7E, 0x76, 0x6B);
                dashColor = Color.FromArgb(0x52, 0x87, 0x7D, 0x6E);
                notchBorder = Color.FromArgb(0x34, 0x87, 0x7D, 0x6E);
            }
            else if (style == PhotoPaperStyle.PastelDream)
            {
                tabBg = Color.FromArgb(0x52, 0xFF, 0xFF, 0xFF);
                labelInk = Color.FromRgb(0x6D, 0x56, 0x8B);
                serialInk = Color.FromRgb(0x74, 0x79, 0x86);
                dashColor = Color.FromArgb(0x48, 0x7B, 0x86, 0xA6);
                notchBorder = Color.FromArgb(0x36, 0x7B, 0x86, 0xA6);
            }
            else
            {
                tabBg = Color.FromRgb(0xF6, 0xF6, 0xF7);
                labelInk = Color.FromRgb(0xC9, 0x45, 0x24);
                serialInk = Color.FromRgb(0x8A, 0x8C, 0x94);
                dashColor = Color.FromArgb(0x32, 0x1C, 0x1C, 0x1E);
                notchBorder = Color.FromArgb(0x22, 0x1C, 0x1C, 0x1E);
            }

            if (!string.IsNullOrEmpty(item.PinColorHex))
                labelInk = ModernTheme.ParseHex(item.PinColorHex, labelInk);

            var outer = new StackPanel();
            var labelBand = new Grid { Height = 26, Background = B(tabBg) };

            // Subtle thumb-notch arc echoing an archival photo-paper storage sleeve
            var notch = new Border
            {
                Width = 26,
                Height = 6,
                CornerRadius = new CornerRadius(0, 0, 10, 10),
                BorderBrush = B(notchBorder),
                BorderThickness = new Thickness(0.8, 0, 0.8, 0.8),
                Background = B(isDarkPaper ? Color.FromArgb(0x3A, 0x00, 0x00, 0x00) : Color.FromArgb(0x58, 0xFF, 0xFF, 0xFF)),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                IsHitTestVisible = false
            };
            labelBand.Children.Add(notch);

            var row = new Grid { Margin = new Thickness(9, 2, 9, 0), VerticalAlignment = VerticalAlignment.Center };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            Color dotColor = !string.IsNullOrEmpty(item.PinColorHex)
                ? ModernTheme.ParseHex(item.PinColorHex, theme.Brand)
                : (item.IsLocal ? Color.FromRgb(0x9E, 0xA4, 0xAE) : DeviceStyle.Strip(item.Platform, item.Device));
            left.Children.Add(new Ellipse { Width = 5, Height = 5, Fill = B(dotColor), Margin = new Thickness(0, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center });

            string who;
            if (item.IsPinnedEntry) who = string.IsNullOrEmpty(item.PinGroup) ? "常驻档案" : item.PinGroup;
            else if (item.IsLocal) who = string.IsNullOrEmpty(item.SourceApp) ? "本机档案" : item.SourceApp;
            else who = string.IsNullOrEmpty(item.Device) ? "其他设备" : item.Device;

            left.Children.Add(new TextBlock
            {
                Text = who,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 9.2,
                FontWeight = FontWeights.Bold,
                Foreground = B(labelInk),
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxWidth = 104,
                ToolTip = who
            });
            row.Children.Add(left);

            var serial = new TextBlock
            {
                Text = "NO." + Math.Min(99, index + 1).ToString("00", CultureInfo.InvariantCulture),
                FontFamily = ModernTheme.MonoFont,
                FontSize = 8.0,
                FontWeight = FontWeights.Medium,
                Foreground = B(serialInk),
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(serial, 1);
            row.Children.Add(serial);

            labelBand.Children.Add(row);
            outer.Children.Add(labelBand);

            // Delicate dashed tear-line below the archive sleeve header
            var dashed = new Line
            {
                X1 = 0, Y1 = 0.5, X2 = 1, Y2 = 0.5,
                Stretch = Stretch.Fill,
                Height = 1,
                Stroke = B(dashColor),
                StrokeThickness = 0.85,
                StrokeDashArray = new DoubleCollection(new[] { 3.0, 2.5 }),
                SnapsToDevicePixels = true
            };
            outer.Children.Add(dashed);
            return outer;
        }

        /// Body area for the photo-paper sleeve text card (linked ink contrast + MD strip & BigBang pills preserved).
        FrameworkElement BuildTextSleeveBody(ClipItem item, bool horizontalTray, PhotoPaperStyle style)
        {
            bool isDarkPaper = style == PhotoPaperStyle.DarkroomFilm;
            Color inkColor = isDarkPaper ? Color.FromRgb(0xED, 0xEA, 0xE2) : Color.FromRgb(0x23, 0x22, 0x20);
            Color titleColor = isDarkPaper ? Color.FromRgb(0xDE, 0xB8, 0x6B) : theme.Brand;

            var inner = new Grid();
            var stack = new StackPanel { Margin = new Thickness(10, 8, 10, 6) };
            if (!string.IsNullOrEmpty(item.Title))
            {
                stack.Children.Add(new TextBlock
                {
                    Text = item.Title,
                    FontFamily = ModernTheme.UiFont,
                    FontSize = 11.2,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = B(titleColor),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    Margin = new Thickness(0, 0, 0, 2)
                });
            }

            bool isMd = item.LooksMarkdown;
            bool stripped = isMd && IsMarkdownStripped != null && IsMarkdownStripped(item);
            string displayRaw = stripped ? MarkdownStripper.Strip(item.Text) : item.Text;
            string preview = displayRaw.Length > 320 ? displayRaw.Substring(0, 320) : displayRaw;
            var tb = new TextBlock
            {
                Text = preview,
                FontFamily = ModernTheme.MonoFont,
                FontSize = horizontalTray ? 11.2 : 12.0,
                LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
                LineHeight = 16.8,
                TextWrapping = TextWrapping.Wrap,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxHeight = horizontalTray ? (string.IsNullOrEmpty(item.Title) ? 114 : 96) : 68,
                Foreground = B(inkColor)
            };
            stack.Children.Add(tb);
            if (ShowBigBang != null)
            {
                var actions = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Margin = new Thickness(0, 5, 0, 0)
                };
                actions.Children.Add(ActionPill("💥 分词炸开", theme.Brand, isDarkPaper ? Colors.White : theme.Brand,
                    delegate { ShowBigBang(item); }));
                stack.Children.Add(actions);
            }
            inner.Children.Add(stack);

            if (isMd && OnToggleMarkdownStrip != null)
            {
                Color pillBg = stripped
                    ? theme.Brand
                    : (isDarkPaper ? Color.FromArgb(0xE0, 0x26, 0x28, 0x2E) : Color.FromArgb(0xEA, 0xFF, 0xFF, 0xFF));
                var mdPill = new Border
                {
                    Background = B(pillBg),
                    BorderBrush = B(stripped ? theme.Brand : Color.FromArgb(0x66, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                    BorderThickness = new Thickness(0.9),
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(7, 2.5, 7, 2.5),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Bottom,
                    Margin = new Thickness(8, 0, 0, 4),
                    Cursor = Cursors.Hand,
                    Opacity = stripped ? 1.0 : 0.90,
                    ToolTip = stripped ? "已去除 Markdown 标记 · 点击还原原文" : "一键去除 Markdown 标记（同步影响悬浮预览与复制）",
                    Child = new TextBlock
                    {
                        Text = stripped ? "还原 MD" : "去 MD 格式",
                        FontFamily = ModernTheme.UiFont,
                        FontSize = 9.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = B(stripped ? AccentPalette.OnAccentForeground(AccentPalette.CurrentTheme, theme.Dark) : theme.Brand)
                    }
                };
                mdPill.MouseLeftButtonDown += (s, e) => { e.Handled = true; };
                mdPill.MouseLeftButtonUp += (s, e) => { e.Handled = true; OnToggleMarkdownStrip(item); };
                inner.Children.Add(mdPill);
            }
            return inner;
        }

        /// Minimalist micro-barcode footer for the photo-paper sleeve text card.
        FrameworkElement BuildTextSleeveChin(ClipItem item, int index, PhotoPaperStyle style)
        {
            bool isDarkPaper = style == PhotoPaperStyle.DarkroomFilm;
            Color barInk = isDarkPaper ? Color.FromArgb(0x66, 0xEB, 0xE6, 0xDC) : Color.FromArgb(0x52, 0x24, 0x24, 0x28);
            Color mutedInk = isDarkPaper ? Color.FromRgb(0x9E, 0x9A, 0x91) : Color.FromRgb(0x76, 0x78, 0x80);
            Color ruleInk = isDarkPaper ? Color.FromArgb(0x1E, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x16, 0x00, 0x00, 0x00);

            var wrap = new StackPanel();
            wrap.Children.Add(new Border { Height = 0.7, Background = B(ruleInk), Margin = new Thickness(9, 0, 9, 0) });

            var g = new Grid { Margin = new Thickness(9, 4.5, 12, 5.5) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            // Deterministic minimalist archival micro-barcode
            var barcode = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) };
            double[] widths = { 1.4, 0.8, 2.0, 0.8, 1.2, 1.8, 0.8, 1.0, 2.2, 0.8, 1.4, 0.9 };
            long seed = Math.Abs(item.Id * 31 + item.Text.Length);
            for (int i = 0; i < widths.Length; i++)
            {
                double w = widths[(int)((seed + i) % widths.Length)];
                double h = (i == 0 || i == widths.Length - 1 || i % 4 == 0) ? 9.5 : 7.8;
                barcode.Children.Add(new Rectangle
                {
                    Width = w,
                    Height = h,
                    Fill = B(barInk),
                    Margin = new Thickness(0, 0, (i % 3 == 1) ? 1.4 : 0.9, 0),
                    VerticalAlignment = VerticalAlignment.Bottom,
                    SnapsToDevicePixels = true
                });
            }
            left.Children.Add(barcode);

            string countLabel = (item.LooksMarkdown ? "MD · " : "") + item.Text.Length.ToString("N0", CultureInfo.InvariantCulture) + " 字";
            left.Children.Add(new TextBlock
            {
                Text = countLabel,
                FontFamily = ModernTheme.MonoFont,
                FontSize = 8.4,
                Foreground = B(mutedInk),
                VerticalAlignment = VerticalAlignment.Center
            });
            g.Children.Add(left);

            var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            right.Children.Add(new TextBlock
            {
                Text = item.At.ToString("HH:mm", CultureInfo.InvariantCulture),
                FontFamily = ModernTheme.MonoFont,
                FontSize = 8.5,
                Foreground = B(mutedInk),
                VerticalAlignment = VerticalAlignment.Center
            });
            if (index < 9)
            {
                right.Children.Add(new TextBlock
                {
                    Text = " · " + (index + 1).ToString("00", CultureInfo.InvariantCulture),
                    FontFamily = ModernTheme.MonoFont,
                    FontSize = 7.8,
                    Foreground = B(Color.FromArgb(0x99, mutedInk.R, mutedInk.G, mutedInk.B)),
                    VerticalAlignment = VerticalAlignment.Center
                });
            }
            Grid.SetColumn(right, 1);
            g.Children.Add(right);

            wrap.Children.Add(g);
            return wrap;
        }

        // ------------------------------------------------------------------ click / reveal / drag

        void OnClick(ClipItem item, Border card)
        {
            if (IsSelectionMode != null && IsSelectionMode())
            {
                if (OnToggleSelect != null) OnToggleSelect(item);
                else if (onSelect != null) onSelect(item, true, false);
                return;
            }
            if (onSelect != null && (Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Shift)) != ModifierKeys.None)
            { onSelect(item, (Keyboard.Modifiers & ModifierKeys.Control) != ModifierKeys.None, (Keyboard.Modifiers & ModifierKeys.Shift) != ModifierKeys.None); return; }
            // Vault v2: primary click on a secret card = direct 1-click concealed copy.
            // Plaintext is NEVER revealed on screen by clicking — only the 👁 badge or the
            // context-menu 显影 entry calls RevealSecret for a 3-second peek.
            if (onCopy != null) onCopy(item, card);
        }

        /// Secondary secret action (eye badge / context menu): reveal the plaintext on the
        /// live card for SecretRevealSeconds, then re-mask automatically.
        public static void RevealSecret(ClipItem item)
        {
            if (item == null || !item.Secret) return;
            if (SecretRevealSeconds == 0)
                revealed[item.Id] = DateTime.MaxValue;
            else
                revealed[item.Id] = DateTime.UtcNow.AddSeconds(SecretRevealSeconds);
            RefreshLiveMask(item);
            if (SecretRevealSeconds == 0) return;
            var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(SecretRevealSeconds + 0.06) };
            t.Tick += delegate
            {
                t.Stop();
                DateTime u;
                if (revealed.TryGetValue(item.Id, out u) && u <= DateTime.UtcNow.AddMilliseconds(80))
                {
                    revealed.Remove(item.Id);
                    // Look up CURRENT rendered mask by item.Id (Falbe #4)
                    RefreshLiveMask(item);
                }
            };
            t.Start();
        }

        static void RefreshLiveMask(ClipItem item)
        {
            WeakReference wr;
            if (!liveMasks.TryGetValue(item.Id, out wr)) return;
            var mask = wr.Target as TextBlock;
            if (mask != null) ApplyMask(item, mask);
        }

        public static void FlashStamp(FrameworkElement card)
        {
            var b = card as Border;
            var st = b == null ? null : b.Tag as CardState;
            if (st == null) return;
            var stamp = st.Stamp;
            var scale = new ScaleTransform(1.4, 1.4);
            var group = new TransformGroup();
            group.Children.Add(scale);
            group.Children.Add(new RotateTransform(-8));
            stamp.RenderTransform = group;
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(1.4, 1, TimeSpan.FromMilliseconds(110)));
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(1.4, 1, TimeSpan.FromMilliseconds(110)));
            var fade = new DoubleAnimationUsingKeyFrames();
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, KeyTime.FromTimeSpan(TimeSpan.Zero)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(1, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(100))));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(1, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(650))));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(900))));
            stamp.BeginAnimation(UIElement.OpacityProperty, fade);
        }

        void StartDrag(ClipItem item, Border card)
        {
            IList<ClipItem> batch = GetDragItems != null ? GetDragItems(item) : null;
            if (batch == null || batch.Count == 0) batch = new[] { item };

            var pinnedNames = new List<string>();
            var data = new DataObject();
            data.SetData("PolaClipItem", item.Id.ToString(CultureInfo.InvariantCulture));

            var images = new List<ClipItem>();
            var texts = new List<string>();
            for (int i = 0; i < batch.Count; i++)
            {
                var it = batch[i];
                if (it == null) continue;
                if (it.Kind == ClipKind.Image && it.Png != null && it.Png.Length > 0) images.Add(it);
                else if (it.Kind == ClipKind.Text && !string.IsNullOrEmpty(it.Text))
                {
                    bool strip = it.LooksMarkdown && IsMarkdownStripped != null && IsMarkdownStripped(it);
                    texts.Add(strip ? MarkdownStripper.Strip(it.Text) : it.Text);
                }
            }

            if (images.Count > 0)
            {
                if (images.Count == 1)
                {
                    try
                    {
                        var bi = new BitmapImage();
                        bi.BeginInit();
                        bi.CacheOption = BitmapCacheOption.OnLoad;
                        bi.StreamSource = new MemoryStream(images[0].Png);
                        bi.EndInit();
                        bi.Freeze();
                        data.SetImage(bi);
                    }
                    catch (Exception) { }
                }
                try
                {
                    var files = new System.Collections.Specialized.StringCollection();
                    for (int i = 0; i < images.Count; i++)
                    {
                        string path = SyncTemp.Store.PutPinned(images[i].TempName, images[i].Png, TimeSpan.FromMinutes(10));
                        files.Add(path);
                        pinnedNames.Add(images[i].TempName);
                    }
                    if (files.Count > 0) data.SetFileDropList(files);
                }
                catch (Exception) { }
            }
            if (texts.Count > 0)
            {
                data.SetText(string.Join("\n", texts.ToArray()), TextDataFormat.UnicodeText);
            }

            if (onDragState != null) onDragState(true);
            try
            {
                if (batch.Count == 1 && ShowStickyDropDock != null) ShowStickyDropDock(item);
                DragDrop.DoDragDrop(card, data, DragDropEffects.Copy);
            }
            catch (Exception) { }
            finally
            {
                if (onDragState != null) onDragState(false);
                for (int i = 0; i < pinnedNames.Count; i++) SyncTemp.Store.PinFor(pinnedNames[i], TimeSpan.FromMinutes(2));
            }
        }

        void PlayDevelop(ClipItem item, Border card, FrameworkElement photo, int index)
        {
            if (item.IsPinnedEntry) return;
            if (!developed.Add(item.Id)) return;
            if ((DateTime.Now - item.At).TotalSeconds > 3) return;
            var drop = new TranslateTransform(0, -10);
            var tg = card.RenderTransform as TransformGroup;
            if (tg != null) tg.Children.Add(drop);
            var begin = TimeSpan.FromMilliseconds(Math.Min(index, 6) * 28);
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            drop.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(-10, 0, TimeSpan.FromMilliseconds(220)) { BeginTime = begin, EasingFunction = ease });
            card.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(200)) { BeginTime = begin, EasingFunction = ease });
        }
    }
}
