using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;
using Forms = System.Windows.Forms;
using DrawingBitmap = System.Drawing.Bitmap;
using DrawingBrushes = System.Drawing.Brushes;
using DrawingColor = System.Drawing.Color;
using DrawingFont = System.Drawing.Font;
using DrawingFontStyle = System.Drawing.FontStyle;
using DrawingGraphics = System.Drawing.Graphics;
using DrawingImageFormat = System.Drawing.Imaging.ImageFormat;
using DrawingPixelFormat = System.Drawing.Imaging.PixelFormat;
using DrawingPens = System.Drawing.Pens;
using DrawingSmoothingMode = System.Drawing.Drawing2D.SmoothingMode;
using WpfColor = System.Windows.Media.Color;

namespace PolaClip
{
    sealed class OnboardingGuideWindow : Window
    {
        static OnboardingGuideWindow current;
        readonly Controller controller;
        readonly Grid contentHost = new Grid();
        readonly StackPanel stepBar = new StackPanel { Orientation = Orientation.Horizontal };
        readonly TextBlock stepTitle = new TextBlock();
        readonly TextBlock stepHint = new TextBlock();
        readonly Button previousButton = new Button();
        readonly Button nextButton = new Button();
        readonly Button skipButton = new Button();
        readonly TextBlock shutterStatus = new TextBlock();
        readonly TextBlock ocrCompletion = new TextBlock();
        readonly DispatcherTimer shutterTimer = new DispatcherTimer();
        readonly List<Border> ocrRegions = new List<Border>();
        readonly List<string> ocrTokens = new List<string>();
        readonly List<Border> ocrChips = new List<Border>();
        readonly HashSet<int> selectedOcrRegions = new HashSet<int>();
        readonly HashSet<int> selectedOcrTokens = new HashSet<int>();
        GuideStickyDemoState stickyState;
        Canvas ocrCanvas;
        Border shutterPreview;
        Point ocrDragStart;
        bool ocrDragging;
        int ocrTokenDragStart = -1;
        int ocrTokenDragEnd = -1;
        int step;
        bool shutterAnimating;

        public static void ShowAutomatic(Controller controller)
        {
            ShowInternal(controller, 0);
        }

        public static void ShowManual(Controller controller, int initialStep)
        {
            ShowInternal(controller, initialStep);
        }

        static void ShowInternal(Controller controller, int initialStep)
        {
            if (current != null)
            {
                current.step = Math.Max(0, Math.Min(3, initialStep));
                current.RebuildStep();
                current.Show();
                current.Activate();
                return;
            }
            current = new OnboardingGuideWindow(controller, initialStep);
            current.Show();
            current.Activate();
        }

        OnboardingGuideWindow(Controller controller, int initialStep)
        {
            this.controller = controller;
            step = Math.Max(0, Math.Min(3, initialStep));
            Title = "PolaClip · 交互式引导";
            Width = 700;
            Height = 600;
            MinWidth = 620;
            MinHeight = 520;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            ResizeMode = ResizeMode.CanResize;
            Background = ModernTheme.B(ModernTheme.Current().Canvas);
            Foreground = ModernTheme.B(ModernTheme.Current().TextPrimary);
            FontFamily = ModernTheme.UiFont;
            ShowInTaskbar = false;
            shutterTimer.Interval = TimeSpan.FromMilliseconds(80);
            shutterTimer.Tick += delegate { TickShutter(); };
            Content = BuildShell();
            KeyDown += delegate(object sender, KeyEventArgs e) { if (e.Key == Key.Escape) Close(); };
            Closed += delegate
            {
                shutterTimer.Stop();
                if (current == this) current = null;
                GuidePersistence.CompleteOnboarding();
            };
            SourceInitialized += delegate
            {
                try { Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle); } catch (Exception) { }
            };
            RebuildStep();
        }

        UIElement BuildShell()
        {
            ModernTheme theme = ModernTheme.Current();
            var root = new Grid { Margin = new Thickness(22) };
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var header = new StackPanel();
            var titleRow = new DockPanel();
            var badge = new Border
            {
                Background = ModernTheme.B(WpfColor.FromArgb(0x22, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                BorderBrush = ModernTheme.B(WpfColor.FromArgb(0x55, theme.Brand.R, theme.Brand.G, theme.Brand.B)),
                BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8),
                Padding = new Thickness(8, 4, 8, 4), Child = new TextBlock { Text = "WAVE 5", FontFamily = ModernTheme.MonoFont, FontSize = 10.5, Foreground = ModernTheme.B(theme.Brand) }
            };
            DockPanel.SetDock(badge, Dock.Right);
            titleRow.Children.Add(badge);
            titleRow.Children.Add(new TextBlock { Text = "把暗盒的几个动作亲手试一遍", FontSize = 23, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(theme.TextPrimary) });
            header.Children.Add(titleRow);
            header.Children.Add(new TextBlock { Text = "四步完成引导，可随时跳过，也可以从托盘或设置再次打开。", FontSize = 12.2, Foreground = ModernTheme.B(theme.TextSecondary), Margin = new Thickness(0, 5, 0, 14) });
            for (int i = 0; i < 4; i++)
            {
                int index = i;
                var pill = new Border
                {
                    Height = 30, MinWidth = 118, Margin = new Thickness(i == 0 ? 0 : 6, 0, 0, 0),
                    CornerRadius = new CornerRadius(9), Cursor = Cursors.Hand,
                    Child = new TextBlock { Text = StepName(i), TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center, FontSize = 11.5 }
                };
                pill.MouseLeftButtonUp += delegate { step = index; RebuildStep(); };
                stepBar.Children.Add(pill);
            }
            header.Children.Add(stepBar);
            Grid.SetRow(header, 0);
            root.Children.Add(header);

            var contentCard = new Border
            {
                Margin = new Thickness(0, 16, 0, 12), Padding = new Thickness(16),
                CornerRadius = new CornerRadius(14), BorderThickness = new Thickness(1),
                BorderBrush = ModernTheme.B(theme.Border), Background = ModernTheme.B(theme.Card),
                Child = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = contentHost }
            };
            Grid.SetRow(contentCard, 1);
            root.Children.Add(contentCard);

            var footer = new DockPanel();
            skipButton.Content = "跳过";
            skipButton.Click += delegate { Close(); };
            StyleButton(skipButton, false);
            DockPanel.SetDock(skipButton, Dock.Left);
            footer.Children.Add(skipButton);
            nextButton.Click += delegate { NextStep(); };
            StyleButton(nextButton, true);
            DockPanel.SetDock(nextButton, Dock.Right);
            footer.Children.Add(nextButton);
            previousButton.Content = "上一步";
            previousButton.Click += delegate { if (step > 0) { step--; RebuildStep(); } };
            StyleButton(previousButton, false);
            previousButton.Margin = new Thickness(0, 0, 8, 0);
            DockPanel.SetDock(previousButton, Dock.Right);
            footer.Children.Add(previousButton);
            Grid.SetRow(footer, 2);
            root.Children.Add(footer);
            return root;
        }

        void StyleButton(Button button, bool primary)
        {
            ModernTheme theme = ModernTheme.Current();
            button.Padding = new Thickness(15, 7, 15, 7);
            button.MinWidth = 76;
            button.FontFamily = ModernTheme.UiFont;
            button.FontSize = 12;
            button.Cursor = Cursors.Hand;
            button.Background = ModernTheme.B(primary ? theme.Brand : theme.CardSubtle);
            button.Foreground = primary ? Brushes.White : ModernTheme.B(theme.TextPrimary);
            button.BorderBrush = ModernTheme.B(primary ? theme.Brand : theme.Border);
            button.BorderThickness = new Thickness(1);
        }

        string StepName(int index)
        {
            switch (index)
            {
                case 0: return "① 唤出暗盒";
                case 1: return "② OCR 分词";
                case 2: return "③ 浮动便利贴";
                default: return "④ 跨设备配对";
            }
        }

        void RebuildStep()
        {
            ModernTheme theme = ModernTheme.Current();
            for (int i = 0; i < stepBar.Children.Count; i++)
            {
                Border pill = stepBar.Children[i] as Border;
                if (pill == null) continue;
                pill.Background = ModernTheme.B(i == step ? theme.Brand : theme.CardSubtle);
                TextBlock label = pill.Child as TextBlock;
                if (label != null) label.Foreground = i == step ? Brushes.White : ModernTheme.B(theme.TextSecondary);
            }
            contentHost.Children.Clear();
            switch (step)
            {
                case 0: contentHost.Children.Add(BuildTriggerStep(theme)); break;
                case 1: contentHost.Children.Add(BuildOcrStep(theme)); break;
                case 2: contentHost.Children.Add(BuildStickyStep(theme)); break;
                default: contentHost.Children.Add(BuildPairingStep(theme)); break;
            }
            previousButton.IsEnabled = step > 0;
            nextButton.Content = step == 3 ? "完成" : "下一步";
            skipButton.Content = step == 3 ? "稍后设置" : "跳过";
        }

        void NextStep()
        {
            if (step < 3) { step++; RebuildStep(); }
            else Close();
        }

        UIElement BuildTriggerStep(ModernTheme theme)
        {
            var root = new StackPanel();
            stepTitle.Text = "唤出暗盒 & 一键快门";
            stepHint.Text = "鼠标移到屏幕顶边正中稍停，或从侧边拉下触发条。";
            AddStepHeading(root, theme, stepTitle.Text, stepHint.Text);
            var pad = new Grid { Height = 210, Margin = new Thickness(0, 8, 0, 10), Background = ModernTheme.B(theme.CardSubtle) };
            var top = new Border { Width = 190, Height = 17, Background = ModernTheme.B(theme.Brand), CornerRadius = new CornerRadius(9), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 18, 0, 0) };
            top.Child = new TextBlock { Text = "顶边正中 · 停留 160ms", FontSize = 10, Foreground = Brushes.White, TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            pad.Children.Add(top);
            shutterPreview = new Border { Width = 230, Height = 108, BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(15), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Background = ModernTheme.B(theme.Card) };
            shutterPreview.Child = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, Children = { new TextBlock { Text = "📸  拍立得暗盒", FontSize = 17, FontWeight = FontWeights.SemiBold, TextAlignment = TextAlignment.Center }, new TextBlock { Text = "亮起快门，卡片从镜头显影", FontSize = 11, Foreground = ModernTheme.B(theme.TextSecondary), Margin = new Thickness(0, 7, 0, 0), TextAlignment = TextAlignment.Center } } };
            pad.Children.Add(shutterPreview);
            var side = new Border { Width = 18, Height = 106, Background = ModernTheme.B(WpfColor.FromArgb(0x55, theme.Brand.R, theme.Brand.G, theme.Brand.B)), BorderBrush = ModernTheme.B(theme.Brand), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(9), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(18, 0, 0, 0) };
            side.Child = new TextBlock { Text = "↕", FontSize = 14, Foreground = ModernTheme.B(theme.Brand), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            pad.Children.Add(side);
            root.Children.Add(pad);
            var action = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
            Button demo = theme.PrimaryButton("试拍示例快门", PlayShutter, 34);
            demo.Margin = new Thickness(0, 0, 10, 0);
            action.Children.Add(demo);
            action.Children.Add(shutterStatus);
            root.Children.Add(action);
            var startup = new CheckBox { Content = "开机自动启动 PolaClip", IsChecked = Settings.OpensAtLogin, Margin = new Thickness(0, 15, 0, 0), FontSize = 12.2, Foreground = ModernTheme.B(theme.TextPrimary) };
            startup.Checked += delegate { SetStartup(true); };
            startup.Unchecked += delegate { SetStartup(false); };
            root.Children.Add(startup);
            return root;
        }

        void AddStepHeading(StackPanel root, ModernTheme theme, string title, string hint)
        {
            root.Children.Add(new TextBlock { Text = title, FontSize = 19, FontWeight = FontWeights.SemiBold, Foreground = ModernTheme.B(theme.TextPrimary) });
            root.Children.Add(new TextBlock { Text = hint, FontSize = 12, Foreground = ModernTheme.B(theme.TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 5, 0, 3) });
        }

        void SetStartup(bool value)
        {
            try { Settings.OpensAtLogin = value; } catch (Exception) { }
        }

        void PlayShutter()
        {
            if (shutterAnimating) return;
            shutterAnimating = true;
            shutterStatus.Text = "快门拍照动效播放中…";
            shutterStatus.Foreground = ModernTheme.B(ModernTheme.Current().Brand);
            if (shutterPreview != null)
            {
                shutterPreview.Opacity = 0.72;
                var transform = new ScaleTransform(1, 1);
                shutterPreview.RenderTransform = transform;
                shutterPreview.RenderTransformOrigin = new Point(0.5, 0.5);
                var scale = new DoubleAnimation(1, 1.08, TimeSpan.FromMilliseconds(160));
                scale.AutoReverse = true;
                transform.BeginAnimation(ScaleTransform.ScaleXProperty, scale);
                transform.BeginAnimation(ScaleTransform.ScaleYProperty, scale);
            }
            shutterTimer.Start();
        }

        void TickShutter()
        {
            shutterTimer.Stop();
            shutterAnimating = false;
            shutterStatus.Text = "示例完成 · 没有写入真实历史";
            shutterStatus.Foreground = ModernTheme.B(WpfColor.FromRgb(0x22, 0xA6, 0x6F));
            if (shutterPreview != null) shutterPreview.Opacity = 1;
        }

        UIElement BuildOcrStep(ModernTheme theme)
        {
            var root = new StackPanel();
            AddStepHeading(root, theme, "图片原位 OCR 框选 + 分词大爆炸", "拖动框选下面的卡片文字，程序会调用真实 TextTokenizer，把选区拆成可交互词块。示例不会进入真实剪贴板历史。 ");
            var card = new Border { Height = 230, HorizontalAlignment = HorizontalAlignment.Stretch, Background = ModernTheme.B(theme.CardSubtle), BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Padding = new Thickness(12) };
            ocrCanvas = new Canvas { Width = 516.8, Height = 197.8, Background = Brushes.Transparent };
            Image cardImage = new Image { Source = MakePolaroidImage(), Stretch = Stretch.Fill };
            ocrCanvas.Children.Add(cardImage);
            IList<GuideOcrRegion> regions = GuideSampleData.Regions();
            ocrRegions.Clear();
            for (int i = 0; i < regions.Count; i++)
            {
                GuideRect r = regions[i].Bounds;
                var box = new Border { BorderBrush = ModernTheme.B(theme.Brand), BorderThickness = new Thickness(1), Background = ModernTheme.B(WpfColor.FromArgb(0x16, theme.Brand.R, theme.Brand.G, theme.Brand.B)), IsHitTestVisible = false };
                Canvas.SetLeft(box, r.X * 0.92);
                Canvas.SetTop(box, r.Y * 0.92);
                box.Width = r.Width * 0.92;
                box.Height = r.Height * 0.92;
                ocrCanvas.Children.Add(box);
                ocrRegions.Add(box);
            }
            ocrCanvas.MouseLeftButtonDown += OcrMouseDown;
            ocrCanvas.MouseMove += OcrMouseMove;
            ocrCanvas.MouseLeftButtonUp += OcrMouseUp;
            card.Child = ocrCanvas;
            root.Children.Add(card);
            var ocrActions = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 5) };
            ocrActions.Children.Add(theme.SecondaryButton("看演示", DemoOcr, 30));
            Button copy = theme.PrimaryButton("复制选中词", CopyOcrWords, 30);
            copy.Margin = new Thickness(8, 0, 0, 0);
            ocrActions.Children.Add(copy);
            root.Children.Add(ocrActions);
            ocrCompletion.Text = "";
            ocrCompletion.FontSize = 11.5;
            ocrCompletion.Foreground = ModernTheme.B(WpfColor.FromRgb(0x22, 0xA0, 0x62));
            root.Children.Add(ocrCompletion);
            var tokenHost = new WrapPanel { Margin = new Thickness(0, 4, 0, 0) };
            tokenHost.Name = "GuideTokenHost";
            root.Children.Add(tokenHost);
            RenderOcrTokens(tokenHost, theme, "拖选上方区域后，这里会出现词块");
            return root;
        }

        BitmapSource MakePolaroidImage()
        {
            using (var bitmap = new DrawingBitmap(560, 215, DrawingPixelFormat.Format32bppPArgb))
            using (DrawingGraphics graphics = DrawingGraphics.FromImage(bitmap))
            using (DrawingFont title = new DrawingFont("Microsoft YaHei", 16, DrawingFontStyle.Bold))
            using (DrawingFont body = new DrawingFont("Microsoft YaHei", 13, DrawingFontStyle.Regular))
            using (DrawingFont mono = new DrawingFont("Consolas", 12, DrawingFontStyle.Regular))
            {
                graphics.SmoothingMode = DrawingSmoothingMode.AntiAlias;
                graphics.Clear(DrawingColor.FromArgb(248, 245, 239));
                graphics.FillRectangle(DrawingBrushes.White, 12, 12, 536, 191);
                graphics.DrawRectangle(DrawingPens.LightGray, 12, 12, 536, 191);
                using (var accentBrush = new System.Drawing.SolidBrush(DrawingColor.FromArgb(255, 90, 54)))
                    graphics.FillRectangle(accentBrush, 28, 29, 6, 146);
                graphics.DrawString("原位 OCR 框选 · PolaClip", title, DrawingBrushes.Black, 50, 35);
                graphics.DrawString("验证代码 849201", body, DrawingBrushes.DimGray, 50, 91);
                graphics.DrawString("2026-11-30  polaclip.app/guide", mono, DrawingBrushes.SlateGray, 50, 137);
                graphics.DrawString("把需要的文字框出来，再把词块拖成一行。", body, DrawingBrushes.Gray, 50, 169);
                using (var stream = new MemoryStream())
                {
                    bitmap.Save(stream, DrawingImageFormat.Png);
                    stream.Position = 0;
                    var image = new BitmapImage();
                    image.BeginInit();
                    image.CacheOption = BitmapCacheOption.OnLoad;
                    image.StreamSource = stream;
                    image.EndInit();
                    image.Freeze();
                    return image;
                }
            }
        }

        void OcrMouseDown(object sender, MouseButtonEventArgs e)
        {
            ocrDragStart = e.GetPosition(ocrCanvas);
            ocrDragging = true;
            ocrCanvas.CaptureMouse();
        }

        void OcrMouseMove(object sender, MouseEventArgs e)
        {
            if (ocrDragging && e.LeftButton == MouseButtonState.Pressed) PaintOcrSelection(ocrDragStart, e.GetPosition(ocrCanvas));
        }

        void OcrMouseUp(object sender, MouseButtonEventArgs e)
        {
            if (!ocrDragging) return;
            ocrDragging = false;
            ocrCanvas.ReleaseMouseCapture();
            PaintOcrSelection(ocrDragStart, e.GetPosition(ocrCanvas));
        }

        void PaintOcrSelection(Point a, Point b)
        {
            GuideRect selection = new GuideRect(Math.Min(a.X, b.X) / 0.92, Math.Min(a.Y, b.Y) / 0.92, Math.Abs(a.X - b.X) / 0.92, Math.Abs(a.Y - b.Y) / 0.92);
            selectedOcrRegions.Clear();
            IList<GuideOcrRegion> regions = GuideSampleData.Regions();
            IList<int> found = GuideSampleData.FindIntersecting(regions, selection);
            for (int i = 0; i < found.Count; i++) selectedOcrRegions.Add(found[i]);
            for (int i = 0; i < ocrRegions.Count; i++)
            {
                bool selected = selectedOcrRegions.Contains(i);
                ocrRegions[i].Background = ModernTheme.B(selected ? WpfColor.FromArgb(0x6C, 0xFF, 0x5A, 0x36) : WpfColor.FromArgb(0x16, ModernTheme.Current().Brand.R, ModernTheme.Current().Brand.G, ModernTheme.Current().Brand.B));
                ocrRegions[i].BorderThickness = new Thickness(selected ? 2 : 1);
            }
            RefreshOcrTokens();
        }

        void DemoOcr()
        {
            selectedOcrRegions.Clear();
            selectedOcrRegions.Add(0);
            selectedOcrRegions.Add(1);
            if (ocrRegions.Count > 0) ocrRegions[0].Background = ModernTheme.B(WpfColor.FromArgb(0x6C, 0xFF, 0x5A, 0x36));
            if (ocrRegions.Count > 1) ocrRegions[1].Background = ModernTheme.B(WpfColor.FromArgb(0x6C, 0xFF, 0x5A, 0x36));
            RefreshOcrTokens();
        }

        void RefreshOcrTokens()
        {
            WrapPanel host = FindTokenHost(contentHost);
            if (host == null) return;
            RenderOcrTokens(host, ModernTheme.Current(), GuideSampleData.JoinSelected(GuideSampleData.Regions(), selectedOcrRegions.OrderBy(x => x).ToList()));
        }

        WrapPanel FindTokenHost(DependencyObject root)
        {
            if (root == null) return null;
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
            {
                DependencyObject child = VisualTreeHelper.GetChild(root, i);
                WrapPanel panel = child as WrapPanel;
                if (panel != null && panel.Name == "GuideTokenHost") return panel;
                WrapPanel nested = FindTokenHost(child);
                if (nested != null) return nested;
            }
            return null;
        }

        void RenderOcrTokens(WrapPanel host, ModernTheme theme, string selectedText)
        {
            host.Children.Clear();
            ocrTokens.Clear();
            ocrChips.Clear();
            selectedOcrTokens.Clear();
            IList<string> tokens = TextTokenizer.Tokenize(selectedText, false);
            for (int i = 0; i < tokens.Count; i++) ocrTokens.Add(tokens[i]);
            if (ocrTokens.Count == 0)
            {
                host.Children.Add(new TextBlock { Text = selectedText.Length == 0 ? "拖选上方区域后，这里会出现词块" : selectedText, FontSize = 11.5, Foreground = ModernTheme.B(theme.TextSecondary) });
                return;
            }
            for (int i = 0; i < ocrTokens.Count; i++)
            {
                int index = i;
                var chip = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(8, 5, 8, 5), Margin = new Thickness(0, 0, 5, 5), Background = ModernTheme.B(theme.CardSubtle), BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1), Cursor = Cursors.Hand, Child = new TextBlock { Text = ocrTokens[i], FontSize = 11.5, Foreground = ModernTheme.B(theme.TextPrimary) } };
                chip.MouseLeftButtonDown += delegate { ocrTokenDragStart = index; ocrTokenDragEnd = index; SelectOcrTokenRange(); chip.CaptureMouse(); };
                chip.MouseEnter += delegate { if (ocrTokenDragStart >= 0) { ocrTokenDragEnd = index; SelectOcrTokenRange(); } };
                chip.MouseLeftButtonUp += delegate { if (chip.IsMouseCaptured) chip.ReleaseMouseCapture(); ocrTokenDragStart = -1; };
                host.Children.Add(chip);
                ocrChips.Add(chip);
            }
        }

        void SelectOcrTokenRange()
        {
            selectedOcrTokens.Clear();
            if (ocrTokenDragStart < 0 || ocrTokenDragEnd < 0) return;
            int first = Math.Min(ocrTokenDragStart, ocrTokenDragEnd);
            int last = Math.Max(ocrTokenDragStart, ocrTokenDragEnd);
            for (int i = first; i <= last; i++) selectedOcrTokens.Add(i);
            for (int i = 0; i < ocrChips.Count; i++)
            {
                bool selected = selectedOcrTokens.Contains(i);
                ocrChips[i].Background = ModernTheme.B(selected ? WpfColor.FromArgb(0x66, ModernTheme.Current().Brand.R, ModernTheme.Current().Brand.G, ModernTheme.Current().Brand.B) : ModernTheme.Current().CardSubtle);
            }
        }

        void CopyOcrWords()
        {
            string text = TextTokenizer.SmartJoin(selectedOcrTokens.OrderBy(x => x).Select(x => ocrTokens[x]).ToList());
            if (string.IsNullOrEmpty(text)) text = GuideSampleData.JoinSelected(GuideSampleData.Regions(), selectedOcrRegions.OrderBy(x => x).ToList());
            if (string.IsNullOrEmpty(text)) return;
            try
            {
                ClipboardWatcher.IgnoreNext();
                if (!SecureClipboard.WriteText(text, true, 0)) return;
            }
            catch (Exception) { return; }
            ocrCompletion.Text = "已复制选中词 ✓  " + text;
        }

        UIElement BuildStickyStep(ModernTheme theme)
        {
            var root = new StackPanel();
            AddStepHeading(root, theme, "📌 浮动便利贴", "逐行模式下，点一行就复制并立即焚毁。整段与分词模式可随时切换。 ");
            if (stickyState == null) stickyState = new GuideStickyDemoState(new[] { "会议入口 https://polaclip.app/meet", "验证代码 849201", "2026-11-30 09:30" });
            var modeBar = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 8) };
            modeBar.Children.Add(BuildModeButton("逐行", GuideStickyMode.Lines, theme));
            modeBar.Children.Add(BuildModeButton("整段", GuideStickyMode.Whole, theme));
            modeBar.Children.Add(BuildModeButton("分词", GuideStickyMode.Explode, theme));
            root.Children.Add(modeBar);
            if (stickyState.Mode == GuideStickyMode.Lines)
            {
                var rows = new StackPanel { Name = "GuideStickyRows" };
                for (int i = 0; i < stickyState.Lines.Count; i++)
                {
                    int index = i;
                    var row = new Border { Padding = new Thickness(10, 8, 10, 8), Margin = new Thickness(0, 0, 0, 5), CornerRadius = new CornerRadius(8), Background = ModernTheme.B(theme.CardSubtle), BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1), Cursor = Cursors.Hand };
                    row.Child = new TextBlock { Text = stickyState.IsBurned(i) ? "已焚毁 · " + stickyState.Lines[i] : stickyState.Lines[i], TextDecorations = stickyState.IsBurned(i) ? TextDecorations.Strikethrough : null, Foreground = ModernTheme.B(stickyState.IsBurned(i) ? theme.TextMuted : theme.TextPrimary), FontSize = 12.2 };
                    row.MouseLeftButtonUp += delegate
                    {
                        if (stickyState.CopyLine(index))
                        {
                            CopyGuideText(stickyState.Lines[index]);
                            RebuildStep();
                        }
                    };
                    rows.Children.Add(row);
                }
                root.Children.Add(rows);
            }
            else if (stickyState.Mode == GuideStickyMode.Whole)
            {
                string whole = string.Join("\n", stickyState.Lines.ToArray());
                var wholeRow = new Border { Padding = new Thickness(10), CornerRadius = new CornerRadius(8), Background = ModernTheme.B(theme.CardSubtle), BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1), Cursor = Cursors.Hand, Child = new TextBlock { Text = whole, TextWrapping = TextWrapping.Wrap, Foreground = ModernTheme.B(theme.TextPrimary), FontSize = 12.2 } };
                wholeRow.MouseLeftButtonUp += delegate { CopyGuideText(whole); };
                root.Children.Add(wholeRow);
            }
            else
            {
                var chips = new WrapPanel();
                IList<string> tokens = TextTokenizer.Tokenize(string.Join("\n", stickyState.Lines.ToArray()), false);
                for (int i = 0; i < tokens.Count; i++)
                {
                    string token = tokens[i];
                    var chip = new Border { Padding = new Thickness(8, 5, 8, 5), Margin = new Thickness(0, 0, 5, 5), CornerRadius = new CornerRadius(8), Background = ModernTheme.B(theme.CardSubtle), BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1), Cursor = Cursors.Hand, Child = new TextBlock { Text = token, FontSize = 11.5, Foreground = ModernTheme.B(theme.TextPrimary) } };
                    chip.MouseLeftButtonUp += delegate { CopyGuideText(token); };
                    chips.Children.Add(chip);
                }
                root.Children.Add(chips);
            }
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
            actions.Children.Add(theme.SecondaryButton("重置示例", delegate { stickyState.Reset(); RebuildStep(); }, 30));
            var real = theme.PrimaryButton("弹出一张真实悬浮便利贴试玩", ShowRealStickyNote, 30);
            real.Margin = new Thickness(8, 0, 0, 0);
            actions.Children.Add(real);
            root.Children.Add(actions);
            root.Children.Add(new TextBlock { Text = "示例内容只在本窗口内运行，真实便利贴不会写入暗盒历史。", FontSize = 11, Foreground = ModernTheme.B(theme.TextMuted), Margin = new Thickness(0, 10, 0, 0) });
            return root;
        }

        void CopyGuideText(string text)
        {
            try
            {
                ClipboardWatcher.IgnoreNext();
                SecureClipboard.WriteText(text, true, 0);
            }
            catch (Exception) { }
        }

        Border BuildModeButton(string label, GuideStickyMode mode, ModernTheme theme)
        {
            var button = new Border { CornerRadius = new CornerRadius(7), Padding = new Thickness(12, 6, 12, 6), Margin = new Thickness(0, 0, 6, 0), Cursor = Cursors.Hand, Background = ModernTheme.B(stickyState.Mode == mode ? theme.Brand : theme.CardSubtle), BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1), Child = new TextBlock { Text = label, Foreground = stickyState.Mode == mode ? Brushes.White : ModernTheme.B(theme.TextSecondary), FontSize = 11.5 } };
            button.MouseLeftButtonUp += delegate { stickyState.SetMode(mode); RebuildStep(); };
            return button;
        }

        void ShowRealStickyNote()
        {
            var work = Forms.Screen.PrimaryScreen.WorkingArea;
            var item = new ClipItem { Kind = ClipKind.Text, Text = "引导便利贴示例\n验证代码 849201\n2026-11-30", Secret = true };
            var note = new FloatingStickyNoteWindow(item, ModernTheme.SystemIsDark(), work.Height, work.Width, null);
            note.Left = Math.Max(work.Left, work.Right - 390);
            note.Top = Math.Max(work.Top, work.Top + 120);
            note.Show();
        }

        UIElement BuildPairingStep(ModernTheme theme)
        {
            var root = new StackPanel();
            AddStepHeading(root, theme, "跨设备配对", "通过 Protocol v3 建立端到端加密同步组，配对时在两台设备上核对一次性校验码。 ");
            var panel = new Border { Margin = new Thickness(0, 16, 0, 14), Padding = new Thickness(18), CornerRadius = new CornerRadius(12), Background = ModernTheme.B(theme.CardSubtle), BorderBrush = ModernTheme.B(theme.Border), BorderThickness = new Thickness(1) };
            panel.Child = new StackPanel
            {
                Children =
                {
                    new TextBlock { Text = "E2EE", FontFamily = ModernTheme.MonoFont, FontSize = 28, FontWeight = FontWeights.Bold, Foreground = ModernTheme.B(theme.Brand) },
                    new TextBlock { Text = "剪贴内容在设备之间端到端加密，中继只负责转发密文。", FontSize = 13, Foreground = ModernTheme.B(theme.TextPrimary), Margin = new Thickness(0, 8, 0, 0), TextWrapping = TextWrapping.Wrap },
                    new TextBlock { Text = "打开设置后选择「跨设备同步」，可以创建同步组、输入短码或粘贴完整配对链接。", FontSize = 11.5, Foreground = ModernTheme.B(theme.TextSecondary), Margin = new Thickness(0, 7, 0, 0), TextWrapping = TextWrapping.Wrap }
                }
            };
            root.Children.Add(panel);
            root.Children.Add(theme.PrimaryButton("打开跨设备同步 / 配对", delegate { controller.ShowSettings(2); }, 34));
            return root;
        }
    }
}
