using System;
using System.Collections.Generic;
using System.Text;
using System.Windows;
using System.Windows.Controls;

namespace PolaClip
{
    sealed class TempSessionWindow : Window
    {
        readonly TextBlock codeDisplay = new TextBlock { FontSize = 24, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 8, 0, 4) };
        readonly TextBlock statusDisplay = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6) };
        readonly TextBlock membersDisplay = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8) };
        readonly TextBox code = new TextBox { Width = 150, Margin = new Thickness(0, 6, 0, 6) };
        readonly TextBox link = new TextBox { Width = 260, Margin = new Thickness(0, 6, 0, 6) };
        readonly CheckBox auto = new CheckBox { Content = "双向自动互传（自动拦截密钥）", Margin = new Thickness(0, 8, 0, 8) };

        public TempSessionWindow()
        {
            Title = "🤝 临时互联";
            Width = 380;
            SizeToContent = SizeToContent.Height;
            WindowStartupLocation = WindowStartupLocation.CenterOwner;
            var panel = new StackPanel { Margin = new Thickness(18) };
            panel.Children.Add(new TextBlock { Text = "临时会话房间（不影响永久同步组）", FontSize = 16, FontWeight = FontWeights.Bold });
            panel.Children.Add(codeDisplay);
            panel.Children.Add(statusDisplay);
            panel.Children.Add(membersDisplay);
            var create = new Button { Content = "发起 30 分钟房间", Margin = new Thickness(0, 8, 0, 4) };
            create.Click += delegate { TempSession.Shared.Create(1800); };
            panel.Children.Add(create);
            var createLong = new Button { Content = "发起 2 小时房间", Margin = new Thickness(0, 4, 0, 8) };
            createLong.Click += delegate { TempSession.Shared.Create(7200); };
            panel.Children.Add(createLong);
            panel.Children.Add(new TextBlock { Text = "输入 6 位代码加入：", FontSize = 12 });
            panel.Children.Add(code);
            var join = new Button { Content = "按代码加入", Margin = new Thickness(0, 0, 0, 6) };
            join.Click += delegate { TempSession.Shared.JoinCode(code.Text); };
            panel.Children.Add(join);
            panel.Children.Add(new TextBlock { Text = "或粘贴 polaclip://temp 链接：", FontSize = 12 });
            panel.Children.Add(link);
            var joinLink = new Button { Content = "按链接加入", Margin = new Thickness(0, 0, 0, 6) };
            joinLink.Click += delegate { TempSession.Shared.JoinLink(link.Text); };
            panel.Children.Add(joinLink);
            panel.Children.Add(auto);
            auto.IsChecked = TempSession.Shared.AutoBidirectional;
            auto.Checked += delegate { TempSession.Shared.AutoBidirectional = true; };
            auto.Unchecked += delegate { TempSession.Shared.AutoBidirectional = false; };
            var copyCode = new Button { Content = "复制 6 位代码", Margin = new Thickness(0, 4, 0, 4) };
            copyCode.Click += delegate
            {
                string formatted = TempSessionCrypto.FormatCode(TempSession.Shared.Code);
                if (!string.IsNullOrEmpty(formatted)) System.Windows.Clipboard.SetText(formatted);
            };
            panel.Children.Add(copyCode);
            var copy = new Button { Content = "复制邀请链接", Margin = new Thickness(0, 4, 0, 4) };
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
            var close = new Button { Content = "结束 / 退出临时互联", Margin = new Thickness(0, 4, 0, 0) };
            close.Click += delegate { TempSession.Shared.CloseOrLeave(); Close(); };
            panel.Children.Add(close);
            Content = panel;
            TempSession.Shared.Changed += OnSessionChanged;
            Closed += delegate { TempSession.Shared.Changed -= OnSessionChanged; };
            RefreshView();
        }

        void OnSessionChanged()
        {
            Dispatcher.BeginInvoke(new Action(RefreshView));
        }

        void RefreshView()
        {
            if (TempSession.Shared.Active)
            {
                codeDisplay.Text = TempSessionCrypto.FormatCode(TempSession.Shared.Code);
                codeDisplay.Visibility = Visibility.Visible;
                statusDisplay.Text = TempSession.Shared.StatusMessage;
                IList<TempMemberInfo> list = TempSession.Shared.Members;
                var sb = new StringBuilder();
                sb.Append("在线成员（");
                sb.Append(list.Count);
                sb.Append("）：");
                for (int i = 0; i < list.Count; i++)
                {
                    if (i > 0) sb.Append("、");
                    sb.Append(list[i].Name);
                    if (list[i].IsHost) sb.Append("(房主)");
                }
                membersDisplay.Text = sb.ToString();
            }
            else
            {
                codeDisplay.Text = "";
                codeDisplay.Visibility = Visibility.Collapsed;
                statusDisplay.Text = "未加入临时房间 · 纯内存端到端加密";
                membersDisplay.Text = "";
            }
            auto.IsChecked = TempSession.Shared.AutoBidirectional;
        }
    }
}
