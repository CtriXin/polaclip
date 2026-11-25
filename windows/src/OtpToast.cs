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
    /// The light side toast for a verification code pushed from a phone: shows the code, says it was copied,
    /// and counts the 60 seconds down. It never takes focus, and the code is never written to history.
    sealed class OtpToast : ScreenWindow
    {
        const double WidthDip = 308, HeightDip = 92, PadDip = 14;
        readonly Border card = new Border();
        readonly Border bar = new Border { Height = 3, HorizontalAlignment = HorizontalAlignment.Left, CornerRadius = new CornerRadius(2) };
        readonly TextBlock codeText = new TextBlock();
        readonly TextBlock sub = new TextBlock();
        readonly DispatcherTimer life = new DispatcherTimer();
        readonly Grid barHost = new Grid { Height = 3, Margin = new Thickness(0, 8, 0, 0) };
        DateTime until;
        int totalSeconds = 60;

        /// Raised once when the toast ends, by timeout (burned=true) or by a click (burned=true: the user burned it early).
        public event Action Burned;
        /// Raised on a click while the code has not been copied yet (auto-copy off): the controller then copies it.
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

            var theme = Theme.Current();
            card.Background = new SolidColorBrush(theme.Paper);
            card.BorderBrush = new SolidColorBrush(theme.PaperEdge);
            card.BorderThickness = new Thickness(1);
            card.CornerRadius = new CornerRadius(4);
            card.Margin = new Thickness(PadDip);
            card.Effect = new DropShadowEffect { BlurRadius = 18, ShadowDepth = 3, Opacity = theme.Dark ? 0.7 : 0.35, Color = Colors.Black };
            card.Cursor = Cursors.Hand;

            var g = new Grid();
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.Children.Add(new SprocketStrip(DeviceStyle.Strip("android", ""), theme.Table));

            var body = new StackPanel { Margin = new Thickness(10, 8, 12, 8) };
            Grid.SetColumn(body, 1);
            codeText.FontFamily = new FontFamily("Consolas");
            codeText.FontSize = 26;
            codeText.FontWeight = FontWeights.Bold;
            codeText.Foreground = new SolidColorBrush(theme.Ink);
            sub.FontSize = 11.5;
            sub.Foreground = new SolidColorBrush(theme.Muted);
            sub.Margin = new Thickness(0, 2, 0, 0);
            sub.TextTrimming = TextTrimming.CharacterEllipsis;
            bar.Background = new SolidColorBrush(Color.FromRgb(0xC0, 0x39, 0x2B));
            barHost.Children.Add(new Border { Background = new SolidColorBrush(Color.FromArgb(0x30, 0x80, 0x80, 0x80)), CornerRadius = new CornerRadius(2) });
            barHost.Children.Add(bar);
            body.Children.Add(codeText);
            body.Children.Add(sub);
            body.Children.Add(barHost);
            g.Children.Add(body);
            card.Child = g;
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

        /// The headline is a fixed sentence ("验证码已就绪 · N秒后自动清除"); the digits are shown only when the
        /// user opted in. The second line says whom it came from and how to paste.
        void Render(int secondsLeft)
        {
            codeText.Text = Feedback.OtpTitle(code, showPlain, secondsLeft);
            sub.Text = Feedback.OtpSub(device, showPlain, copied, secondsLeft);
        }

        /// The code reached the clipboard after the toast was shown (click on a not-yet-copied toast).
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
            HwndSource.FromHwnd(hwnd).AddHook(delegate (IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled)
            {
                if (msg == Native.WM_MOUSEACTIVATE) { handled = true; return new IntPtr(Native.MA_NOACTIVATE); }
                return IntPtr.Zero;
            });
        }

        /// Show (or replace) the toast beside the edge zone.
        public void Present(EdgeZone zone, string code, string fromDevice, int ttlSeconds, bool copied, bool showPlaintext)
        {
            totalSeconds = Math.Max(5, ttlSeconds);
            device = fromDevice ?? "";
            this.code = code ?? "";
            this.copied = copied;
            showPlain = showPlaintext;
            // big mono digits only for the opt-in plaintext mode; otherwise a quiet sentence
            codeText.FontFamily = showPlaintext ? new FontFamily("Consolas") : new FontFamily("Segoe UI");
            codeText.FontSize = showPlaintext ? 26 : 14;
            Render(totalSeconds);

            double scale = zone.Scale;
            var wa = zone.Screen.WorkingArea;
            int wPx = (int)Math.Round((WidthDip + 2 * PadDip) * scale);
            int hPx = (int)Math.Round((HeightDip + 2 * PadDip) * scale);
            int m = (int)Math.Round(4 * scale);
            int x = zone.Side == EdgeSide.Left ? wa.Left + m : wa.Right - wPx - m;
            int y = Math.Max(wa.Top, Math.Min(wa.Bottom - hPx, zone.Hit.Top + zone.Hit.Height / 2 - hPx / 2 - (int)(160 * scale)));
            Place(new System.Drawing.Rectangle(x, y, wPx, hPx));
            until = DateTime.UtcNow.AddSeconds(totalSeconds);
            bar.Width = barHost.ActualWidth;
            if (!IsVisible) Show();
            Native.SetWindowPos(new WindowInteropHelper(this).Handle, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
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
