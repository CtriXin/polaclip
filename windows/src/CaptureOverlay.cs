using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using Forms = System.Windows.Forms;

namespace PolaClip
{
    /// Pure animation curves & 0.6s dedup math shared by CaptureOverlayWindow and headless tests.
    static class CaptureAnimationMath
    {
        /// Quintic C² smootherstep (6x⁵ - 15x⁴ + 10x³): zero velocity AND zero acceleration kinks at 0 and 1.
        public static double SmootherStep(double value)
        {
            double x = Math.Max(0.0, Math.Min(1.0, value));
            return x * x * x * (x * (x * 6.0 - 15.0) + 10.0);
        }

        public static double SmoothStep(double value)
        {
            double x = Math.Max(0.0, Math.Min(1.0, value));
            return x * x * (3.0 - 2.0 * x);
        }

        public static double EaseOutCubic(double value)
        {
            double x = Math.Max(0.0, Math.Min(1.0, value));
            double inv = 1.0 - x;
            return 1.0 - inv * inv * inv;
        }

        public static double EaseInOutCubic(double value)
        {
            double x = Math.Max(0.0, Math.Min(1.0, value));
            return x < 0.5 ? 4.0 * x * x * x : 1.0 - Math.Pow(-2.0 * x + 2.0, 3.0) / 2.0;
        }

        public static double EaseOutBackSoft(double value)
        {
            double x = Math.Max(0.0, Math.Min(1.0, value));
            const double c1 = 0.85;
            const double c3 = c1 + 1.0;
            double shifted = x - 1.0;
            return 1.0 + c3 * shifted * shifted * shifted + c1 * shifted * shifted;
        }

        public static bool ShouldDedup(string lastKey, double lastSeconds, string nextKey, double nowSeconds)
        {
            if (string.IsNullOrEmpty(lastKey) || string.IsNullOrEmpty(nextKey)) return false;
            return string.Equals(lastKey, nextKey, StringComparison.Ordinal) && (nowSeconds - lastSeconds) < 0.6;
        }
    }

    /// Click-through, capture-excluded 60fps GPU-cached screenshot animation overlay matching macOS Build 49:
    /// - DynamicIsland (灵动条收片): sleek 118x32 top black capsule bar with minimalist vermilion red dot on left
    ///   and Polaroid thumbnail gliding cleanly out on right (zero per-frame blur effects).
    /// - GhostLens (快门拍照动效): 1.38s C² quintic continuous choreography reusing GPU-cached PolaroidChassis
    ///   with right-to-left atmospheric opacity fade -> warm Xenon flash bloom -> 3D bottom-slot Bézier ejection
    ///   beside camera shoulder -> smooth upward arc docking into top black capsule -> clean dissolve-to-zero exit.
    sealed class CaptureOverlayWindow : ScreenWindow
    {
        readonly Grid stage = new Grid { IsHitTestVisible = false };
        int animToken;
        EventHandler renderTick;

        public CaptureOverlayWindow()
        {
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            ShowActivated = false;
            Topmost = true;
            Focusable = false;
            IsHitTestVisible = false;
            Content = stage;
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            IntPtr hwnd = new WindowInteropHelper(this).Handle;
            Native.SetExStyle(hwnd, Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW | Native.WS_EX_TRANSPARENT, true);
            Native.ExcludeFromCapture(hwnd);
            HwndSource.FromHwnd(hwnd).AddHook(delegate (IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled)
            {
                if (msg == Native.WM_MOUSEACTIVATE) { handled = true; return new IntPtr(Native.MA_NOACTIVATE); }
                return IntPtr.Zero;
            });
        }

        public void RefreshCaptureProtection()
        {
            if (IsVisible)
            {
                IntPtr h = new WindowInteropHelper(this).Handle;
                if (h != IntPtr.Zero) Native.ExcludeFromCapture(h);
            }
        }

        public void Cancel()
        {
            animToken++;
            if (renderTick != null)
            {
                CompositionTarget.Rendering -= renderTick;
                renderTick = null;
            }
            stage.Children.Clear();
            if (IsVisible) Hide();
        }

        static BitmapSource DecodePreview(byte[] png)
        {
            if (png == null || png.Length == 0) return null;
            try
            {
                var bi = new BitmapImage();
                bi.BeginInit();
                bi.CacheOption = BitmapCacheOption.OnLoad;
                bi.DecodePixelWidth = 320;
                bi.StreamSource = new MemoryStream(png);
                bi.EndInit();
                bi.Freeze();
                return bi;
            }
            catch (Exception) { return null; }
        }

        static BitmapSource BuildSamplePrintBitmap()
        {
            var dv = new DrawingVisual();
            using (var dc = dv.RenderOpen())
            {
                var sky = new LinearGradientBrush(Color.FromRgb(0x6D, 0x98, 0xBD), Color.FromRgb(0xD8, 0xE6, 0xF2), 90);
                dc.DrawRectangle(sky, null, new Rect(0, 0, 240, 180));
                var sun = new RadialGradientBrush(Color.FromArgb(0xEE, 0xFF, 0xF5, 0xD8), Colors.Transparent);
                dc.DrawEllipse(sun, null, new Point(176, 48), 44, 44);
                var m1 = new StreamGeometry();
                using (var s = m1.Open())
                {
                    s.BeginFigure(new Point(0, 140), true, true);
                    s.LineTo(new Point(78, 76), true, false);
                    s.LineTo(new Point(156, 140), true, false);
                    s.LineTo(new Point(156, 180), true, false);
                    s.LineTo(new Point(0, 180), true, false);
                }
                m1.Freeze();
                dc.DrawGeometry(new SolidColorBrush(Color.FromRgb(0x47, 0x5D, 0x73)), null, m1);
                var m2 = new StreamGeometry();
                using (var s = m2.Open())
                {
                    s.BeginFigure(new Point(82, 152), true, true);
                    s.LineTo(new Point(168, 88), true, false);
                    s.LineTo(new Point(240, 148), true, false);
                    s.LineTo(new Point(240, 180), true, false);
                    s.LineTo(new Point(82, 180), true, false);
                }
                m2.Freeze();
                dc.DrawGeometry(new SolidColorBrush(Color.FromRgb(0x31, 0x42, 0x54)), null, m2);
                dc.DrawRectangle(new SolidColorBrush(Color.FromRgb(0x28, 0x3A, 0x4C)), null, new Rect(0, 142, 240, 38));
                dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(0x88, 0xFF, 0xFF, 0xFF)), null, new Rect(0, 142, 240, 2));
            }
            var rtb = new RenderTargetBitmap(240, 180, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(dv);
            rtb.Freeze();
            return rtb;
        }

        public void Play(byte[] png, ScreenshotAnimationStyle style, Forms.Screen screen, EdgeConfig cfg, System.Drawing.Rectangle? openTrayBoundsPx)
        {
            if (style == ScreenshotAnimationStyle.Off || screen == null) { Cancel(); return; }
            Cancel();
            int token = ++animToken;
            BitmapSource thumb = DecodePreview(png) ?? BuildSamplePrintBitmap();
            double scale = Screens.ScaleOf(screen);
            if (style == ScreenshotAnimationStyle.DynamicIsland)
                PlayCompactIsland(token, thumb, screen, scale);
            else
                PlayGhostLensChoreography(token, thumb, screen, scale, cfg, openTrayBoundsPx);
        }

        public void PlayDemo(ScreenshotAnimationStyle style, Forms.Screen screen, EdgeConfig cfg, System.Drawing.Rectangle? openTrayBoundsPx)
        {
            ScreenshotAnimationStyle effective = style == ScreenshotAnimationStyle.Off ? ScreenshotAnimationStyle.GhostLens : style;
            Play(null, effective, screen ?? Screens.UnderPointer(), cfg ?? EdgeConfig.Load(), openTrayBoundsPx);
        }

        void ShowTopmost(System.Drawing.Rectangle px)
        {
            Place(px);
            if (!IsVisible) Show();
            IntPtr h = new WindowInteropHelper(this).Handle;
            Native.ExcludeFromCapture(h);
            Native.SetWindowPos(h, Native.HWND_TOPMOST, 0, 0, 0, 0,
                Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        }

        static FrameworkElement BuildPolaroidPrintCard(BitmapSource thumb, double width, double height, double border, double cornerRadius, out Border developHaze)
        {
            double chin = Math.Min(height * 0.19, border * 3.8);
            var img = new Image
            {
                Source = thumb,
                Stretch = Stretch.UniformToFill,
                SnapsToDevicePixels = true
            };
            var photoWell = new Border
            {
                Background = ModernTheme.B(Color.FromRgb(0xEA, 0xEC, 0xEE)),
                ClipToBounds = true,
                Child = img
            };
            var grid = new Grid();
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(chin) });
            photoWell.Margin = new Thickness(border, border, border, 0);
            Grid.SetRow(photoWell, 0);
            grid.Children.Add(photoWell);

            developHaze = new Border
            {
                CornerRadius = new CornerRadius(cornerRadius),
                Background = Brushes.White,
                Opacity = 0,
                IsHitTestVisible = false
            };

            var layered = new Grid();
            layered.Children.Add(grid);
            layered.Children.Add(developHaze);

            var card = new Border
            {
                Width = width,
                Height = height,
                CornerRadius = new CornerRadius(cornerRadius),
                Background = ModernTheme.B(Color.FromRgb(0xFB, 0xF9, 0xF4)),
                BorderBrush = ModernTheme.B(Color.FromArgb(0x24, 0x00, 0x00, 0x00)),
                BorderThickness = new Thickness(0.8),
                ClipToBounds = true,
                CacheMode = new BitmapCache { RenderAtScale = 1.0, EnableClearType = false },
                Child = layered
            };
            return card;
        }

        static Grid BuildMinimalRedDot(double diameter, out ScaleTransform pressScale, out Ellipse halo)
        {
            var stops = AccentPalette.ShutterGradient(AccentPalette.CurrentTheme);
            var fill = new RadialGradientBrush { Center = new Point(0.28, 0.28), GradientOrigin = new Point(0.28, 0.28), RadiusX = 0.85, RadiusY = 0.85 };
            fill.GradientStops.Add(new GradientStop(stops[0], 0));
            fill.GradientStops.Add(new GradientStop(stops[1], 0.55));
            fill.GradientStops.Add(new GradientStop(stops[2], 1));

            var accent = AccentPalette.Brand(AccentPalette.CurrentTheme, true);
            var haloBrush = new RadialGradientBrush(Color.FromArgb(0xCC, accent.R, accent.G, accent.B), Colors.Transparent);
            halo = new Ellipse
            {
                Width = diameter * 2.8,
                Height = diameter * 2.8,
                Fill = haloBrush,
                Opacity = 0.28,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };

            pressScale = new ScaleTransform(1, 1);
            var core = new Ellipse
            {
                Width = diameter,
                Height = diameter,
                Fill = fill,
                Stroke = ModernTheme.B(Color.FromArgb(0x52, 0xFF, 0xFF, 0xFF)),
                StrokeThickness = 0.6,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = pressScale
            };

            var box = new Grid { Width = diameter * 2.8, Height = diameter * 2.8 };
            box.Children.Add(halo);
            box.Children.Add(core);
            return box;
        }

        // ------------------------------------------------------------------ Mode 1: Compact Minimalist Top Capsule (DynamicIsland)

        void PlayCompactIsland(int token, BitmapSource thumb, Forms.Screen screen, double scale)
        {
            const double fullW = 118.0;
            const double fullH = 32.0;
            const double collapsedW = 42.0;

            int wPx = (int)Math.Round(fullW * scale);
            int hPx = (int)Math.Round(fullH * scale);
            var b = screen.Bounds;
            int x = b.Left + (b.Width - wPx) / 2;
            int y = b.Top;

            var capsule = new Border
            {
                Width = collapsedW,
                Height = fullH,
                Background = Brushes.Black,
                CornerRadius = new CornerRadius(0, 0, 12, 12),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                ClipToBounds = true,
                Opacity = 0
            };

            var canvas = new Canvas { Width = fullW, Height = fullH };

            // Minimalist vermilion red dot on LEFT (x=22) — mirrors macOS c9c49ae & 742a750
            ScaleTransform dotScale;
            Ellipse dotHalo;
            var dotBox = BuildMinimalRedDot(7.5, out dotScale, out dotHalo);
            Canvas.SetLeft(dotBox, 22.0 - dotBox.Width * 0.5);
            Canvas.SetTop(dotBox, fullH * 0.5 - dotBox.Height * 0.5);
            canvas.Children.Add(dotBox);

            // GPU-cached Polaroid mini print gliding smoothly out on RIGHT (x=26 -> fullW-28)
            Border ignoredHaze;
            var thumbCard = BuildPolaroidPrintCard(thumb, 28, 22, 1.5, 2.5, out ignoredHaze);
            var thumbScale = new ScaleTransform(0.26, 0.26);
            var thumbRot = new RotateTransform(7);
            var thumbTg = new TransformGroup();
            thumbTg.Children.Add(thumbScale);
            thumbTg.Children.Add(thumbRot);
            thumbCard.RenderTransformOrigin = new Point(0.5, 0.5);
            thumbCard.RenderTransform = thumbTg;
            thumbCard.Opacity = 0;
            Canvas.SetTop(thumbCard, (fullH - 22.0) * 0.5);
            Canvas.SetLeft(thumbCard, 26.0 - 14.0);
            canvas.Children.Add(thumbCard);

            capsule.Child = canvas;
            stage.Children.Add(capsule);
            ShowTopmost(new System.Drawing.Rectangle(x, y, wPx, hPx));

            var start = DateTime.UtcNow;
            renderTick = delegate
            {
                if (token != animToken) { Cancel(); return; }
                double t = (DateTime.UtcNow - start).TotalSeconds;
                if (t >= 0.94) { Cancel(); return; }

                double openP = CaptureAnimationMath.EaseOutCubic(t / 0.15);
                double closeP = CaptureAnimationMath.EaseInOutCubic((t - 0.74) / 0.16);
                double expand = Math.Max(0.0, Math.Min(1.0, openP * (1.0 - closeP)));
                capsule.Width = Math.Max(18.0, collapsedW + (fullW - collapsedW) * expand);
                double wholeFade = Math.Min(1.0, CaptureAnimationMath.EaseOutCubic(t / 0.06))
                                 * (1.0 - CaptureAnimationMath.SmoothStep((t - 0.80) / 0.11));
                capsule.Opacity = wholeFade;

                double flashRise = CaptureAnimationMath.EaseOutCubic(t / 0.035);
                double flashDecay = 1.0 - CaptureAnimationMath.EaseOutCubic((t - 0.04) / 0.15);
                double flashI = Math.Max(0.0, Math.Min(1.0, flashRise * flashDecay));
                double press = Math.Max(0.0, Math.Min(1.0, CaptureAnimationMath.EaseOutCubic(t / 0.03) * (1.0 - CaptureAnimationMath.EaseOutCubic((t - 0.04) / 0.10))));

                double ejectP = CaptureAnimationMath.EaseOutBackSoft((t - 0.14) / 0.22);
                double ejectA = CaptureAnimationMath.SmoothStep((t - 0.13) / 0.08);
                double retire = 1.0 - CaptureAnimationMath.SmoothStep((t - 0.70) / 0.11);
                double contentA = CaptureAnimationMath.SmoothStep(t / 0.07) * retire;

                dotScale.ScaleX = dotScale.ScaleY = 1.0 - 0.22 * press;
                dotHalo.Opacity = 0.24 + 0.62 * flashI;
                dotBox.Opacity = contentA;

                double thumbCenterX = 26.0 + ((fullW - 28.0) - 26.0) * ejectP;
                Canvas.SetLeft(thumbCard, thumbCenterX - 14.0);
                double sc = 0.26 + 0.74 * ejectP;
                thumbScale.ScaleX = thumbScale.ScaleY = sc;
                thumbRot.Angle = (1.0 - ejectP) * 7.0;
                thumbCard.Opacity = t >= 0.12 ? (ejectA * retire) : 0.0;
            };
            CompositionTarget.Rendering += renderTick;
        }

        // ------------------------------------------------------------------ Mode 2: 1.38s C² Quintic Polaroid-to-Notch Choreography (GhostLens)

        void PlayGhostLensChoreography(int token, BitmapSource thumb, Forms.Screen screen, double scale, EdgeConfig cfg, System.Drawing.Rectangle? openTrayBoundsPx)
        {
            var sb = screen.Bounds;
            var sw = screen.WorkingArea;
            double scrW = sb.Width / scale;
            double scrH = sb.Height / scale;
            double waTop = (sw.Top - sb.Top) / scale;

            TrayCardSize csz = cfg != null ? cfg.CardSize : TrayCardSize.Medium;
            double cardW = csz == TrayCardSize.Small ? 146.0 : (csz == TrayCardSize.Large ? 196.0 : 170.0);
            double cardH = csz == TrayCardSize.Small ? 172.0 : (csz == TrayCardSize.Large ? 228.0 : 198.0);
            double widthFrac = EdgeConfig.Clamp(cfg != null ? cfg.TrayWidthPct : 68.0, 40.0, 90.0) / 100.0;

            double trayW, trayH, trayX, trayY;
            if (openTrayBoundsPx.HasValue)
            {
                var r = openTrayBoundsPx.Value;
                trayW = r.Width / scale;
                trayH = r.Height / scale;
                trayX = (r.Left - sb.Left) / scale;
                trayY = (r.Top - sb.Top) / scale;
            }
            else
            {
                trayW = Math.Min(Math.Max(520.0, scrW * widthFrac), scrW - 24.0);
                trayH = cardH + 74.0;
                trayX = Math.Round((scrW - trayW) * 0.5);
                trayY = waTop + 10.0;
            }

            const double gripW = 116.0;
            const double topBarH = 40.0;
            double bodyW = Math.Max(220.0, trayW - gripW);
            double bodyH = Math.Max(140.0, trayH - topBarH);

            double panelLeft = Math.Max(0.0, Math.Min(trayX - 24.0, scrW * 0.5 - 80.0));
            double panelRight = Math.Min(scrW, Math.Max(trayX + trayW + 24.0, scrW * 0.5 + 80.0));
            double panelW = Math.Max(320.0, panelRight - panelLeft);
            double panelH = Math.Min(scrH, trayY + trayH + 46.0);

            double bodyOriginX = trayX - panelLeft;
            double bodyOriginY = trayY + topBarH;
            var optics = PolaroidOptics.Compute(bodyW, bodyH);

            // Right-to-left atmospheric opacity gradient across ghost camera (crisp print left -> flash -> soft lens right)
            double bw = Math.Max(1.0, bodyW);
            double flashStop = Math.Min(0.82, Math.Max(0.10, optics.FlashCenter.X / bw));
            double lensCenterStop = Math.Min(0.95, Math.Max(flashStop + 0.06, optics.LensCenter.X / bw));
            double lensRightStop = Math.Min(1.0, Math.Max(lensCenterStop + 0.03, (optics.LensCenter.X + optics.LensDiam * 0.48) / bw));

            var camMask = new LinearGradientBrush { StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5) };
            camMask.GradientStops.Add(new GradientStop(Color.FromArgb(255, 255, 255, 255), 0.0));
            camMask.GradientStops.Add(new GradientStop(Color.FromArgb(245, 255, 255, 255), flashStop));
            camMask.GradientStops.Add(new GradientStop(Color.FromArgb(118, 255, 255, 255), lensCenterStop));
            camMask.GradientStops.Add(new GradientStop(Color.FromArgb(16, 255, 255, 255), lensRightStop));
            camMask.GradientStops.Add(new GradientStop(Color.FromArgb(0, 255, 255, 255), 1.0));

            bool isDark = Theme.Current().Dark;
            BitmapSource camBmp = PolaroidChassis.RenderCached(bodyW, bodyH, isDark, false, false, 0, false, 0, 60, scale);
            var camShift = new TranslateTransform(0, -5);
            var camImg = new Image
            {
                Source = camBmp,
                Width = bodyW,
                Height = bodyH,
                OpacityMask = camMask,
                Opacity = 0,
                RenderTransform = camShift,
                CacheMode = new BitmapCache { RenderAtScale = 1.0 }
            };

            // Radial Xenon Flash Bloom (pure GPU ellipse, zero BlurEffect)
            Point flashPt = new Point(bodyOriginX + optics.FlashCenter.X, bodyOriginY + optics.FlashCenter.Y);
            double bloomW = optics.FlashSize.Width * 1.9;
            double bloomH = optics.FlashSize.Height * 2.2;
            var bloomBrush = new RadialGradientBrush { Center = new Point(0.5, 0.5), GradientOrigin = new Point(0.5, 0.5), RadiusX = 0.5, RadiusY = 0.5 };
            bloomBrush.GradientStops.Add(new GradientStop(Color.FromArgb(0xEB, 0xFF, 0xFA, 0xE8), 0.0));
            bloomBrush.GradientStops.Add(new GradientStop(Color.FromArgb(0x66, 0xFF, 0xEB, 0xC7), 0.45));
            bloomBrush.GradientStops.Add(new GradientStop(Colors.Transparent, 1.0));
            var flashBloom = new Ellipse
            {
                Width = bloomW,
                Height = bloomH,
                Fill = bloomBrush,
                Opacity = 0,
                RenderTransform = camShift
            };

            // Warm slit lip glow while photo emerges
            Point slotPt = new Point(bodyOriginX + optics.SlotCenter.X, bodyOriginY + optics.SlotCenter.Y);
            var accent = AccentPalette.Brand(AccentPalette.CurrentTheme, isDark);
            var slitBrush = new RadialGradientBrush(Color.FromArgb(0x55, accent.R, accent.G, accent.B), Colors.Transparent);
            var slotGlow = new Ellipse
            {
                Width = optics.SlotWidth * 0.90,
                Height = 10.0,
                Fill = slitBrush,
                Opacity = 0
            };

            // Top-center black capsule receiver (118x32)
            const double islandW = 118.0;
            const double islandH = 32.0;
            const double islandCollapsedW = 42.0;
            double islandMidX = (scrW * 0.5) - panelLeft;
            double islandMidY = islandH * 0.5;
            ScaleTransform rDotScale;
            Ellipse rDotHalo;
            var receiverDot = BuildMinimalRedDot(7.0, out rDotScale, out rDotHalo);
            var receiverCanvas = new Canvas { Width = islandW, Height = islandH };
            Canvas.SetLeft(receiverDot, 22.0 - receiverDot.Width * 0.5);
            Canvas.SetTop(receiverDot, islandH * 0.5 - receiverDot.Height * 0.5);
            receiverCanvas.Children.Add(receiverDot);

            var receiverBorder = new Border
            {
                Width = islandCollapsedW,
                Height = islandH,
                Background = Brushes.Black,
                BorderBrush = new SolidColorBrush(Color.FromArgb(0, 255, 255, 255)),
                BorderThickness = new Thickness(0.9),
                CornerRadius = new CornerRadius(0, 0, 12, 12),
                ClipToBounds = true,
                Opacity = 0,
                Child = receiverCanvas
            };

            // GPU-cached Hero Polaroid Print
            Border printHaze;
            var printCard = BuildPolaroidPrintCard(thumb, cardW, cardH, 7.0, 7.0, out printHaze);
            var printScale = new ScaleTransform(0.55, 0.55);
            var printSkew = new SkewTransform(0, 0);
            var printRot = new RotateTransform(0);
            var printTg = new TransformGroup();
            printTg.Children.Add(printScale);
            printTg.Children.Add(printSkew);
            printTg.Children.Add(printRot);
            printCard.RenderTransformOrigin = new Point(0.5, 0.5);
            printCard.RenderTransform = printTg;
            printCard.Opacity = 0;

            var canvas = new Canvas { Width = panelW, Height = panelH };
            Canvas.SetLeft(camImg, bodyOriginX);
            Canvas.SetTop(camImg, bodyOriginY);
            canvas.Children.Add(camImg);

            Canvas.SetLeft(flashBloom, flashPt.X - bloomW * 0.5);
            Canvas.SetTop(flashBloom, flashPt.Y - bloomH * 0.5);
            canvas.Children.Add(flashBloom);

            Canvas.SetLeft(slotGlow, slotPt.X - slotGlow.Width * 0.5);
            Canvas.SetTop(slotGlow, slotPt.Y - slotGlow.Height * 0.5);
            canvas.Children.Add(slotGlow);

            Canvas.SetTop(receiverBorder, 0);
            Canvas.SetLeft(receiverBorder, islandMidX - islandCollapsedW * 0.5);
            canvas.Children.Add(receiverBorder);

            canvas.Children.Add(printCard);
            stage.Children.Add(canvas);

            int xPx = sb.Left + (int)Math.Round(panelLeft * scale);
            int yPx = sb.Top;
            int wPx = (int)Math.Round(panelW * scale);
            int hPx = (int)Math.Round(panelH * scale);
            ShowTopmost(new System.Drawing.Rectangle(xPx, yPx, wPx, hPx));

            // Pre-compute trajectory anchors matching macOS trayStage
            double minLeftX = bodyOriginX + 22.0 + cardW * 0.5;
            double shoulderLeftX = Math.Max(18.0, optics.FlashLeftX - optics.LensDiam * 0.42);
            double besideCameraX = bodyOriginX + shoulderLeftX - cardW * 0.5 - 24.0;
            double restX = Math.Max(minLeftX, besideCameraX);
            double restY = bodyOriginY + 14.0 + cardH * 0.5;
            double dockX = islandMidX + 24.0;
            double dockY = islandMidY;
            double tuckEndX = islandMidX + 8.0;
            double slitFitScale = Math.Min(0.72, Math.Max(0.46, (optics.SlotWidth * 0.80) / Math.Max(1.0, cardW)));
            double notchThumbScale = Math.Min(26.0 / Math.Max(1.0, cardW), 21.0 / Math.Max(1.0, cardH));

            double startX = slotPt.X;
            double startY = slotPt.Y + 8.0;
            double emergeCtrlX = (startX + restX) * 0.42;
            double emergeCtrlY = startY + 14.0;
            double flyCtrlX = (restX + dockX) * 0.50 + 18.0;
            double flyCtrlY = Math.Min(restY, dockY) + 14.0;

            var start = DateTime.UtcNow;
            renderTick = delegate
            {
                if (token != animToken) { Cancel(); return; }
                double t = (DateTime.UtcNow - start).TotalSeconds;
                if (t >= 1.40) { Cancel(); return; }

                // 1. Camera silky C² breath: rise (0..0.16s) -> soft exhale down (0.18..0.70s) to exact 0.0
                double camIn = CaptureAnimationMath.SmootherStep(t / 0.16);
                double camRecede = CaptureAnimationMath.SmootherStep((t - 0.18) / 0.24);
                double camOut = CaptureAnimationMath.SmootherStep((t - 0.40) / 0.30);
                double ghostCameraOpacity = camIn * (0.82 - 0.54 * camRecede) * (1.0 - camOut);
                camImg.Opacity = ghostCameraOpacity;
                camShift.Y = (1.0 - camIn) * -5.0;

                // 2. Smooth warm radial Xenon flash bloom + slit lip glow
                double flashUp = CaptureAnimationMath.SmootherStep((t - 0.04) / 0.06);
                double flashDown = 1.0 - CaptureAnimationMath.SmootherStep((t - 0.10) / 0.18);
                flashBloom.Opacity = flashUp * flashDown;
                double sGlow = CaptureAnimationMath.SmootherStep((t - 0.12) / 0.10)
                             * (1.0 - CaptureAnimationMath.SmootherStep((t - 0.28) / 0.18))
                             * (1.0 - camOut);
                slotGlow.Opacity = sGlow;

                // 3. Overlapped continuous print flight (quintic C² smootherstep everywhere)
                double emerge = CaptureAnimationMath.SmootherStep((t - 0.14) / 0.44);
                double fly = CaptureAnimationMath.SmootherStep((t - 0.54) / 0.52);
                double tuck = CaptureAnimationMath.SmootherStep((t - 1.04) / 0.28);

                double emt = 1.0 - emerge;
                double p1X = emt * emt * startX + 2.0 * emt * emerge * emergeCtrlX + emerge * emerge * restX;
                double p1Y = emt * emt * startY + 2.0 * emt * emerge * emergeCtrlY + emerge * emerge * restY;

                double fmt = 1.0 - fly;
                double p2X = fmt * fmt * p1X + 2.0 * fmt * fly * flyCtrlX + fly * fly * dockX;
                double p2Y = fmt * fmt * p1Y + 2.0 * fmt * fly * flyCtrlY + fly * fly * dockY;

                double posX = p2X + (tuckEndX - p2X) * tuck;
                double posY = p2Y;

                double heroScale = slitFitScale + (1.0 - slitFitScale) * emerge;
                double sc = (heroScale + (notchThumbScale - heroScale) * fly) * (1.0 - 0.22 * tuck);

                // Perspective pitch simulation (70 deg flat paper emerging from bottom slit -> upright 0 deg)
                double pitchRad = (70.0 * Math.Pow(1.0 - emerge, 1.35)) * Math.PI / 180.0;
                double foreshortenY = Math.Max(0.36, Math.Cos(pitchRad));
                printScale.ScaleX = sc;
                printScale.ScaleY = sc * foreshortenY;
                printSkew.AngleX = -5.5 * Math.Sin(Math.PI * emerge);
                printRot.Angle = -6.5 * Math.Sin(Math.PI * fly);

                printHaze.Opacity = 0.34 * Math.Pow(1.0 - emerge, 1.4);
                double printIn = CaptureAnimationMath.SmootherStep((t - 0.14) / 0.10);
                double printLinearOut = 1.0 - Math.Min(1.0, Math.Max(0.0, (t - 1.10) / 0.26));
                printCard.Opacity = t >= 0.135 ? (printIn * printLinearOut * 0.96) : 0.0;
                Canvas.SetLeft(printCard, posX - cardW * 0.5);
                Canvas.SetTop(printCard, posY - cardH * 0.5);

                // 4. Top-center black capsule receiver bloom & retract
                double notchOpen = CaptureAnimationMath.SmootherStep((t - 0.62) / 0.28);
                double notchClose = CaptureAnimationMath.SmootherStep((t - 1.06) / 0.28);
                double notchExpand = Math.Max(0.0, Math.Min(1.0, notchOpen * (1.0 - notchClose)));
                double curW = Math.Max(18.0, islandCollapsedW + (islandW - islandCollapsedW) * notchExpand);
                receiverBorder.Width = curW;
                Canvas.SetLeft(receiverBorder, islandMidX - curW * 0.5);

                double notchFade = CaptureAnimationMath.SmootherStep((t - 0.62) / 0.16)
                                 * (1.0 - Math.Min(1.0, Math.Max(0.0, (t - 1.14) / 0.22)));
                receiverBorder.Opacity = t >= 0.58 ? notchFade : 0.0;
                receiverDot.Opacity = notchExpand;

                double dockGlow = CaptureAnimationMath.SmootherStep((t - 0.98) / 0.10)
                                * (1.0 - CaptureAnimationMath.SmootherStep((t - 1.08) / 0.16));
                rDotHalo.Opacity = 0.24 + 0.60 * dockGlow;
                receiverBorder.BorderBrush = new SolidColorBrush(Color.FromArgb((byte)Math.Round(dockGlow * 52.0), 255, 255, 255));
            };
            CompositionTarget.Rendering += renderTick;
        }
    }
}
