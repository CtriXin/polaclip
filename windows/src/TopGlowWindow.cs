using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using Forms = System.Windows.Forms;

namespace PolaClip
{
    /// Restrained top-edge warm vermilion breathing glow (~0.55 s).
    /// No fake black notch, no popup, click-through, and excluded from screen capture (WDA_EXCLUDEFROMCAPTURE).
    sealed class TopGlowWindow : ScreenWindow
    {
        readonly Border bar = new Border();
        readonly ScaleTransform scaleX = new ScaleTransform(0.6, 1.0);
        int generation;

        public TopGlowWindow()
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

            ApplyAccentBrush();

            bar.Height = 3.2;
            bar.CornerRadius = new CornerRadius(1.6);
            bar.VerticalAlignment = VerticalAlignment.Top;
            bar.HorizontalAlignment = HorizontalAlignment.Center;
            bar.RenderTransformOrigin = new Point(0.5, 0.5);
            bar.RenderTransform = scaleX;
            bar.Opacity = 0;

            Content = new Grid { Children = { bar }, IsHitTestVisible = false };
        }

        void ApplyAccentBrush()
        {
            Color b = AccentPalette.Brand(AccentPalette.CurrentTheme, ModernTheme.SystemIsDark());
            Color hi = AccentPalette.Lighten(b, 0.30);
            var grad = new LinearGradientBrush { StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5) };
            grad.GradientStops.Add(new GradientStop(Color.FromArgb(0x00, b.R, b.G, b.B), 0.0));
            grad.GradientStops.Add(new GradientStop(Color.FromArgb(0xF0, b.R, b.G, b.B), 0.25));
            grad.GradientStops.Add(new GradientStop(Color.FromArgb(0xFF, hi.R, hi.G, hi.B), 0.50));
            grad.GradientStops.Add(new GradientStop(Color.FromArgb(0xF0, b.R, b.G, b.B), 0.75));
            grad.GradientStops.Add(new GradientStop(Color.FromArgb(0x00, b.R, b.G, b.B), 1.0));
            bar.Background = grad;
            bar.Effect = new DropShadowEffect
            {
                Color = b,
                BlurRadius = 12,
                ShadowDepth = 2,
                Direction = 270,
                Opacity = 0.85
            };
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            var hwnd = new WindowInteropHelper(this).Handle;
            Native.SetExStyle(hwnd, Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW | Native.WS_EX_TRANSPARENT, true);
            Native.ExcludeFromCapture(hwnd);
            HwndSource.FromHwnd(hwnd).AddHook(delegate (IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled)
            {
                if (msg == Native.WM_MOUSEACTIVATE) { handled = true; return new IntPtr(Native.MA_NOACTIVATE); }
                return IntPtr.Zero;
            });
        }

        public void Breathe(Forms.Screen screen, double barWidthDip, double lineWidthDip = 3.2, double centerPct = 50)
        {
            ApplyAccentBrush();
            int gen = ++generation;
            double sc = Screens.ScaleOf(screen);
            double wDip = Math.Max(80, Math.Min(360, barWidthDip));
            double hDip = Math.Max(1.5, Math.Min(6.0, lineWidthDip));
            double winWDip = wDip + 36;
            double winHDip = Math.Max(22, hDip + 18);

            bar.Width = wDip;
            bar.Height = hDip;
            bar.CornerRadius = new CornerRadius(hDip / 2.0);
            int wPx = (int)Math.Round(winWDip * sc);
            int hPx = (int)Math.Round(winHDip * sc);
            var b = screen.Bounds;
            double c = Math.Max(0.15, Math.Min(0.85, centerPct / 100.0));
            int cx = b.Left + (int)Math.Round(b.Width * c);
            int x = Math.Max(b.Left, Math.Min(b.Right - wPx, cx - wPx / 2));
            int y = b.Top;
            Place(new System.Drawing.Rectangle(x, y, wPx, hPx));

            if (!IsVisible) Show();
            Native.SetWindowPos(new WindowInteropHelper(this).Handle, Native.HWND_TOPMOST, 0, 0, 0, 0,
                Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);

            var t = new Func<int, KeyTime>(ms => KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(ms)));
            var fade = new DoubleAnimationUsingKeyFrames();
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0.0, t(0)));
            fade.KeyFrames.Add(new SplineDoubleKeyFrame(0.95, t(160), new KeySpline(0.2, 0.8, 0.2, 1)));
            fade.KeyFrames.Add(new SplineDoubleKeyFrame(0.0, t(Feedback.LocalPulseMs), new KeySpline(0.4, 0.0, 0.2, 1)));
            fade.Completed += delegate { if (gen == generation) Hide(); };
            bar.BeginAnimation(UIElement.OpacityProperty, fade);

            var expand = new DoubleAnimationUsingKeyFrames();
            expand.KeyFrames.Add(new LinearDoubleKeyFrame(0.42, t(0)));
            expand.KeyFrames.Add(new SplineDoubleKeyFrame(1.0, t(180), new KeySpline(0.2, 0.9, 0.2, 1)));
            expand.KeyFrames.Add(new SplineDoubleKeyFrame(0.75, t(Feedback.LocalPulseMs), new KeySpline(0.4, 0.0, 0.2, 1)));
            scaleX.BeginAnimation(ScaleTransform.ScaleXProperty, expand);
        }

        public void Dismiss()
        {
            generation++;
            bar.BeginAnimation(UIElement.OpacityProperty, null);
            if (IsVisible) Hide();
        }
    }

    /// Coordinates top-edge breathing glow across either the pointer's screen or all screens.
    sealed class TopGlowManager
    {
        readonly List<TopGlowWindow> pool = new List<TopGlowWindow>();

        public void Trigger(GlowScreenScope scope, double barWidthDip, double lineWidthDip = 3.2, double centerPct = 50)
        {
            var targets = scope == GlowScreenScope.All
                ? Forms.Screen.AllScreens
                : new[] { Screens.UnderPointer() };

            while (pool.Count < targets.Length)
                pool.Add(new TopGlowWindow());

            for (int i = 0; i < targets.Length; i++)
                pool[i].Breathe(targets[i], barWidthDip, lineWidthDip, centerPct);
        }

        public void Shutdown()
        {
            for (int i = 0; i < pool.Count; i++)
            {
                try { pool[i].Dismiss(); pool[i].Close(); } catch (Exception) { }
            }
            pool.Clear();
        }
    }
}
