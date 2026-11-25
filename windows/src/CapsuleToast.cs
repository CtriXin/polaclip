using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;

namespace PolaClip
{
    /// Discreet ~200 px sanitized capsule ("已收入拍立贴", "来自 <设备名> · 收到新照片").
    /// Click-through, never takes focus, excluded from screen capture (WDA_EXCLUDEFROMCAPTURE).
    sealed class CapsuleToast : ScreenWindow
    {
        const double WidthDip = 204, HeightDip = 36, PadDip = 10;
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

            var pillBg = new LinearGradientBrush(
                Color.FromArgb(0xCC, 0x20, 0x24, 0x2E),
                Color.FromArgb(0xDC, 0x15, 0x18, 0x20), 90);
            pill.Background = pillBg;
            pill.BorderBrush = new SolidColorBrush(Color.FromArgb(0x48, 0xFF, 0xFF, 0xFF));
            pill.BorderThickness = new Thickness(1);
            pill.CornerRadius = new CornerRadius(16);
            pill.Margin = new Thickness(PadDip);
            pill.Padding = new Thickness(12, 5, 12, 5);
            pill.VerticalAlignment = VerticalAlignment.Center;
            pill.HorizontalAlignment = HorizontalAlignment.Center;
            pill.Effect = new DropShadowEffect { BlurRadius = 14, ShadowDepth = 2, Opacity = 0.32, Color = Colors.Black };
            pill.IsHitTestVisible = false;

            var topHighlight = new Border
            {
                Height = 1,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(10, -5, 10, 0),
                IsHitTestVisible = false,
                Background = new SolidColorBrush(Color.FromArgb(0x68, 0xFF, 0xFF, 0xFF))
            };

            var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(new System.Windows.Shapes.Ellipse
            {
                Width = 6, Height = 6, Fill = new SolidColorBrush(Color.FromRgb(0xFF, 0x5A, 0x36)),
                Margin = new Thickness(0, 0, 7, 0), VerticalAlignment = VerticalAlignment.Center
            });

            label.FontFamily = ModernTheme.UiFont;
            label.FontSize = 11.5;
            label.FontWeight = FontWeights.Medium;
            label.Foreground = new SolidColorBrush(Color.FromRgb(0xF3, 0xF4, 0xF6));
            label.TextTrimming = TextTrimming.CharacterEllipsis;
            label.MaxWidth = WidthDip - 36;
            label.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(label);

            var wrap = new Grid();
            wrap.Children.Add(topHighlight);
            wrap.Children.Add(row);
            pill.Child = wrap;
            Content = new Grid { Children = { pill } };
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

        public void Present(EdgeZone zone, string text, int totalMs)
        {
            int gen = ++generation;
            label.Text = text;
            double scale = zone.Scale;
            var wa = zone.Screen.WorkingArea;
            var bd = zone.Screen.Bounds;
            int wPx = (int)Math.Round((WidthDip + 2 * PadDip) * scale);
            int hPx = (int)Math.Round((HeightDip + 2 * PadDip) * scale);

            int x, y;
            if (zone.Side == EdgeSide.Top)
            {
                x = bd.Left + (bd.Width - wPx) / 2;
                y = bd.Top + (int)Math.Round(6 * scale);
            }
            else
            {
                int m = (int)Math.Round((EdgeConfig.VisualDip + 6) * scale);
                x = zone.Side == EdgeSide.Left ? wa.Left + m : wa.Right - wPx - m;
                y = Math.Max(wa.Top, Math.Min(wa.Bottom - hPx, zone.Hit.Top + zone.Hit.Height / 2 - hPx / 2));
            }
            Place(new System.Drawing.Rectangle(x, y, wPx, hPx));
            if (!IsVisible) Show();
            Native.SetWindowPos(new WindowInteropHelper(this).Handle, Native.HWND_TOPMOST, 0, 0, 0, 0,
                Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);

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
