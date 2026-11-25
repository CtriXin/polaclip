using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;

namespace PolaClip
{
    /// The discreet ~180 px capsule (DESIGN_SPEC §5): one short, sanitized line ("已收入拍立贴",
    /// "来自 <设备名> · 收到新照片"). No thumbnail, no excerpt, never takes focus, ignores the mouse,
    /// fades out on its own and sits against the trigger bar's side.
    sealed class CapsuleToast : ScreenWindow
    {
        const double WidthDip = 180, HeightDip = 44, PadDip = 8;
        readonly Border pill = new Border();
        readonly TextBlock label = new TextBlock();
        int generation;

        public CapsuleToast()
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

            pill.Background = new SolidColorBrush(Color.FromArgb(0xE8, 0x1E, 0x1E, 0x22));
            pill.BorderBrush = new SolidColorBrush(Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF));
            pill.BorderThickness = new Thickness(1);
            pill.CornerRadius = new CornerRadius(15);
            pill.Margin = new Thickness(PadDip);
            pill.Padding = new Thickness(12, 6, 12, 6);
            pill.VerticalAlignment = VerticalAlignment.Center;
            pill.Effect = new DropShadowEffect { BlurRadius = 12, ShadowDepth = 2, Opacity = 0.35, Color = Colors.Black };
            pill.IsHitTestVisible = false;

            label.FontSize = 11.5;
            label.Foreground = new SolidColorBrush(Color.FromRgb(0xF2, 0xF2, 0xF7));
            label.TextWrapping = TextWrapping.Wrap;
            label.TextTrimming = TextTrimming.CharacterEllipsis;
            label.MaxHeight = 34;
            label.TextAlignment = TextAlignment.Center;
            pill.Child = label;
            Content = new Grid { Children = { pill } };
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            var hwnd = new WindowInteropHelper(this).Handle;
            // click-through + never activated + hidden from Alt-Tab
            Native.SetExStyle(hwnd, Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW | Native.WS_EX_TRANSPARENT, true);
            HwndSource.FromHwnd(hwnd).AddHook(delegate (IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled)
            {
                if (msg == Native.WM_MOUSEACTIVATE) { handled = true; return new IntPtr(Native.MA_NOACTIVATE); }
                return IntPtr.Zero;
            });
        }

        /// Show (or replace) the capsule beside the trigger bar; it is gone after <paramref name="totalMs"/>.
        public void Present(EdgeZone zone, string text, int totalMs)
        {
            int gen = ++generation;
            label.Text = text;
            double scale = zone.Scale;
            var wa = zone.Screen.WorkingArea;
            int wPx = (int)Math.Round((WidthDip + 2 * PadDip) * scale);
            int hPx = (int)Math.Round((HeightDip + 2 * PadDip) * scale);
            int m = (int)Math.Round((EdgeConfig.VisualDip + 6) * scale);
            int x = zone.Side == EdgeSide.Left ? wa.Left + m : wa.Right - wPx - m;
            int y = Math.Max(wa.Top, Math.Min(wa.Bottom - hPx, zone.Hit.Top + zone.Hit.Height / 2 - hPx / 2));
            Place(new System.Drawing.Rectangle(x, y, wPx, hPx));
            if (!IsVisible) Show();
            Native.SetWindowPos(new WindowInteropHelper(this).Handle, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);

            int fadeOut = Math.Min(450, Math.Max(150, totalMs / 3));
            var t = new Func<int, KeyTime>(ms => KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(ms)));
            var a = new DoubleAnimationUsingKeyFrames();
            a.KeyFrames.Add(new LinearDoubleKeyFrame(0, t(0)));
            a.KeyFrames.Add(new LinearDoubleKeyFrame(1, t(120)));
            a.KeyFrames.Add(new LinearDoubleKeyFrame(1, t(totalMs - fadeOut)));
            a.KeyFrames.Add(new LinearDoubleKeyFrame(0, t(totalMs)));
            a.Completed += delegate { if (gen == generation) Hide(); };
            pill.BeginAnimation(UIElement.OpacityProperty, a);
        }

        public void Dismiss()
        {
            generation++;
            pill.BeginAnimation(UIElement.OpacityProperty, null);
            if (IsVisible) Hide();
        }
    }
}
