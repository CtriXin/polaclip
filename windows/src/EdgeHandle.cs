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
    /// The visible half of the edge trigger: a thin, nearly invisible strip on a screen edge with a 3 dip
    /// "viewfinder" dot in the middle. It never takes clicks (the controller polls the pointer); it only becomes
    /// hit-testable while a drag is in flight so an external drag can wake the drawer.
    /// While the settings are open it lights up as a 10 dip blue band with end ticks and a hit-zone preview.
    sealed class EdgeHandleWindow : ScreenWindow
    {
        static readonly Color Brand = Color.FromRgb(0x2F, 0x6F, 0xEB);

        public EdgeZone Zone { get; private set; }
        readonly Grid root = new Grid();
        readonly Border line = new Border { CornerRadius = new CornerRadius(3), Width = EdgeConfig.VisualDip, Opacity = 0.08 };
        readonly Border zip = new Border { CornerRadius = new CornerRadius(3), Width = EdgeConfig.VisualDip, VerticalAlignment = VerticalAlignment.Top, Opacity = 0 };
        readonly ScaleTransform dotScale = new ScaleTransform(1, 1);
        readonly Ellipse dot = new Ellipse { Width = 3, Height = 3, Fill = Brushes.White, Opacity = 0.55, IsHitTestVisible = false, RenderTransformOrigin = new Point(0.5, 0.5) };
        /// Soft glow used for the 0.8 s "absorb" pulse after a local capture / copy.
        readonly Border glow = new Border { CornerRadius = new CornerRadius(3), Width = EdgeConfig.VisualDip, Opacity = 0, IsHitTestVisible = false };
        readonly Border band = new Border { Width = 10, Background = new SolidColorBrush(Color.FromArgb(0x66, 0x2F, 0x6F, 0xEB)), CornerRadius = new CornerRadius(5), Visibility = Visibility.Collapsed };
        readonly Rectangle hitPreview = new Rectangle
        {
            Stroke = new SolidColorBrush(Color.FromArgb(0xAA, 0x2F, 0x6F, 0xEB)), StrokeThickness = 1, StrokeDashArray = new DoubleCollection(new[] { 3.0, 3.0 }),
            Fill = new SolidColorBrush(Color.FromArgb(0x14, 0x2F, 0x6F, 0xEB)), Visibility = Visibility.Collapsed
        };
        readonly Canvas ticks = new Canvas { Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        bool unread;
        bool adjust;
        ZipperState state = ZipperState.Idle;
        double progress;
        double hdip = 100;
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

            var lineBrush = new LinearGradientBrush(Color.FromRgb(0xFF, 0xFF, 0xFF), Color.FromRgb(0xBF, 0xD4, 0xFF), 90);
            line.Background = lineBrush;
            dot.RenderTransform = dotScale;
            glow.Background = new LinearGradientBrush(Color.FromRgb(0xBF, 0xD4, 0xFF), Brand, 90);
            glow.Effect = new DropShadowEffect { Color = Brand, BlurRadius = 16, ShadowDepth = 0, Opacity = 0.95 };
            zip.Background = new LinearGradientBrush(Color.FromRgb(0x7F, 0xB0, 0xFF), Brand, 90);
            zip.Effect = new DropShadowEffect { Color = Brand, BlurRadius = 14, ShadowDepth = 0, Opacity = 0.9 };

            var hit = new Rectangle { Fill = new SolidColorBrush(Color.FromArgb(1, 0, 0, 0)) }; // alpha 1: hit-testable for OLE drags
            root.Children.Add(hit);
            root.Children.Add(hitPreview);
            root.Children.Add(band);
            root.Children.Add(line);
            root.Children.Add(zip);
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

        /// Fit the window to a zone and lay out the drawing for its side.
        public void Apply(EdgeZone zone)
        {
            Zone = zone;
            double scale = zone.Scale;
            int wPx = Math.Max(zone.Hit.Width, (int)Math.Round(14 * scale));
            int x = zone.Side == EdgeSide.Left ? zone.Hit.Left : zone.Screen.Bounds.Right - wPx;
            Place(new System.Drawing.Rectangle(x, zone.Hit.Top, wPx, zone.Hit.Height));
            double wd = wPx / scale, hd = zone.Hit.Height / scale;
            hdip = hd;
            var edge = zone.Side == EdgeSide.Left ? HorizontalAlignment.Left : HorizontalAlignment.Right;

            line.HorizontalAlignment = edge; line.Height = hd;
            glow.HorizontalAlignment = edge; glow.Height = hd;
            zip.HorizontalAlignment = edge;
            band.HorizontalAlignment = edge; band.Height = hd;
            hitPreview.HorizontalAlignment = edge; hitPreview.Width = Math.Min(wd, zone.Hit.Width / scale); hitPreview.Height = hd;
            dot.HorizontalAlignment = edge;
            dot.Margin = zone.Side == EdgeSide.Left ? new Thickness(1.5, 0, 0, 0) : new Thickness(0, 0, 1.5, 0);
            ticks.Width = wd; ticks.Height = hd;
            ticks.HorizontalAlignment = HorizontalAlignment.Stretch; ticks.VerticalAlignment = VerticalAlignment.Stretch;
            RebuildTicks(wd, hd, zone.Side == EdgeSide.Left);
            UpdateVisuals();
        }

        void RebuildTicks(double wd, double hd, bool left)
        {
            ticks.Children.Clear();
            var tickBrush = new SolidColorBrush(Color.FromArgb(0xCC, 0xFF, 0xFF, 0xFF));
            for (int i = 0; i <= 10; i++)
            {
                double y = Math.Min(hd - 1, hd * i / 10.0);
                var t = new Rectangle { Width = i == 0 || i == 10 ? 14 : 8, Height = 1, Fill = tickBrush };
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
        }

        /// Only while a button is down inside the zone: let a possible OLE drag land on us.
        public void SetHitTestable(bool on)
        {
            if (hwnd == IntPtr.Zero) return;
            Native.SetExStyle(hwnd, Native.WS_EX_TRANSPARENT, !on);
        }

        public void SetZipper(ZipperState s, double p)
        {
            state = s; progress = p;
            UpdateVisuals();
        }

        public bool AdjustMode
        {
            get { return adjust; }
            set { adjust = value; UpdateVisuals(); }
        }

        /// 0.8 s "absorption" pulse: the strip lights up once and the viewfinder dot swells, like a print sliding into a
        /// dark pocket. Silent, takes no focus, shows nothing about the content.
        public void PulseAbsorb()
        {
            if (adjust) return;
            var t = new Func<int, KeyTime>(ms => KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(ms)));
            var fade = new DoubleAnimationUsingKeyFrames();
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, t(0)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0.9, t(200)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, t(Feedback.LocalPulseMs)));
            glow.BeginAnimation(UIElement.OpacityProperty, fade);

            var swell = new DoubleAnimationUsingKeyFrames();
            swell.KeyFrames.Add(new LinearDoubleKeyFrame(1, t(0)));
            swell.KeyFrames.Add(new LinearDoubleKeyFrame(2.8, t(240)));
            swell.KeyFrames.Add(new LinearDoubleKeyFrame(1, t(Feedback.LocalPulseMs)));
            dotScale.BeginAnimation(ScaleTransform.ScaleXProperty, swell);
            dotScale.BeginAnimation(ScaleTransform.ScaleYProperty, swell.Clone());
        }

        /// New content from another device arrived while the drawer was closed: the dot starts to breathe.
        public void SetUnread(bool on)
        {
            if (unread == on) return;
            unread = on;
            if (breathe != null) { breathe.Stop(this); breathe = null; }
            if (on)
            {
                var a = new DoubleAnimation(0.25, 1.0, TimeSpan.FromSeconds(1.4)) { AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever };
                var sb = new Storyboard();
                Storyboard.SetTarget(a, dot);
                Storyboard.SetTargetProperty(a, new PropertyPath(UIElement.OpacityProperty));
                sb.Children.Add(a);
                breathe = sb;
                sb.Begin(this, true);
            }
            else dot.Opacity = 0.55;
            UpdateVisuals();
        }

        void UpdateVisuals()
        {
            double hd = hdip;
            band.Visibility = adjust ? Visibility.Visible : Visibility.Collapsed;
            hitPreview.Visibility = adjust ? Visibility.Visible : Visibility.Collapsed;
            ticks.Visibility = adjust ? Visibility.Visible : Visibility.Collapsed;
            if (adjust) { line.Opacity = 0.9; zip.Opacity = 0; return; }

            switch (state)
            {
                case ZipperState.Armed:
                    line.Opacity = 0.35; zip.Opacity = 0;
                    break;
                case ZipperState.Pulling:
                    line.Opacity = 0.4;
                    zip.Opacity = 0.95;
                    zip.Height = Math.Max(4, hd * progress);
                    break;
                case ZipperState.Triggered:
                    line.Opacity = 0.6; zip.Opacity = 1; zip.Height = hd;
                    break;
                default:
                    line.Opacity = unread ? 0.16 : 0.08;
                    zip.Opacity = 0;
                    break;
            }
        }
    }
}
