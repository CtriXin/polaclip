using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace PolaClip
{
    /// Modern non-activating toast for an ephemeral OTP verification code (auto-burns after <=60s, never in history).
    sealed class OtpToast : ScreenWindow
    {
        const double WidthDip = 316, HeightDip = 88, PadDip = 14;
        readonly Border card = new Border();
        readonly Border bar = new Border { Height = 3, HorizontalAlignment = HorizontalAlignment.Left, CornerRadius = new CornerRadius(2) };
        readonly TextBlock codeText = new TextBlock();
        readonly TextBlock sub = new TextBlock();
        readonly DispatcherTimer life = new DispatcherTimer();
        readonly Grid barHost = new Grid { Height = 3, Margin = new Thickness(0, 8, 0, 0) };
        DateTime until;
        int totalSeconds = 60;

        public event Action Burned;
        public event Action CopyRequested;

        public OtpToast()
        {
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            ShowActivated = false;
            Topmost = true;
            Focusable = false;

            var mt = ModernTheme.Current();
            card.Background = new LinearGradientBrush(
                mt.Dark ? Color.FromArgb(0xCC, 0x22, 0x26, 0x30) : Color.FromArgb(0xD4, 0xFF, 0xFF, 0xFF),
                mt.Dark ? Color.FromArgb(0xDC, 0x17, 0x1A, 0x22) : Color.FromArgb(0xE2, 0xF3, 0xF5, 0xF8), 90);
            card.BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x48, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xD8, 0xFF, 0xFF, 0xFF));
            card.BorderThickness = new Thickness(1);
            card.CornerRadius = new CornerRadius(14);
            card.Margin = new Thickness(PadDip);
            card.Effect = new DropShadowEffect { BlurRadius = 20, ShadowDepth = 4, Opacity = mt.Dark ? 0.60 : 0.20, Color = Colors.Black };
            card.Cursor = Cursors.Hand;

            var topHighlight = new Border
            {
                Height = 1,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(12, 0, 12, 0),
                IsHitTestVisible = false,
                Background = ModernTheme.B(mt.Dark ? Color.FromArgb(0x78, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xFF, 0xFF, 0xFF, 0xFF))
            };

            var body = new StackPanel { Margin = new Thickness(14, 10, 14, 10) };
            codeText.FontFamily = ModernTheme.MonoFont;
            codeText.FontSize = 24;
            codeText.FontWeight = FontWeights.Bold;
            codeText.Foreground = ModernTheme.B(mt.TextPrimary);
            sub.FontFamily = ModernTheme.UiFont;
            sub.FontSize = 11.5;
            sub.Foreground = ModernTheme.B(mt.TextSecondary);
            sub.Margin = new Thickness(0, 3, 0, 0);
            sub.TextTrimming = TextTrimming.CharacterEllipsis;

            bar.Background = ModernTheme.B(mt.Brand);
            barHost.Children.Add(new Border { Background = ModernTheme.B(mt.SwitchOff), CornerRadius = new CornerRadius(2) });
            barHost.Children.Add(bar);

            body.Children.Add(codeText);
            body.Children.Add(sub);
            body.Children.Add(barHost);
            var cardHost = new Grid();
            cardHost.Children.Add(topHighlight);
            cardHost.Children.Add(body);
            card.Child = cardHost;
            Content = new Grid { Children = { card } };

            MouseLeftButtonUp += delegate
            {
                if (!copied)
                {
                    var h = CopyRequested;
                    if (h != null) h();
                    return;
                }
                Finish();
            };
            life.Interval = TimeSpan.FromMilliseconds(100);
            life.Tick += delegate
            {
                double left = (until - DateTime.UtcNow).TotalSeconds;
                if (left <= 0) { Finish(); return; }
                bar.Width = Math.Max(0, barHost.ActualWidth * (left / totalSeconds));
                Render((int)Math.Ceiling(left));
            };
        }

        string device = "", code = "";
        bool showPlain, copied;

        void Render(int secondsLeft)
        {
            codeText.Text = Feedback.OtpTitle(code, showPlain, secondsLeft);
            sub.Text = Feedback.OtpSub(device, showPlain, copied, secondsLeft);
        }

        public void MarkCopied()
        {
            copied = true;
            Render((int)Math.Ceiling(Math.Max(0, (until - DateTime.UtcNow).TotalSeconds)));
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            var hwnd = new WindowInteropHelper(this).Handle;
            Native.SetExStyle(hwnd, Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW, true);
            Native.ExcludeFromCapture(hwnd);
            HwndSource.FromHwnd(hwnd).AddHook(delegate (IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled)
            {
                if (msg == Native.WM_MOUSEACTIVATE) { handled = true; return new IntPtr(Native.MA_NOACTIVATE); }
                return IntPtr.Zero;
            });
        }

        public void Present(EdgeZone zone, string code, string fromDevice, int ttlSeconds, bool copied, bool showPlaintext)
        {
            var mt = ModernTheme.Current();
            card.Background = new LinearGradientBrush(
                mt.Dark ? Color.FromArgb(0xCC, 0x22, 0x26, 0x30) : Color.FromArgb(0xD4, 0xFF, 0xFF, 0xFF),
                mt.Dark ? Color.FromArgb(0xDC, 0x17, 0x1A, 0x22) : Color.FromArgb(0xE2, 0xF3, 0xF5, 0xF8), 90);
            card.BorderBrush = ModernTheme.B(mt.Dark ? Color.FromArgb(0x48, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xD8, 0xFF, 0xFF, 0xFF));
            bar.Background = ModernTheme.B(mt.Brand);
            codeText.Foreground = ModernTheme.B(mt.TextPrimary);
            sub.Foreground = ModernTheme.B(mt.TextSecondary);

            totalSeconds = Math.Max(5, ttlSeconds);
            device = fromDevice ?? "";
            this.code = code ?? "";
            this.copied = copied;
            showPlain = showPlaintext;
            codeText.FontFamily = showPlaintext ? ModernTheme.MonoFont : ModernTheme.UiFont;
            codeText.FontSize = showPlaintext ? 24 : 13.5;
            Render(totalSeconds);

            double scale = zone.Scale;
            var wa = zone.Screen.WorkingArea;
            var bd = zone.Screen.Bounds;
            int wPx = (int)Math.Round((WidthDip + 2 * PadDip) * scale);
            int hPx = (int)Math.Round((HeightDip + 2 * PadDip) * scale);

            int x, y;
            if (zone.Side == EdgeSide.Top)
            {
                x = bd.Left + (bd.Width - wPx) / 2;
                y = bd.Top + (int)Math.Round(10 * scale);
            }
            else
            {
                int m = (int)Math.Round(6 * scale);
                x = zone.Side == EdgeSide.Left ? wa.Left + m : wa.Right - wPx - m;
                y = Math.Max(wa.Top, Math.Min(wa.Bottom - hPx, zone.Hit.Top + zone.Hit.Height / 2 - hPx / 2 - (int)(150 * scale)));
            }
            Place(new System.Drawing.Rectangle(x, y, wPx, hPx));
            until = DateTime.UtcNow.AddSeconds(totalSeconds);
            bar.Width = barHost.ActualWidth;
            if (!IsVisible) Show();
            Native.SetWindowPos(new WindowInteropHelper(this).Handle, Native.HWND_TOPMOST, 0, 0, 0, 0,
                Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
            card.Opacity = 0;
            card.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(180)));
            life.Start();
        }

        public void Dismiss()
        {
            life.Stop();
            code = "";
            if (IsVisible) Hide();
        }

        void Finish()
        {
            life.Stop();
            code = "";
            Hide();
            var h = Burned;
            if (h != null) h();
        }
    }
}
