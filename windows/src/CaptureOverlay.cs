using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using Forms = System.Windows.Forms;

namespace PolaClip
{
    /// Pure animation curves & 0.6s dedup math shared by CaptureOverlayWindow and headless tests.
    static class CaptureAnimationMath
    {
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

    /// Click-through, capture-excluded 60fps screenshot animation overlay matching macOS Build 29:
    /// - DynamicIsland (default on plain Windows monitors): compact 124x34 top black capsule bar;
    ///   Beat 1 (0..0.15s) 0ms shutter press + warm Xenon flash bloom, Beat 2 (0.14..0.36s) print emerges
    ///   from camera lens and glides left, Beat 3 (0.36..0.70s) hold, Beat 4 (0.70..0.90s) tuck & fade.
    /// - GhostLens (快门拍照动效): transparent tray-aligned Fresnel flash + macro lens with gray center core;
    ///   Beat 1 (0..0.13s) flash, Beat 2 (0.10..0.22s) print develops, Beat 3 (0.21..0.50s) shrinks into core.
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

        static BitmapImage DecodePreview(byte[] png)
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

        public void Play(byte[] png, ScreenshotAnimationStyle style, Forms.Screen screen, EdgeConfig cfg, System.Drawing.Rectangle? openTrayBoundsPx)
        {
            if (style == ScreenshotAnimationStyle.Off || screen == null) { Cancel(); return; }
            Cancel();
            int token = ++animToken;
            BitmapImage thumb = DecodePreview(png);
            double scale = Screens.ScaleOf(screen);
            if (style == ScreenshotAnimationStyle.DynamicIsland)
                PlayCompactIsland(token, thumb, screen, scale);
            else
                PlayLensAbsorb(token, thumb, screen, scale, cfg, openTrayBoundsPx);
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

        void PlayCompactIsland(int token, BitmapImage thumb, Forms.Screen screen, double scale)
        {
            const double fullW = 124.0;
            const double fullH = 34.0;
            const double collapsedW = 42.0;

            int wPx = (int)Math.Round(fullW * scale);
            int hPx = (int)Math.Round(fullH * scale);
            var b = screen.Bounds;
            int x = b.Left + (b.Width - wPx) / 2;
            int y = b.Top;

            var accent = AccentPalette.Brand(AccentPalette.CurrentTheme, true);
            var stops = AccentPalette.ShutterGradient(AccentPalette.CurrentTheme);
            var shutterBrush = new RadialGradientBrush { Center = new Point(0.25, 0.25), GradientOrigin = new Point(0.25, 0.25), RadiusX = 0.85, RadiusY = 0.85 };
            shutterBrush.GradientStops.Add(new GradientStop(stops[0], 0));
            shutterBrush.GradientStops.Add(new GradientStop(stops[1], 0.55));
            shutterBrush.GradientStops.Add(new GradientStop(stops[2], 1));

            var capsule = new Border
            {
                Width = collapsedW,
                Height = fullH,
                Background = Brushes.Black,
                CornerRadius = new CornerRadius(0, 0, 12, 12),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                ClipToBounds = true
            };

            var canvas = new Canvas { Width = fullW, Height = fullH };

            // Print thumbnail (28x22 Polaroid mini print)
            var thumbScale = new ScaleTransform(0.26, 0.26);
            var thumbRot = new RotateTransform(-7);
            var thumbTg = new TransformGroup();
            thumbTg.Children.Add(thumbScale);
            thumbTg.Children.Add(thumbRot);
            var thumbCard = new Border
            {
                Width = 28, Height = 22,
                Background = ModernTheme.B(Color.FromRgb(0xF9, 0xF6, 0xF0)),
                CornerRadius = new CornerRadius(2),
                Padding = new Thickness(1.5, 1.5, 1.5, 4),
                Opacity = 0,
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = thumbTg,
                Child = thumb != null
                    ? (UIElement)new Image { Source = thumb, Stretch = Stretch.UniformToFill }
                    : new Border { Background = ModernTheme.B(Color.FromRgb(0x38, 0x3C, 0x46)) }
            };
            Canvas.SetTop(thumbCard, (fullH - 22) / 2.0);
            canvas.Children.Add(thumbCard);

            // Right camera cluster: shutter dot + Fresnel flash + macro lens
            var shutterScale = new ScaleTransform(1, 1);
            var shutterShadow = new DropShadowEffect { Color = accent, BlurRadius = 4, ShadowDepth = 0, Opacity = 0.35 };
            var shutterDot = new Ellipse
            {
                Width = 8, Height = 8,
                Fill = shutterBrush,
                Stroke = ModernTheme.B(Color.FromArgb(0x55, 0xFF, 0xFF, 0xFF)),
                StrokeThickness = 0.6,
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = shutterScale,
                Effect = shutterShadow,
                VerticalAlignment = VerticalAlignment.Center
            };

            var flashFill = new SolidColorBrush(Color.FromRgb(0x3D, 0x3D, 0x40));
            var flashGlow = new DropShadowEffect { Color = Color.FromRgb(0xFF, 0xF2, 0xD6), BlurRadius = 0, ShadowDepth = 0, Opacity = 0 };
            var fresnel = new Border
            {
                Width = 6.5, Height = 15,
                CornerRadius = new CornerRadius(1.6),
                Background = flashFill,
                Effect = flashGlow,
                Margin = new Thickness(5.5, 0, 5.5, 0),
                VerticalAlignment = VerticalAlignment.Center
            };

            var lensRingGlow = new Ellipse
            {
                Width = 18, Height = 18,
                Stroke = Brushes.White,
                StrokeThickness = 1.1,
                Opacity = 0
            };
            var lensBox = new Grid { Width = 18, Height = 18, VerticalAlignment = VerticalAlignment.Center };
            lensBox.Children.Add(new Ellipse { Fill = ModernTheme.B(Color.FromArgb(0xD8, 0x00, 0x00, 0x00)), Stroke = ModernTheme.B(Color.FromArgb(0xC8, 0x8A, 0x8E, 0x96)), StrokeThickness = 1 });
            lensBox.Children.Add(new Ellipse { Width = 12, Height = 12, Stroke = ModernTheme.B(Color.FromArgb(0xA8, 0x8A, 0x8E, 0x96)), StrokeThickness = 0.9 });
            lensBox.Children.Add(new Ellipse { Width = 6.5, Height = 6.5, Fill = ModernTheme.B(Color.FromArgb(0xAA, 0x8A, 0x8E, 0x96)) });
            lensBox.Children.Add(lensRingGlow);

            var cluster = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Opacity = 0 };
            cluster.Children.Add(shutterDot);
            cluster.Children.Add(fresnel);
            cluster.Children.Add(lensBox);
            Canvas.SetLeft(cluster, fullW - 56);
            Canvas.SetTop(cluster, (fullH - 18) / 2.0);
            canvas.Children.Add(cluster);

            capsule.Child = canvas;
            stage.Children.Add(capsule);
            ShowTopmost(new System.Drawing.Rectangle(x, y, wPx, hPx));

            var start = DateTime.UtcNow;
            renderTick = delegate
            {
                if (token != animToken) return;
                double t = (DateTime.UtcNow - start).TotalSeconds;
                if (t >= 0.92) { Cancel(); return; }

                double openP = CaptureAnimationMath.EaseOutCubic(t / 0.15);
                double closeP = CaptureAnimationMath.EaseInOutCubic((t - 0.74) / 0.16);
                double expand = Math.Max(0.0, Math.Min(1.0, openP * (1.0 - closeP)));
                capsule.Width = Math.Max(18.0, collapsedW + (fullW - collapsedW) * expand);
                double wholeFade = Math.Min(1.0, CaptureAnimationMath.EaseOutCubic(t / 0.06)) * (1.0 - CaptureAnimationMath.SmoothStep((t - 0.80) / 0.11));
                capsule.Opacity = wholeFade;

                double flashRise = CaptureAnimationMath.EaseOutCubic(t / 0.035);
                double flashDecay = 1.0 - CaptureAnimationMath.EaseOutCubic((t - 0.04) / 0.15);
                double flashK = Math.Max(0.0, Math.Min(1.0, flashRise * flashDecay));
                double pressK = Math.Max(0.0, Math.Min(1.0, CaptureAnimationMath.EaseOutCubic(t / 0.03) * (1.0 - CaptureAnimationMath.EaseOutCubic((t - 0.04) / 0.10))));

                shutterScale.ScaleX = shutterScale.ScaleY = 1.0 - 0.22 * pressK;
                shutterShadow.Opacity = 0.28 + 0.55 * flashK;
                shutterShadow.BlurRadius = 2.0 + 4.0 * flashK;

                byte fr = (byte)(0x3D + (0xFF - 0x3D) * flashK);
                byte fg = (byte)(0x3D + (0xF5 - 0x3D) * flashK);
                byte fb = (byte)(0x40 + (0xDE - 0x40) * flashK);
                flashFill.Color = Color.FromRgb(fr, fg, fb);
                flashGlow.BlurRadius = 9.0 * flashK;
                flashGlow.Opacity = 0.80 * flashK;
                lensRingGlow.Opacity = 0.45 * flashK;

                double contentRetire = 1.0 - CaptureAnimationMath.SmoothStep((t - 0.70) / 0.11);
                cluster.Opacity = CaptureAnimationMath.SmoothStep(t / 0.07) * contentRetire;

                if (t >= 0.12)
                {
                    double ejectP = CaptureAnimationMath.EaseOutBackSoft((t - 0.14) / 0.22);
                    double ejectA = CaptureAnimationMath.SmoothStep((t - 0.13) / 0.08);
                    double startX = fullW - 34.0;
                    double endX = 14.0;
                    Canvas.SetLeft(thumbCard, startX + (endX - startX) * ejectP);
                    double sc = 0.26 + 0.74 * ejectP;
                    thumbScale.ScaleX = thumbScale.ScaleY = sc;
                    thumbRot.Angle = (1.0 - ejectP) * -7.0;
                    thumbCard.Opacity = ejectA * contentRetire;
                }
            };
            CompositionTarget.Rendering += renderTick;
        }

        void PlayLensAbsorb(int token, BitmapImage thumb, Forms.Screen screen, double scale, EdgeConfig cfg, System.Drawing.Rectangle? openTrayBoundsPx)
        {
            double cw = 172, ch = 200;
            if (cfg != null)
            {
                if (cfg.CardSize == TrayCardSize.Small) { cw = 146; ch = 172; }
                else if (cfg.CardSize == TrayCardSize.Large) { cw = 196; ch = 228; }
            }
            System.Drawing.Rectangle trayPx;
            if (openTrayBoundsPx.HasValue)
            {
                trayPx = openTrayBoundsPx.Value;
            }
            else
            {
                var wa = screen.WorkingArea;
                var bd = screen.Bounds;
                double screenWDip = wa.Width / scale;
                double ratio = EdgeConfig.Clamp(cfg == null ? 72 : cfg.TrayWidthPct, 40, 90) / 100.0;
                double trayWDip = Math.Max(460, Math.Min(screenWDip - 32, screenWDip * ratio));
                double trayHDip = ch + 78;
                int wPx = (int)Math.Round(trayWDip * scale);
                int hPx = (int)Math.Round(trayHDip * scale);
                trayPx = new System.Drawing.Rectangle(bd.Left + (bd.Width - wPx) / 2, bd.Top + (int)Math.Round(8 * scale), wPx, hPx);
            }

            double stageW = trayPx.Width / scale;
            double stageH = trayPx.Height / scale;
            double bodyW = Math.Max(180, stageW - 116);
            double bodyH = Math.Max(120, stageH - 46);
            double diam = Math.Round(bodyH * 1.18);
            double rightPad = Math.Max(74, Math.Round(bodyH * 0.36));
            double lensCenterX = bodyW - rightPad - diam / 2.0;
            double lensCenterY = 46.0 + (diam / 2.0 - Math.Round(diam * 0.20));
            double coreDiam = diam * 0.386;

            var accent = AccentPalette.Brand(AccentPalette.CurrentTheme, ModernTheme.SystemIsDark());
            var canvas = new Canvas { Width = stageW, Height = stageH, ClipToBounds = true };

            // Fresnel flash bar aligned vertically with optical center
            double flashW = Math.Max(22, bodyH * 0.13);
            double flashH = Math.Max(78, bodyH * 0.44);
            var flashFill = new SolidColorBrush(Color.FromArgb(0x28, 0x90, 0x94, 0x9C));
            var flashEffect = new DropShadowEffect { Color = Color.FromRgb(0xFF, 0xF3, 0xD6), BlurRadius = 0, ShadowDepth = 0, Opacity = 0 };
            var flashBox = new Border
            {
                Width = flashW, Height = flashH,
                CornerRadius = new CornerRadius(5),
                Background = flashFill,
                BorderBrush = ModernTheme.B(Color.FromArgb(0x60, 0x90, 0x94, 0x9C)),
                BorderThickness = new Thickness(1),
                Effect = flashEffect
            };
            Canvas.SetLeft(flashBox, Math.Max(18, lensCenterX - diam / 2.0 - flashW - 22));
            Canvas.SetTop(flashBox, lensCenterY - flashH / 2.0);
            canvas.Children.Add(flashBox);

            // Concentric macro lens silhouette
            var lensGroup = new Grid { Width = diam, Height = diam };
            double[] ratios = new[] { 1.0, 0.727, 0.386 };
            for (int i = 0; i < ratios.Length; i++)
            {
                double d = diam * ratios[i];
                var el = new Ellipse
                {
                    Width = d, Height = d,
                    Stroke = ModernTheme.B(Color.FromArgb(0x55, 0x8A, 0x8E, 0x96)),
                    StrokeThickness = i == 2 ? 1.2 : 1.0,
                    Fill = i == 2 ? ModernTheme.B(Color.FromArgb(0x30, 0x90, 0x94, 0x9C)) : Brushes.Transparent
                };
                if (i == 1) el.StrokeDashArray = new DoubleCollection(new[] { 4.0, 4.0 });
                lensGroup.Children.Add(el);
            }
            Canvas.SetLeft(lensGroup, lensCenterX - diam / 2.0);
            Canvas.SetTop(lensGroup, lensCenterY - diam / 2.0);
            canvas.Children.Add(lensGroup);

            // Catch ring pulse around center gray lens core
            var catchScale = new ScaleTransform(0.86, 0.86);
            var catchRing = new Ellipse
            {
                Width = coreDiam, Height = coreDiam,
                Stroke = ModernTheme.B(accent),
                StrokeThickness = 1.8,
                Opacity = 0,
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = catchScale
            };
            Canvas.SetLeft(catchRing, lensCenterX - coreDiam / 2.0);
            Canvas.SetTop(catchRing, lensCenterY - coreDiam / 2.0);
            canvas.Children.Add(catchRing);

            // Developed print shrinking large -> small into center gray core
            var printScale = new ScaleTransform(1.04, 1.04);
            var printCard = new Border
            {
                Width = cw, Height = ch,
                Background = ModernTheme.B(Color.FromRgb(0xF9, 0xF6, 0xF0)),
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(7, 7, 7, 30),
                Opacity = 0,
                RenderTransformOrigin = new Point(0.5, 0.5),
                RenderTransform = printScale,
                Effect = new DropShadowEffect { Color = Colors.Black, BlurRadius = 12, ShadowDepth = 4, Opacity = 0.24 },
                Child = thumb != null
                    ? (UIElement)new Image { Source = thumb, Stretch = Stretch.UniformToFill }
                    : new Border { Background = ModernTheme.B(Color.FromRgb(0x38, 0x3C, 0x46)) }
            };
            Canvas.SetLeft(printCard, lensCenterX - cw / 2.0);
            Canvas.SetTop(printCard, lensCenterY - ch / 2.0);
            canvas.Children.Add(printCard);

            stage.Children.Add(canvas);
            ShowTopmost(trayPx);

            var start = DateTime.UtcNow;
            renderTick = delegate
            {
                if (token != animToken) return;
                double t = (DateTime.UtcNow - start).TotalSeconds;
                if (t >= 0.68) { Cancel(); return; }

                // Beat 1 (0..0.13s): Instant Fresnel flash (photo hidden)
                double flashK = t <= 0.13 ? (1.0 - CaptureAnimationMath.EaseOutCubic((t - 0.03) / 0.10)) : 0.0;
                flashFill.Color = flashK > 0.01
                    ? Color.FromArgb((byte)(0x40 + 0xBF * flashK), 0xFF, 0xF6, 0xE0)
                    : Color.FromArgb(0x28, 0x90, 0x94, 0x9C);
                flashEffect.BlurRadius = 18.0 * flashK;
                flashEffect.Opacity = 0.85 * flashK;

                // Beat 2 (0.10..0.22s): Photo develops at full scale
                double develop = CaptureAnimationMath.SmoothStep((t - 0.10) / 0.12);
                // Beat 3 (0.21..0.50s): Photo shrinks into center gray core
                double absorb = CaptureAnimationMath.SmoothStep((t - 0.21) / 0.29);
                double filmScale = 1.04 - 0.90 * absorb;
                double filmDisappear = 1.0 - CaptureAnimationMath.SmoothStep((t - 0.43) / 0.08);
                if (t >= 0.095)
                {
                    printScale.ScaleX = printScale.ScaleY = filmScale;
                    Canvas.SetTop(printCard, lensCenterY - ch / 2.0 + 10.0 * (1.0 - absorb));
                    printCard.Opacity = develop * filmDisappear;
                }

                // Catch ring pulse
                double catchIn = CaptureAnimationMath.SmoothStep((t - 0.44) / 0.06);
                double catchOut = 1.0 - CaptureAnimationMath.SmoothStep((t - 0.50) / 0.10);
                catchRing.Opacity = 0.72 * catchIn * catchOut;
                catchScale.ScaleX = catchScale.ScaleY = 0.86 + 0.22 * catchIn;

                // Beat 4 (0.53..0.67s): Silhouette fades out
                double fade = 1.0 - CaptureAnimationMath.SmoothStep((t - 0.53) / 0.14);
                flashBox.Opacity = fade;
                lensGroup.Opacity = fade;
            };
            CompositionTarget.Rendering += renderTick;
        }
    }
}
