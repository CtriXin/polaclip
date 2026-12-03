using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace PolaClip
{
    /// 1:1 Windows counterpart of macOS ImageOCROverlayWindow.swift:
    /// Instant non-blocking dark-theater OCR overlay with live async recognition, yellow/orange rounded
    /// line-block highlights, click-to-toggle + visible dashed orange marquee drag-selection, 全选/清空,
    /// 分词炸开, 复制选区, and built-in Windows SAPI system TTS read-aloud.
    sealed class ImageOcrOverlayWindow : Window
    {
        static ImageOcrOverlayWindow current;

        readonly Action<string> onExplode;
        readonly Action<string> onCopy;
        readonly Action<string> onToast;
        readonly ModernTheme theme;

        readonly Grid theater = new Grid { Background = ModernTheme.B(Color.FromArgb(0xE6, 0x0B, 0x0C, 0x10)), ClipToBounds = true };
        readonly Image imageControl = new Image { Stretch = Stretch.Uniform, IsHitTestVisible = false };
        readonly Canvas overlayCanvas = new Canvas { Background = Brushes.Transparent, ClipToBounds = true };
        readonly Rectangle marqueeRect = new Rectangle
        {
            Fill = ModernTheme.B(Color.FromArgb(0x22, 0xFF, 0x6A, 0x2B)),
            Stroke = ModernTheme.B(Color.FromRgb(0xFF, 0x6A, 0x2B)),
            StrokeThickness = 1.5,
            StrokeDashArray = new DoubleCollection(new double[] { 5, 3 }),
            Visibility = Visibility.Collapsed,
            IsHitTestVisible = false
        };
        readonly TextBlock headerHint = new TextBlock();
        readonly TextBlock centerOverlayMsg = new TextBlock();
        readonly Button speakBtn;

        readonly List<OcrRegion> regions = new List<OcrRegion>();
        readonly List<Border> regionBoxes = new List<Border>();
        readonly HashSet<int> selected = new HashSet<int>();

        BitmapImage bitmap;
        Rect imageRect;
        Point dragStart;
        bool dragging;
        bool isLoading;
        bool isSpeaking;
        object sapiVoice;

        public static void Present(byte[] png, Action<string> onExplode, Action<string> onCopy, Action<string> onToast)
        {
            if (png == null || png.Length == 0) return;
            if (current != null)
            {
                try { current.Close(); } catch (Exception) { }
                current = null;
            }
            var win = new ImageOcrOverlayWindow(png, null, onExplode, onCopy, onToast, true);
            current = win;
            win.Closed += delegate { if (current == win) current = null; };
            win.Show();
            win.Activate();

            ThreadPool.QueueUserWorkItem(delegate
            {
                try
                {
                    IList<OcrRegion> found = WindowsOcr.RecognizeRegions(png);
                    win.Dispatcher.BeginInvoke(new Action(delegate
                    {
                        if (!win.IsLoaded) return;
                        win.SetRegions(found, found == null || found.Count == 0 ? "未在图片中识别到文字" : null);
                    }));
                }
                catch (Exception ex)
                {
                    win.Dispatcher.BeginInvoke(new Action(delegate
                    {
                        if (!win.IsLoaded) return;
                        win.SetRegions(null, "无法识别这张图片中的文字：" + ex.Message);
                    }));
                }
            });
        }

        public ImageOcrOverlayWindow(byte[] png, IList<OcrRegion> initialRegions, Action<string> onExplode, Action<string> onCopy)
            : this(png, initialRegions, onExplode, onCopy, null, false)
        {
        }

        ImageOcrOverlayWindow(byte[] png, IList<OcrRegion> initialRegions, Action<string> onExplode, Action<string> onCopy, Action<string> onToast, bool asyncLoad)
        {
            this.onExplode = onExplode;
            this.onCopy = onCopy;
            this.onToast = onToast;
            theme = ModernTheme.Current();
            isLoading = asyncLoad;

            Title = "框选文字";
            Width = 780;
            Height = 640;
            MinWidth = 580;
            MinHeight = 460;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ResizeMode = ResizeMode.CanResize;
            ShowInTaskbar = false;
            Topmost = true;

            LoadBitmap(png);

            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            // ---- Header bar (matches macOS ImageOCROverlayView top bar) ----
            var header = new DockPanel { Margin = new Thickness(16, 11, 14, 11), Background = Brushes.Transparent };
            header.MouseLeftButtonDown += delegate { try { DragMove(); } catch (InvalidOperationException) { } };

            var closeBtn = new Border
            {
                Width = 26, Height = 26, CornerRadius = new CornerRadius(13),
                Background = ModernTheme.B(theme.CardSubtle),
                Cursor = Cursors.Hand,
                Margin = new Thickness(8, 0, 0, 0),
                ToolTip = "关闭 (Esc)",
                Child = new TextBlock
                {
                    Text = "×",
                    FontSize = 15,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ModernTheme.B(theme.TextSecondary),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };
            closeBtn.MouseLeftButtonUp += delegate { Close(); };
            DockPanel.SetDock(closeBtn, Dock.Right);
            header.Children.Add(closeBtn);

            var clearBtn = theme.SecondaryButton("清空", delegate
            {
                selected.Clear();
                RefreshSelectionVisuals();
            }, 28);
            clearBtn.Margin = new Thickness(6, 0, 0, 0);
            DockPanel.SetDock(clearBtn, Dock.Right);
            header.Children.Add(clearBtn);

            var selectAllBtn = theme.SecondaryButton("全选", delegate
            {
                selected.Clear();
                for (int i = 0; i < regions.Count; i++) selected.Add(i);
                RefreshSelectionVisuals();
            }, 28);
            selectAllBtn.Margin = new Thickness(8, 0, 0, 0);
            DockPanel.SetDock(selectAllBtn, Dock.Right);
            header.Children.Add(selectAllBtn);

            var headerLeft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            headerLeft.Children.Add(new System.Windows.Shapes.Path
            {
                Data = Geometry.Parse("M1,4 L1,1 L4,1 M10,1 L13,1 L13,4 M13,10 L13,13 L10,13 M4,13 L1,13 L1,10 M4,5.5 L10,5.5 M4,8.5 L8.5,8.5"),
                Stroke = ModernTheme.B(theme.Brand),
                StrokeThickness = 1.4,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                Width = 14, Height = 14,
                Stretch = Stretch.Uniform,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 8, 0)
            });
            headerHint.FontFamily = ModernTheme.UiFont;
            headerHint.FontSize = 12.2;
            headerHint.FontWeight = FontWeights.Medium;
            headerHint.Foreground = ModernTheme.B(theme.TextSecondary);
            headerHint.VerticalAlignment = VerticalAlignment.Center;
            headerHint.TextTrimming = TextTrimming.CharacterEllipsis;
            headerLeft.Children.Add(headerHint);
            header.Children.Add(headerLeft);
            Grid.SetRow(header, 0);
            root.Children.Add(header);

            var divTop = new Border { Height = 0.75, Background = ModernTheme.B(theme.Border) };
            Grid.SetRow(divTop, 1);
            root.Children.Add(divTop);

            // ---- Dark theater image + interactive OCR highlight boxes ----
            RenderOptions.SetBitmapScalingMode(imageControl, BitmapScalingMode.HighQuality);
            if (bitmap != null) imageControl.Source = bitmap;
            theater.Children.Add(imageControl);

            overlayCanvas.Children.Add(marqueeRect);
            overlayCanvas.MouseLeftButtonDown += OnCanvasMouseDown;
            overlayCanvas.MouseMove += OnCanvasMouseMove;
            overlayCanvas.MouseLeftButtonUp += OnCanvasMouseUp;
            theater.Children.Add(overlayCanvas);

            centerOverlayMsg.FontFamily = ModernTheme.UiFont;
            centerOverlayMsg.FontSize = 13;
            centerOverlayMsg.FontWeight = FontWeights.Medium;
            centerOverlayMsg.Foreground = Brushes.White;
            centerOverlayMsg.HorizontalAlignment = HorizontalAlignment.Center;
            centerOverlayMsg.VerticalAlignment = VerticalAlignment.Center;
            centerOverlayMsg.IsHitTestVisible = false;
            var msgPill = new Border
            {
                CornerRadius = new CornerRadius(14),
                Background = ModernTheme.B(Color.FromArgb(0xC8, 0x12, 0x14, 0x1A)),
                Padding = new Thickness(14, 7, 14, 7),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                IsHitTestVisible = false,
                Child = centerOverlayMsg
            };
            msgPill.Tag = "msg";
            theater.Children.Add(msgPill);
            theater.SizeChanged += delegate { LayoutBoxes(); };

            var theaterFrame = new Border
            {
                Margin = new Thickness(12),
                CornerRadius = new CornerRadius(10),
                ClipToBounds = true,
                Child = theater
            };
            Grid.SetRow(theaterFrame, 2);
            root.Children.Add(theaterFrame);

            var divBot = new Border { Height = 0.75, Background = ModernTheme.B(theme.Border) };
            Grid.SetRow(divBot, 3);
            root.Children.Add(divBot);

            // ---- Bottom action bar (exact 1:1 macOS order: 分词炸开 / 复制选区 / 系统朗读) ----
            var footer = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(16, 12, 16, 14) };

            var explodeBtn = theme.PrimaryButton("💥 分词炸开", delegate
            {
                string text = SelectedText();
                if (string.IsNullOrEmpty(text))
                {
                    if (onToast != null) onToast("请先点选或框选文字区域");
                    return;
                }
                if (onExplode != null) onExplode(text);
                Close();
            }, 32);
            footer.Children.Add(explodeBtn);

            var copyBtn = theme.SecondaryButton("📋 复制选区", delegate
            {
                string text = SelectedText();
                if (string.IsNullOrEmpty(text))
                {
                    if (onToast != null) onToast("请先点选或框选文字区域");
                    return;
                }
                if (onCopy != null) onCopy(text);
            }, 32);
            copyBtn.Margin = new Thickness(8, 0, 0, 0);
            footer.Children.Add(copyBtn);

            speakBtn = theme.SecondaryButton("🔊 系统朗读", ToggleSpeak, 32);
            speakBtn.Margin = new Thickness(8, 0, 0, 0);
            footer.Children.Add(speakBtn);

            Grid.SetRow(footer, 4);
            root.Children.Add(footer);

            var shell = new Border
            {
                Margin = new Thickness(14),
                CornerRadius = new CornerRadius(16),
                Background = ModernTheme.B(theme.Canvas),
                BorderBrush = ModernTheme.B(theme.Border),
                BorderThickness = new Thickness(1),
                Effect = new DropShadowEffect { Color = Colors.Black, BlurRadius = 24, ShadowDepth = 6, Direction = 270, Opacity = theme.Dark ? 0.55 : 0.22 },
                Child = root
            };
            Content = shell;

            PreviewKeyDown += (s, e) =>
            {
                if (e.Key == Key.Escape)
                {
                    e.Handled = true;
                    Close();
                }
                else if (e.Key == Key.A && (Keyboard.Modifiers & ModifierKeys.Control) != 0)
                {
                    e.Handled = true;
                    selected.Clear();
                    for (int i = 0; i < regions.Count; i++) selected.Add(i);
                    RefreshSelectionVisuals();
                }
                else if (e.Key == Key.C && (Keyboard.Modifiers & ModifierKeys.Control) != 0)
                {
                    string txt = SelectedText();
                    if (!string.IsNullOrEmpty(txt) && onCopy != null)
                    {
                        e.Handled = true;
                        onCopy(txt);
                    }
                }
            };
            SourceInitialized += delegate { Native.ExcludeFromCapture(new WindowInteropHelper(this).Handle); };
            Closed += delegate { StopSpeaking(); };

            if (asyncLoad)
            {
                SetCenterMessage("正在离线识别中…");
                UpdateHeaderHint();
            }
            else
            {
                SetRegions(initialRegions, (initialRegions == null || initialRegions.Count == 0) ? "未在图片中识别到文字" : null);
            }
        }

        void LoadBitmap(byte[] png)
        {
            if (png == null || png.Length == 0) return;
            try
            {
                var bi = new BitmapImage();
                using (var ms = new MemoryStream(png))
                {
                    bi.BeginInit();
                    bi.CacheOption = BitmapCacheOption.OnLoad;
                    bi.StreamSource = ms;
                    bi.EndInit();
                    bi.Freeze();
                }
                bitmap = bi;
            }
            catch (Exception)
            {
                bitmap = null;
            }
        }

        void SetCenterMessage(string text)
        {
            foreach (UIElement el in theater.Children)
            {
                var b = el as Border;
                if (b != null && Equals(b.Tag, "msg"))
                {
                    centerOverlayMsg.Text = text ?? "";
                    b.Visibility = string.IsNullOrEmpty(text) ? Visibility.Collapsed : Visibility.Visible;
                }
            }
        }

        public void SetRegions(IList<OcrRegion> found, string errorMsg)
        {
            isLoading = false;
            regions.Clear();
            selected.Clear();
            foreach (var box in regionBoxes) overlayCanvas.Children.Remove(box);
            regionBoxes.Clear();

            if (found != null) regions.AddRange(found);
            SetCenterMessage(errorMsg);

            for (int i = 0; i < regions.Count; i++)
            {
                var box = new Border
                {
                    CornerRadius = new CornerRadius(3),
                    BorderBrush = ModernTheme.B(Color.FromArgb(0xDC, 0xF5, 0xC4, 0x00)),
                    BorderThickness = new Thickness(1),
                    Background = ModernTheme.B(Color.FromArgb(0x24, 0xF5, 0xC4, 0x00)),
                    IsHitTestVisible = false
                };
                // Insert underneath marqueeRect so drag box always renders on top
                int insertIdx = Math.Max(0, overlayCanvas.Children.Count - 1);
                overlayCanvas.Children.Insert(insertIdx, box);
                regionBoxes.Add(box);
            }
            LayoutBoxes();
            RefreshSelectionVisuals();
        }

        void LayoutBoxes()
        {
            double cw = theater.ActualWidth;
            double ch = theater.ActualHeight;
            if (cw <= 1 || ch <= 1 || bitmap == null || bitmap.PixelWidth <= 0 || bitmap.PixelHeight <= 0)
            {
                imageRect = Rect.Empty;
                return;
            }
            double sc = Math.Min(cw / bitmap.PixelWidth, ch / bitmap.PixelHeight);
            double drawW = bitmap.PixelWidth * sc;
            double drawH = bitmap.PixelHeight * sc;
            double ox = (cw - drawW) * 0.5;
            double oy = (ch - drawH) * 0.5;
            imageRect = new Rect(ox, oy, drawW, drawH);

            for (int i = 0; i < regions.Count && i < regionBoxes.Count; i++)
            {
                OcrRegion r = regions[i];
                Border b = regionBoxes[i];
                Canvas.SetLeft(b, ox + r.X * sc);
                Canvas.SetTop(b, oy + r.Y * sc);
                b.Width = Math.Max(4, r.Width * sc);
                b.Height = Math.Max(4, r.Height * sc);
            }
        }

        Rect RegionScreenRect(OcrRegion r)
        {
            if (imageRect.IsEmpty || bitmap == null || bitmap.PixelWidth <= 0) return Rect.Empty;
            double sc = imageRect.Width / bitmap.PixelWidth;
            return new Rect(imageRect.X + r.X * sc, imageRect.Y + r.Y * sc, Math.Max(4, r.Width * sc), Math.Max(4, r.Height * sc));
        }

        void OnCanvasMouseDown(object sender, MouseButtonEventArgs e)
        {
            if (isLoading) return;
            dragStart = e.GetPosition(overlayCanvas);
            dragging = true;
            marqueeRect.Visibility = Visibility.Collapsed;
            overlayCanvas.CaptureMouse();
            e.Handled = true;
        }

        void OnCanvasMouseMove(object sender, MouseEventArgs e)
        {
            if (!dragging || e.LeftButton != MouseButtonState.Pressed) return;
            Point cur = e.GetPosition(overlayCanvas);
            double w = Math.Abs(cur.X - dragStart.X);
            double h = Math.Abs(cur.Y - dragStart.Y);
            if (w >= 5 || h >= 5)
            {
                Canvas.SetLeft(marqueeRect, Math.Min(dragStart.X, cur.X));
                Canvas.SetTop(marqueeRect, Math.Min(dragStart.Y, cur.Y));
                marqueeRect.Width = w;
                marqueeRect.Height = h;
                marqueeRect.Visibility = Visibility.Visible;
            }
        }

        void OnCanvasMouseUp(object sender, MouseButtonEventArgs e)
        {
            if (!dragging) return;
            dragging = false;
            overlayCanvas.ReleaseMouseCapture();
            Point end = e.GetPosition(overlayCanvas);
            marqueeRect.Visibility = Visibility.Collapsed;

            double left = Math.Min(dragStart.X, end.X);
            double top = Math.Min(dragStart.Y, end.Y);
            double w = Math.Abs(end.X - dragStart.X);
            double h = Math.Abs(end.Y - dragStart.Y);

            if (w < 5 && h < 5)
            {
                // Single click toggles hit line block (exact macOS behavior)
                int hit = HitRegion(end);
                if (hit >= 0)
                {
                    if (selected.Contains(hit)) selected.Remove(hit);
                    else selected.Add(hit);
                }
            }
            else
            {
                // Marquee drag unions all intersecting line blocks (exact macOS formUnion behavior)
                var marq = new Rect(left, top, w, h);
                for (int i = 0; i < regions.Count; i++)
                {
                    Rect rr = RegionScreenRect(regions[i]);
                    if (!rr.IsEmpty && rr.IntersectsWith(marq)) selected.Add(i);
                }
            }
            RefreshSelectionVisuals();
            e.Handled = true;
        }

        int HitRegion(Point p)
        {
            for (int i = 0; i < regions.Count; i++)
            {
                Rect rr = RegionScreenRect(regions[i]);
                if (!rr.IsEmpty && rr.Contains(p)) return i;
            }
            return -1;
        }

        void RefreshSelectionVisuals()
        {
            for (int i = 0; i < regionBoxes.Count; i++)
            {
                bool on = selected.Contains(i);
                regionBoxes[i].Background = ModernTheme.B(on
                    ? Color.FromArgb(0x52, 0xFF, 0x6A, 0x2B)
                    : Color.FromArgb(0x24, 0xF5, 0xC4, 0x00));
                regionBoxes[i].BorderBrush = ModernTheme.B(on
                    ? Color.FromRgb(0xFF, 0x6A, 0x2B)
                    : Color.FromArgb(0xDC, 0xF5, 0xC4, 0x00));
                regionBoxes[i].BorderThickness = new Thickness(on ? 2.0 : 1.0);
            }
            UpdateHeaderHint();
        }

        void UpdateHeaderHint()
        {
            if (isLoading)
                headerHint.Text = "正在离线识别中…（复杂排版偶有误差，建议核对）";
            else if (selected.Count == 0)
                headerHint.Text = "点击或拖动选区 · 复杂排版建议核对";
            else
                headerHint.Text = "已选 " + selected.Count + " 段";
        }

        string SelectedText()
        {
            if (selected.Count == 0) return "";
            var ordered = selected.OrderBy(i => i).Where(i => i >= 0 && i < regions.Count).Select(i => regions[i].Text);
            return string.Join("\n", ordered.ToArray()).Trim();
        }

        void ToggleSpeak()
        {
            if (isSpeaking)
            {
                StopSpeaking();
                if (onToast != null) onToast("已停止系统朗读");
                return;
            }
            string text = SelectedText();
            if (string.IsNullOrEmpty(text))
            {
                if (onToast != null) onToast("请先点选或框选要朗读的文字");
                return;
            }
            try
            {
                Type voiceType = Type.GetTypeFromProgID("SAPI.SpVoice");
                if (voiceType == null)
                {
                    if (onToast != null) onToast("当前系统未启用语音朗读组件");
                    return;
                }
                if (sapiVoice == null) sapiVoice = Activator.CreateInstance(voiceType);
                // SVSFlagsAsync (1) | SVSFPurgeBeforeSpeak (2) = 3
                voiceType.InvokeMember("Speak", BindingFlags.InvokeMethod, null, sapiVoice, new object[] { text, 3 });
                isSpeaking = true;
                speakBtn.Content = "⏹ 停止朗读";
                if (onToast != null) onToast("正在系统朗读（再次点击可停止）");
            }
            catch (Exception)
            {
                isSpeaking = false;
                speakBtn.Content = "🔊 系统朗读";
                if (onToast != null) onToast("系统朗读启动失败");
            }
        }

        void StopSpeaking()
        {
            isSpeaking = false;
            if (speakBtn != null) speakBtn.Content = "🔊 系统朗读";
            if (sapiVoice != null)
            {
                try
                {
                    sapiVoice.GetType().InvokeMember("Speak", BindingFlags.InvokeMethod, null, sapiVoice, new object[] { "", 3 });
                }
                catch (Exception) { }
            }
        }
    }
}
