using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;

namespace PolaClip
{
    /// The visible trigger bar on either the TOP edge (default horizontal light ribbon) or LEFT/RIGHT edge.
    /// Shows 60fps dwell progress (8% -> 100%) in warm vermilion #FF5A36, and lights up in Settings adjust mode.
    sealed class EdgeHandleWindow : ScreenWindow
    {
        static Color ActiveBrand() { return AccentPalette.Brand(AccentPalette.CurrentTheme, ModernTheme.SystemIsDark()); }
        static Color ActiveBrandLight() { return AccentPalette.Lighten(ActiveBrand(), 0.28); }

        public EdgeZone Zone { get; private set; }
        readonly Grid root = new Grid();
        readonly Rectangle hit = new Rectangle { Fill = Brushes.Transparent };
        readonly Border line = new Border { CornerRadius = new CornerRadius(2), Opacity = 0 };
        readonly Border progressBar = new Border { CornerRadius = new CornerRadius(2), Opacity = 0 };
        readonly ScaleTransform dotScale = new ScaleTransform(1, 1);
        readonly Ellipse dot = new Ellipse { Width = 3.5, Height = 3.5, Fill = new SolidColorBrush(Color.FromArgb(0x48, 0xFF, 0xFF, 0xFF)), Opacity = 0, Visibility = Visibility.Collapsed, IsHitTestVisible = false, RenderTransformOrigin = new Point(0.5, 0.5) };
        readonly Border glow = new Border { CornerRadius = new CornerRadius(2), Opacity = 0, IsHitTestVisible = false };
        readonly Border band = new Border { Background = new SolidColorBrush(Color.FromArgb(0x88, 0xFF, 0x5A, 0x36)), CornerRadius = new CornerRadius(4), Visibility = Visibility.Collapsed };
        readonly Rectangle hitPreview = new Rectangle
        {
            Stroke = new SolidColorBrush(Color.FromArgb(0xCC, 0xFF, 0x5A, 0x36)), StrokeThickness = 1, StrokeDashArray = new DoubleCollection(new[] { 3.0, 3.0 }),
            Fill = new SolidColorBrush(Color.FromArgb(0x1F, 0xFF, 0x5A, 0x36)), Visibility = Visibility.Collapsed
        };
        readonly Canvas ticks = new Canvas { Visibility = Visibility.Collapsed, IsHitTestVisible = false };

        bool unread;
        bool adjust;
        ZipperState state = ZipperState.Idle;
        double progress;
        double wdip = 100, hdip = 100;
        double topGlowDip = 148;
        IntPtr hwnd;
        Storyboard breathe;

        public event Action ExternalDragEntered;
        public event Action<IDataObject> ExternalDrop;

        public EdgeHandleWindow()
        {
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            ShowActivated = false;
            Topmost = true;
            AllowDrop = true;
            Focusable = false;

            line.Background = new SolidColorBrush(Color.FromArgb(0xCC, 0xFF, 0xFF, 0xFF));
            dot.RenderTransform = dotScale;
            ApplyAccentBrushes();

            root.Children.Add(hit);
            root.Children.Add(hitPreview);
            root.Children.Add(band);
            root.Children.Add(line);
            root.Children.Add(progressBar);
            root.Children.Add(glow);
            root.Children.Add(ticks);
            root.Children.Add(dot);
            Content = root;

            DragEnter += (s, e) =>
            {
                e.Effects = DragDropEffects.Copy;
                e.Handled = true;
                var h = ExternalDragEntered;
                if (h != null) h();
            };
            DragOver += (s, e) => { e.Effects = DragDropEffects.Copy; e.Handled = true; };
            Drop += (s, e) =>
            {
                e.Handled = true;
                var h = ExternalDrop;
                if (h != null) h(e.Data);
            };
        }

        public void Apply(EdgeZone zone)
        {
            Zone = zone;
            double scale = zone.Scale;
            if (zone.Side == EdgeSide.Top)
            {
                double hitWDip = zone.Hit.Width / scale;
                topGlowDip = Math.Max(80, Math.Min(360, zone.GlowBarWidthDip));
                double lineH = Math.Max(1.5, Math.Min(6.0, zone.GlowLineWidthDip));
                double winWDip = Math.Max(hitWDip, topGlowDip + 24);
                int winWPx = (int)Math.Round(winWDip * scale);
                int hPx = Math.Max(zone.Hit.Height, (int)Math.Round(Math.Max(14, lineH + 10) * scale));
                int cx = zone.Hit.Left + zone.Hit.Width / 2;
                int leftPx = Math.Max(zone.Screen.Bounds.Left, Math.Min(zone.Screen.Bounds.Right - winWPx, cx - winWPx / 2));
                Place(new System.Drawing.Rectangle(leftPx, zone.Hit.Top, winWPx, hPx));
                wdip = winWPx / scale;
                hdip = hPx / scale;

                double radius = lineH / 2.0;
                line.HorizontalAlignment = HorizontalAlignment.Center;
                line.VerticalAlignment = VerticalAlignment.Top;
                line.Width = topGlowDip;
                line.Height = lineH;
                line.CornerRadius = new CornerRadius(radius);

                glow.HorizontalAlignment = HorizontalAlignment.Center;
                glow.VerticalAlignment = VerticalAlignment.Top;
                glow.Width = topGlowDip;
                glow.Height = lineH;
                glow.CornerRadius = new CornerRadius(radius);

                progressBar.HorizontalAlignment = HorizontalAlignment.Center;
                progressBar.VerticalAlignment = VerticalAlignment.Top;
                progressBar.Height = lineH;
                progressBar.CornerRadius = new CornerRadius(radius);
                progressBar.Width = 0;

                band.HorizontalAlignment = HorizontalAlignment.Center;
                band.VerticalAlignment = VerticalAlignment.Top;
                band.Width = topGlowDip;
                band.Height = Math.Max(3.5, lineH + 1.5);
                band.CornerRadius = new CornerRadius(band.Height / 2.0);

                hitPreview.HorizontalAlignment = HorizontalAlignment.Center;
                hitPreview.VerticalAlignment = VerticalAlignment.Top;
                hitPreview.Width = Math.Min(wdip, hitWDip);
                hitPreview.Height = Math.Min(hdip, zone.Hit.Height / scale);

                dot.HorizontalAlignment = HorizontalAlignment.Center;
                dot.VerticalAlignment = VerticalAlignment.Top;
                dot.Margin = new Thickness(0, 1, 0, 0);

                ticks.Width = hitPreview.Width; ticks.Height = hdip;
                ticks.HorizontalAlignment = HorizontalAlignment.Center;
                RebuildTopTicks(hitPreview.Width);
            }
            else
            {
                int wPx = Math.Max(zone.Hit.Width, (int)Math.Round(14 * scale));
                int x = zone.Side == EdgeSide.Left ? zone.Hit.Left : zone.Screen.Bounds.Right - wPx;
                Place(new System.Drawing.Rectangle(x, zone.Hit.Top, wPx, zone.Hit.Height));
                wdip = wPx / scale;
                hdip = zone.Hit.Height / scale;
                var edge = zone.Side == EdgeSide.Left ? HorizontalAlignment.Left : HorizontalAlignment.Right;

                line.HorizontalAlignment = edge;
                line.VerticalAlignment = VerticalAlignment.Stretch;
                line.Width = EdgeConfig.VisualDip;
                line.Height = hdip;

                glow.HorizontalAlignment = edge;
                glow.VerticalAlignment = VerticalAlignment.Stretch;
                glow.Width = EdgeConfig.VisualDip;
                glow.Height = hdip;

                progressBar.HorizontalAlignment = edge;
                progressBar.VerticalAlignment = VerticalAlignment.Top;
                progressBar.Width = EdgeConfig.VisualDip;
                progressBar.Height = 0;

                band.HorizontalAlignment = edge;
                band.VerticalAlignment = VerticalAlignment.Stretch;
                band.Width = 8;
                band.Height = hdip;

                hitPreview.HorizontalAlignment = edge;
                hitPreview.VerticalAlignment = VerticalAlignment.Stretch;
                hitPreview.Width = Math.Min(wdip, zone.Hit.Width / scale);
                hitPreview.Height = hdip;

                dot.HorizontalAlignment = edge;
                dot.VerticalAlignment = VerticalAlignment.Center;
                dot.Margin = zone.Side == EdgeSide.Left ? new Thickness(1.2, 0, 0, 0) : new Thickness(0, 0, 1.2, 0);

                ticks.Width = wdip; ticks.Height = hdip;
                RebuildSideTicks(wdip, hdip, zone.Side == EdgeSide.Left);
            }
            UpdateVisuals();
        }

        void RebuildTopTicks(double wd)
        {
            ticks.Children.Clear();
            var tickBrush = new SolidColorBrush(Color.FromArgb(0xDD, 0xFF, 0xFF, 0xFF));
            for (int i = 0; i <= 8; i++)
            {
                double x = Math.Min(wd - 1, wd * i / 8.0);
                var t = new Rectangle { Width = 1, Height = (i == 0 || i == 8) ? 10 : 6, Fill = tickBrush };
                Canvas.SetLeft(t, x);
                Canvas.SetTop(t, 0);
                ticks.Children.Add(t);
            }
        }

        void RebuildSideTicks(double wd, double hd, bool left)
        {
            ticks.Children.Clear();
            var tickBrush = new SolidColorBrush(Color.FromArgb(0xCC, 0xFF, 0xFF, 0xFF));
            for (int i = 0; i <= 10; i++)
            {
                double y = Math.Min(hd - 1, hd * i / 10.0);
                var t = new Rectangle { Width = i == 0 || i == 10 ? 12 : 7, Height = 1, Fill = tickBrush };
                Canvas.SetTop(t, y);
                Canvas.SetLeft(t, left ? 0 : wd - t.Width);
                ticks.Children.Add(t);
            }
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            hwnd = new WindowInteropHelper(this).Handle;
            Native.SetExStyle(hwnd, Native.WS_EX_TRANSPARENT | Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW, true);
            Native.ExcludeFromCapture(hwnd);
        }

        public void SetHitTestable(bool on)
        {
            hit.Fill = on ? new SolidColorBrush(Color.FromArgb(1, 0, 0, 0)) : Brushes.Transparent;
            if (hwnd == IntPtr.Zero) return;
            Native.SetExStyle(hwnd, Native.WS_EX_TRANSPARENT, !on);
        }

        public void SetZipper(ZipperState s, double p)
        {
            state = s;
            progress = Math.Max(0, Math.Min(1, p));
            UpdateVisuals();
        }

        /// Used by top-center and side-hover dwell triggers: 0 = idle, 0.08..1.0 = active light ribbon.
        public void SetDwellProgress(double p)
        {
            double clamped = Math.Max(0, Math.Min(1, p));
            if (clamped <= 0)
            {
                state = ZipperState.Idle;
                progress = 0;
            }
            else
            {
                state = ZipperState.Pulling;
                progress = clamped;
            }
            UpdateVisuals();
        }

        public void RefreshTheme()
        {
            ApplyAccentBrushes();
            UpdateVisuals();
        }

        void ApplyAccentBrushes()
        {
            Color b = ActiveBrand();
            Color bl = ActiveBrandLight();
            glow.Background = new LinearGradientBrush(bl, b, 0);
            glow.Effect = new DropShadowEffect { Color = b, BlurRadius = 14, ShadowDepth = 0, Opacity = 0.9 };
            progressBar.Background = new LinearGradientBrush(bl, b, 0);
            progressBar.Effect = new DropShadowEffect { Color = b, BlurRadius = 10, ShadowDepth = 0, Opacity = 0.85 };
            band.Background = new SolidColorBrush(Color.FromArgb(0x88, b.R, b.G, b.B));
            hitPreview.Stroke = new SolidColorBrush(Color.FromArgb(0xCC, b.R, b.G, b.B));
            hitPreview.Fill = new SolidColorBrush(Color.FromArgb(0x1F, b.R, b.G, b.B));
        }

        public bool AdjustMode
        {
            get { return adjust; }
            set { adjust = value; ApplyAccentBrushes(); UpdateVisuals(); }
        }

        public void PulseAbsorb()
        {
            if (adjust) return;
            // In Top mode, TopGlowWindow renders the restrained top-edge breathing glow; keep handle invisible.
            if (Zone != null && Zone.Side == EdgeSide.Top) return;
            var t = new Func<int, KeyTime>(ms => KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(ms)));
            var fade = new DoubleAnimationUsingKeyFrames();
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, t(0)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0.9, t(180)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, t(Feedback.LocalPulseMs)));
            glow.BeginAnimation(UIElement.OpacityProperty, fade);

            var swell = new DoubleAnimationUsingKeyFrames();
            swell.KeyFrames.Add(new LinearDoubleKeyFrame(1, t(0)));
            swell.KeyFrames.Add(new LinearDoubleKeyFrame(2.4, t(200)));
            swell.KeyFrames.Add(new LinearDoubleKeyFrame(1, t(Feedback.LocalPulseMs)));
            dotScale.BeginAnimation(ScaleTransform.ScaleXProperty, swell);
            dotScale.BeginAnimation(ScaleTransform.ScaleYProperty, swell.Clone());
        }

        public void SetUnread(bool on)
        {
            if (unread == on) return;
            unread = on;
            UpdateVisuals();
        }

        void UpdateDotAnimation(bool isTop)
        {
            if (isTop)
            {
                if (breathe != null) { breathe.Stop(this); breathe = null; }
                if (adjust)
                {
                    dot.Width = 5; dot.Height = 5;
                    dot.Fill = new SolidColorBrush(ActiveBrand());
                    dot.Visibility = Visibility.Visible;
                    dot.Opacity = 0.95;
                }
                else
                {
                    // macOS TopHandleView parity: zero pixels visible day-to-day at top edge.
                    dot.Visibility = Visibility.Collapsed;
                    dot.Opacity = 0;
                }
                return;
            }

            // Side mode (macOS EdgeHandleView parity): subtle neutral dot at rest, blue breathing when unread.
            dot.Width = 3.5; dot.Height = 3.5;
            dot.Visibility = Visibility.Visible;
            if (adjust)
            {
                if (breathe != null) { breathe.Stop(this); breathe = null; }
                dot.Fill = new SolidColorBrush(Color.FromArgb(0xE6, 0xFF, 0xFF, 0xFF));
                dot.Opacity = 0.9;
            }
            else if (unread)
            {
                dot.Fill = new SolidColorBrush(ActiveBrand());
                if (breathe == null)
                {
                    var a = new DoubleAnimation(0.45, 1.0, TimeSpan.FromSeconds(1.2)) { AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever };
                    var sb = new Storyboard();
                    Storyboard.SetTarget(a, dot);
                    Storyboard.SetTargetProperty(a, new PropertyPath(UIElement.OpacityProperty));
                    sb.Children.Add(a);
                    breathe = sb;
                    sb.Begin(this, true);
                }
            }
            else
            {
                if (breathe != null) { breathe.Stop(this); breathe = null; }
                dot.Fill = new SolidColorBrush(Color.FromArgb(0x48, 0xFF, 0xFF, 0xFF));
                dot.Opacity = 0.28;
            }
        }

        void UpdateVisuals()
        {
            bool isTop = Zone == null || Zone.Side == EdgeSide.Top;
            band.Visibility = adjust ? Visibility.Visible : Visibility.Collapsed;
            hitPreview.Visibility = adjust ? Visibility.Visible : Visibility.Collapsed;
            ticks.Visibility = adjust ? Visibility.Visible : Visibility.Collapsed;
            UpdateDotAnimation(isTop);

            if (adjust)
            {
                line.Opacity = 0.85;
                progressBar.Opacity = 0;
                return;
            }

            if (isTop)
            {
                // Top mode: completely invisible at rest; draw the vermilion dwell ribbon matching GlowBarWidthDip while actively dwelling.
                line.Opacity = 0;
                switch (state)
                {
                    case ZipperState.Pulling:
                        progressBar.Opacity = 0.94;
                        progressBar.Width = Math.Max(14, topGlowDip * progress);
                        break;
                    case ZipperState.Triggered:
                        progressBar.Opacity = 1;
                        progressBar.Width = topGlowDip;
                        break;
                    default:
                        progressBar.Opacity = 0;
                        progressBar.Width = 0;
                        break;
                }
                return;
            }

            switch (state)
            {
                case ZipperState.Armed:
                    line.Opacity = 0.22; progressBar.Opacity = 0;
                    break;
                case ZipperState.Pulling:
                    line.Opacity = 0.22;
                    progressBar.Opacity = 0.95;
                    progressBar.Height = Math.Max(6, hdip * progress);
                    break;
                case ZipperState.Triggered:
                    line.Opacity = 0.5; progressBar.Opacity = 1;
                    progressBar.Height = hdip;
                    break;
                default:
                    line.Opacity = unread ? 0.16 : 0.08;
                    progressBar.Opacity = 0;
                    break;
            }
        }
    }
}
