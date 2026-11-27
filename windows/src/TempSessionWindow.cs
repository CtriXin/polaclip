using System;
using System.Windows;
using System.Windows.Controls;

namespace PolaClip
{
    sealed class TempSessionWindow : Window
    {
        readonly TextBox code = new TextBox { Width = 150, Margin = new Thickness(0, 6, 0, 6) };
        readonly TextBox link = new TextBox { Width = 260, Margin = new Thickness(0, 6, 0, 6) };
        readonly CheckBox auto = new CheckBox { Content = "双向自动互传", Margin = new Thickness(0, 8, 0, 8) };

        public TempSessionWindow()
        {
            Title = "🤝 临时互联";
            Width = 360;
            SizeToContent = SizeToContent.Height;
            WindowStartupLocation = WindowStartupLocation.CenterOwner;
            var panel = new StackPanel { Margin = new Thickness(18) };
            panel.Children.Add(new TextBlock { Text = "临时会话房间", FontSize = 18, FontWeight = FontWeights.Bold });
            var create = new Button { Content = "发起 30 分钟房间", Margin = new Thickness(0, 14, 0, 4) };
            create.Click += delegate { TempSession.Shared.Create(1800); };
            panel.Children.Add(create);
            var createLong = new Button { Content = "发起 2 小时房间", Margin = new Thickness(0, 4, 0, 8) };
            createLong.Click += delegate { TempSession.Shared.Create(7200); };
            panel.Children.Add(createLong);
            panel.Children.Add(code);
            var join = new Button { Content = "按代码加入" };
            join.Click += delegate { TempSession.Shared.JoinCode(code.Text); };
            panel.Children.Add(join);
            panel.Children.Add(link);
            var joinLink = new Button { Content = "按链接加入" };
            joinLink.Click += delegate { TempSession.Shared.JoinLink(link.Text); };
            panel.Children.Add(joinLink);
            panel.Children.Add(auto);
            auto.Checked += delegate { TempSession.Shared.AutoBidirectional = true; };
            auto.Unchecked += delegate { TempSession.Shared.AutoBidirectional = false; };
            var copy = new Button { Content = "复制代码 / 链接", Margin = new Thickness(0, 4, 0, 4) };
            copy.Click += delegate
            {
                string text = TempSession.Shared.InviteLink;
                if (string.IsNullOrEmpty(text)) text = TempSessionCrypto.FormatCode(TempSession.Shared.Code);
                if (!string.IsNullOrEmpty(text)) System.Windows.Clipboard.SetText(text);
            };
            panel.Children.Add(copy);
            var send = new Button { Content = "发当前剪贴板", Margin = new Thickness(0, 4, 0, 4) };
            send.Click += delegate
            {
                if (Clipboard.ContainsText()) TempSession.Shared.SendText(Clipboard.GetText(), true);
                else if (Clipboard.ContainsImage())
                {
                    TempSession.Shared.SendImage(ClipboardWatcher.EncodePng(Clipboard.GetImage()), "image/png", true);
                }
            };
            panel.Children.Add(send);
            var close = new Button { Content = "结束 / 退出临时互联" };
            close.Click += delegate { TempSession.Shared.CloseOrLeave(); Close(); };
            panel.Children.Add(close);
            Content = panel;
        }
    }
}
