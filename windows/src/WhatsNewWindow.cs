using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Interop;
using WpfColor = System.Windows.Media.Color;

namespace PolaClip
{
    sealed class WhatsNewWindow : Window
    {
        static WhatsNewWindow current;
        readonly Controller controller;

        public static void Show(Controller controller, bool manual)
        {
            if (current != null) { current.Activate(); return; }
            current = new WhatsNewWindow(controller);
            current.Show();
            current.Activate();
        }

        WhatsNewWindow(Controller controller)
        {
            this.controller = controller;
            Title = "PolaClip · 本版更新";
            Width = 480;
            Height = 400;
            MinWidth = 440;
            MinHeight = 360;
            ResizeMode = ResizeMode.NoResize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            Background = ModernTheme.B(ModernTheme.Current().Canvas);
            Foreground = ModernTheme.B(ModernTheme.Current().TextPrimary);
            FontFamily = ModernTheme.UiFont;
            ShowInTaskbar = false;
            Content = BuildContent();
            KeyDown += delegate(object sender, KeyEventArgs e) { if (e.Key == Key.Escape) Close(); };
            Closed += delegate { GuidePersistence.MarkWhatsNewSeen(); if (current == this) current = null; };
            SourceInitialized += delegate
            {
                try { Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle); } catch (Exception) { }
            };
        }

        UIElement BuildContent()
        {
            ModernTheme theme = ModernTheme.Current();
            var root = new Grid { Margin = new Thickness(22) };
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var header = new DockPanel();
            var badge = new Border { Background = ModernTheme.B(WpfColor.FromArgb(0x24, theme.Brand.R, theme.Brand.G, theme.Brand.B)), BorderBrush = ModernTheme.B(WpfColor.FromArgb(0x55, theme.Brand.R, theme.Brand.G, theme.Brand.B)), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(7), Padding = new Thickness(7, 3, 7, 3), Child = new TextBlock { Text = AppVersionInfo.VersionDisplay, FontFamily = ModernTheme.MonoFont, FontSize = 10.5, Foreground = ModernTheme.B(theme.Brand) } };
            DockPanel.SetDock(badge, Dock.Right);
            header.Children.Add(badge);
            header.Children.Add(new StackPanel { Children = { new TextBlock { Text = "本版更新亮点", FontSize = 21, FontWeight = FontWeights.SemiBold }, new TextBlock { Text = "三件事，马上试一下", FontSize = 11.5, Foreground = ModernTheme.B(theme.TextSecondary), Margin = new Thickness(0, 4, 0, 0) } } });
            Grid.SetRow(header, 0);
            root.Children.Add(header);
            var highlights = new StackPanel { Margin = new Thickness(0, 16, 0, 12) };
            AddHighlight(highlights, theme, "01", "原位 OCR 框选与分词大爆炸", "拖选图片区域，把需要的词块直接复制出来。", delegate { Close(); OnboardingGuideWindow.ShowManual(controller, 1); });
            AddHighlight(highlights, theme, "02", "浮动便利贴逐行即焚", "复制一行，马上焚毁一行，桌面留下清爽的临时工作区。", delegate { Close(); OnboardingGuideWindow.ShowManual(controller, 2); });
            AddHighlight(highlights, theme, "03", "交互式新手引导与快门拍照动效", "从顶边或侧边唤出暗盒，示例快门动效可以单独试玩。", delegate { Close(); OnboardingGuideWindow.ShowManual(controller, 0); });
            Grid.SetRow(highlights, 1);
            root.Children.Add(highlights);
            var done = theme.PrimaryButton("知道了", delegate { Close(); }, 34);
            done.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetRow(done, 2);
            root.Children.Add(done);
            return root;
        }

        void AddHighlight(StackPanel host, ModernTheme theme, string number, string title, string detail, Action tryAction)
        {
            var row = new Grid { Margin = new Thickness(0, 0, 0, 8) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new TextBlock { Text = number, FontFamily = ModernTheme.MonoFont, FontSize = 11, Foreground = ModernTheme.B(theme.Brand), VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 0, 0) });
            var copy = new StackPanel();
            copy.Children.Add(new TextBlock { Text = title, FontSize = 12.8, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(theme.TextPrimary) });
            copy.Children.Add(new TextBlock { Text = detail, FontSize = 10.8, Foreground = ModernTheme.B(theme.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 3, 8, 0) });
            Grid.SetColumn(copy, 1);
            row.Children.Add(copy);
            Button button = theme.SecondaryButton("试一下", tryAction, 28);
            button.MinWidth = 58;
            Grid.SetColumn(button, 2);
            row.Children.Add(button);
            host.Children.Add(row);
        }
    }
}
