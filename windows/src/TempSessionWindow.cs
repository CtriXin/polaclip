using System;
using System.Collections.Generic;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace PolaClip
{
    sealed class TempSessionWindow : Window
    {
        readonly ModernTheme mt = ModernTheme.Current();
        readonly TextBlock codeDisplay = new TextBlock();
        readonly TextBlock statusDisplay = new TextBlock();
        readonly TextBlock membersDisplay = new TextBlock();
        readonly TextBlock feedback = new TextBlock();
        TextBox joinInput;
        CheckBox auto;
        Border activeCard;
        int duration = 1800;

        public TempSessionWindow()
        {
            Title = "临时互联";
            Width = 420;
            Height = 610;
            MinWidth = 390;
            MinHeight = 560;
            WindowStartupLocation = WindowStartupLocation.CenterOwner;
            Background = ModernTheme.B(mt.Canvas);
            Foreground = ModernTheme.B(mt.TextPrimary);
            FontFamily = ModernTheme.UiFont;

            var root = new StackPanel { Margin = new Thickness(22) };
            root.Children.Add(BuildHeader());
            root.Children.Add(BuildCreateCard());
            root.Children.Add(BuildJoinCard(out joinInput));
            activeCard = BuildActiveCard(out auto);
            root.Children.Add(activeCard);
            feedback.Foreground = ModernTheme.B(mt.Success);
            feedback.FontSize = 11.5;
            feedback.TextWrapping = TextWrapping.Wrap;
            feedback.Margin = new Thickness(2, 0, 2, 0);
            root.Children.Add(feedback);

            var host = new Border { Child = root };
            Content = host;
            SourceInitialized += delegate { ModernTheme.ApplyGlassBackdrop(this, host, mt.Dark); };
            TempSession.Shared.Changed += OnSessionChanged;
            Closed += delegate { TempSession.Shared.Changed -= OnSessionChanged; };
            RefreshView();
        }

        UIElement BuildHeader()
        {
            var row = new Grid { Margin = new Thickness(0, 0, 0, 14) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var icon = new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(8), Background = ModernTheme.B(mt.BrandSoft) };
            icon.Child = new Path
            {
                Data = Geometry.Parse("M5,10 A3,3 0 1 1 11,10 M3,17 C3.5,14.5 5,13.5 8,13.5 C11,13.5 12.5,14.5 13,17 M8,7 L8,12 M6,9 L8,11 L10,9"),
                Stroke = ModernTheme.B(mt.Brand), StrokeThickness = 1.5,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center
            };
            row.Children.Add(icon);
            var text = new StackPanel { Margin = new Thickness(10, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            text.Children.Add(new TextBlock { Text = "临时互联", FontSize = 16, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(mt.TextPrimary) });
            text.Children.Add(new TextBlock { Text = "纯内存 E2EE · 不影响永久同步组", FontSize = 11, Foreground = ModernTheme.B(mt.TextSecondary), Margin = new Thickness(0, 2, 0, 0) });
            Grid.SetColumn(text, 1);
            row.Children.Add(text);
            return row;
        }

        Border BuildCreateCard()
        {
            var stack = new StackPanel();
            stack.Children.Add(mt.SectionHeader("发起临时房间"));
            stack.Children.Add(mt.SubText("房间只在内存中存在，到期或退出后立即失效。"));
            var durationRow = new StackPanel { Orientation = Orientation.Horizontal };
            Button shortButton = null;
            Button longButton = null;
            shortButton = mt.SecondaryButton("30 分钟", delegate { duration = 1800; PaintDuration(shortButton, longButton); }, 32);
            longButton = mt.SecondaryButton("2 小时", delegate { duration = 7200; PaintDuration(shortButton, longButton); }, 32);
            shortButton.Margin = new Thickness(0, 0, 6, 0);
            durationRow.Children.Add(shortButton);
            durationRow.Children.Add(longButton);
            stack.Children.Add(durationRow);
            var create = mt.PrimaryButton("发起临时房间", delegate { TempSession.Shared.Create(duration); }, 36);
            create.HorizontalAlignment = HorizontalAlignment.Stretch;
            create.Margin = new Thickness(0, 10, 0, 0);
            stack.Children.Add(create);
            var card = mt.CardBox(stack);
            card.Margin = new Thickness(0, 0, 0, 10);
            Dispatcher.BeginInvoke(new Action(delegate { PaintDuration(shortButton, longButton); }));
            return card;
        }

        void PaintDuration(Button shortButton, Button longButton)
        {
            if (shortButton == null || longButton == null) return;
            shortButton.Background = ModernTheme.B(duration == 1800 ? mt.Brand : mt.Card);
            shortButton.Foreground = ModernTheme.B(duration == 1800 ? Colors.White : mt.TextPrimary);
            longButton.Background = ModernTheme.B(duration == 7200 ? mt.Brand : mt.Card);
            longButton.Foreground = ModernTheme.B(duration == 7200 ? Colors.White : mt.TextPrimary);
        }

        Border BuildJoinCard(out TextBox input)
        {
            var stack = new StackPanel();
            stack.Children.Add(mt.SectionHeader("加入临时房间"));
            stack.Children.Add(mt.SubText("输入 6 位码或粘贴 polaclip://temp 链接。"));
            var inputHost = mt.RoundedInput(out input, "输入 6 位码或粘贴 polaclip://temp 链接", 36, true);
            var joinInput = input;
            stack.Children.Add(inputHost);
            var buttons = new Grid { Margin = new Thickness(0, 8, 0, 0) };
            buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            buttons.Children.Add(mt.SecondaryButton("粘贴", delegate { if (Clipboard.ContainsText()) joinInput.Text = Clipboard.GetText(); }, 32));
            var join = mt.PrimaryButton("加入房间", delegate { JoinSmart(joinInput.Text); }, 32);
            join.Margin = new Thickness(8, 0, 0, 0);
            Grid.SetColumn(join, 1);
            buttons.Children.Add(join);
            stack.Children.Add(buttons);
            var card = mt.CardBox(stack);
            card.Margin = new Thickness(0, 0, 0, 10);
            return card;
        }

        Border BuildActiveCard(out CheckBox toggle)
        {
            var stack = new StackPanel();
            stack.Children.Add(mt.SectionHeader("当前房间"));
            codeDisplay.FontFamily = ModernTheme.MonoFont;
            codeDisplay.FontSize = 30;
            codeDisplay.FontWeight = FontWeights.Bold;
            codeDisplay.Foreground = ModernTheme.B(mt.Brand);
            codeDisplay.Margin = new Thickness(0, 2, 0, 2);
            stack.Children.Add(codeDisplay);
            statusDisplay.FontSize = 11.5;
            statusDisplay.Foreground = ModernTheme.B(mt.TextSecondary);
            statusDisplay.TextWrapping = TextWrapping.Wrap;
            stack.Children.Add(statusDisplay);
            membersDisplay.FontSize = 11.5;
            membersDisplay.Foreground = ModernTheme.B(mt.TextPrimary);
            membersDisplay.TextWrapping = TextWrapping.Wrap;
            membersDisplay.Margin = new Thickness(0, 8, 0, 8);
            stack.Children.Add(membersDisplay);
            var actions = new WrapPanel();
            actions.Children.Add(mt.SecondaryButton("复制码", CopyCode, 30));
            actions.Children.Add(mt.SecondaryButton("复制邀请链接", CopyInvite, 30));
            actions.Children.Add(mt.SecondaryButton("发当前剪贴板", SendClipboard, 30));
            stack.Children.Add(actions);
            toggle = mt.ToggleSwitch(TempSession.Shared.AutoBidirectional, delegate { });
            toggle.Margin = new Thickness(0, 10, 0, 0);
            toggle.Checked += AutoChecked;
            toggle.Unchecked += AutoUnchecked;
            var toggleRow = new Grid();
            toggleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            toggleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            toggleRow.Children.Add(new TextBlock { Text = "双向自动互传（自动拦截密钥）", FontSize = 11.5, Foreground = ModernTheme.B(mt.TextSecondary), VerticalAlignment = VerticalAlignment.Center });
            Grid.SetColumn(toggle, 1);
            toggleRow.Children.Add(toggle);
            stack.Children.Add(toggleRow);
            var danger = mt.DangerButton("结束 / 退出临时房间", delegate { TempSession.Shared.CloseOrLeave(); }, 32);
            danger.HorizontalAlignment = HorizontalAlignment.Stretch;
            danger.Margin = new Thickness(0, 10, 0, 0);
            stack.Children.Add(danger);
            var card = mt.CardBox(stack);
            card.Margin = new Thickness(0, 0, 0, 10);
            return card;
        }

        void JoinSmart(string raw)
        {
            string text = (raw ?? "").Trim();
            if (text.StartsWith("polaclip://temp", StringComparison.OrdinalIgnoreCase)) TempSession.Shared.JoinLink(text);
            else TempSession.Shared.JoinCode(text);
        }

        void CopyCode()
        {
            string value = TempSessionCrypto.FormatCode(TempSession.Shared.Code);
            if (!string.IsNullOrEmpty(value)) { Clipboard.SetText(value); feedback.Text = "已复制 6 位邀请码"; }
        }

        void CopyInvite()
        {
            string value = TempSession.Shared.InviteLink;
            if (string.IsNullOrEmpty(value)) value = TempSessionCrypto.FormatCode(TempSession.Shared.Code);
            if (!string.IsNullOrEmpty(value)) { Clipboard.SetText(value); feedback.Text = "已复制邀请链接"; }
        }

        void SendClipboard()
        {
            if (Clipboard.ContainsText()) TempSession.Shared.SendText(Clipboard.GetText(), true);
            else if (Clipboard.ContainsImage()) TempSession.Shared.SendImage(ClipboardWatcher.EncodePng(Clipboard.GetImage()), "image/png", true);
            feedback.Text = "已发送当前剪贴板";
        }

        void OnSessionChanged() { Dispatcher.BeginInvoke(new Action(RefreshView)); }

        void RefreshView()
        {
            bool active = TempSession.Shared.Active;
            activeCard.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
            codeDisplay.Text = active ? TempSessionCrypto.FormatCode(TempSession.Shared.Code) : "未连接";
            statusDisplay.Text = active ? TempSession.Shared.StatusMessage : "未加入临时房间 · 纯内存端到端加密";
            IList<TempMemberInfo> list = TempSession.Shared.Members;
            var sb = new StringBuilder();
            if (active)
            {
                sb.Append("在线成员（");
                sb.Append(list.Count);
                sb.Append("）：");
                for (int i = 0; i < list.Count; i++)
                {
                    if (i > 0) sb.Append("、");
                    sb.Append(list[i].Name);
                    if (list[i].IsHost) sb.Append("(房主)");
                }
            }
            membersDisplay.Text = sb.ToString();
            if (auto != null) auto.IsChecked = TempSession.Shared.AutoBidirectional;
        }

        void AutoChecked(object sender, RoutedEventArgs e) { TempSession.Shared.AutoBidirectional = true; }
        void AutoUnchecked(object sender, RoutedEventArgs e) { TempSession.Shared.AutoBidirectional = false; }
    }
}
