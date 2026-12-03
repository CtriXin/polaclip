using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using WpfBorder = System.Windows.Controls.Border;

namespace PolaClip
{
    static class AccentPalette
    {
        public static AccentTheme CurrentTheme { get { return Settings.AccentTheme; } }

        public static Color Brand(AccentTheme value)
        {
            return Brand(value, ModernTheme.SystemIsDark());
        }

        public static Color Brand(AccentTheme value, bool dark)
        {
            string hex = Feedback.AccentHex(value, dark);
            return ModernTheme.ParseHex(hex, Color.FromRgb(0xFF, 0x5A, 0x36));
        }

        public static Color[] ShutterGradient(AccentTheme value)
        {
            string[] hexes = Feedback.ShutterGradientHexes(value);
            var fallback = Color.FromRgb(0xFF, 0x5A, 0x36);
            return new[]
            {
                ModernTheme.ParseHex(hexes[0], fallback),
                ModernTheme.ParseHex(hexes[1], fallback),
                ModernTheme.ParseHex(hexes[2], fallback)
            };
        }

        public static Color OnAccentForeground(AccentTheme value, bool dark)
        {
            return Feedback.UseDarkForegroundOnAccent(value, dark)
                ? Color.FromRgb(0x16, 0x18, 0x1C)
                : Colors.White;
        }

        public static Color Darken(Color c, double factor)
        {
            return Color.FromRgb(
                (byte)Math.Max(0, Math.Min(255, Math.Round(c.R * factor))),
                (byte)Math.Max(0, Math.Min(255, Math.Round(c.G * factor))),
                (byte)Math.Max(0, Math.Min(255, Math.Round(c.B * factor))));
        }

        public static Color Lighten(Color c, double amount)
        {
            return Color.FromRgb(
                (byte)Math.Max(0, Math.Min(255, Math.Round(c.R + (255 - c.R) * amount))),
                (byte)Math.Max(0, Math.Min(255, Math.Round(c.G + (255 - c.G) * amount))),
                (byte)Math.Max(0, Math.Min(255, Math.Round(c.B + (255 - c.B) * amount))));
        }
    }
    /// Win11 x Dieter Rams modern theme & custom WPF ControlTemplate toolkit.
    /// Zero Win98 default controls: custom rounded buttons, 38x20 capsule toggle switches,
    /// thin vermilion sliders with monospace value pills, segmented controls, and modern inputs.
    sealed class ModernTheme
    {
        public bool Dark;

        // Core surfaces
        public Color Canvas;
        public Color Card;
        public Color CardSubtle;
        public Color Border;
        public Color Divider;
        public Color InputBg;
        public Color NavBg;

        // Typography
        public Color TextPrimary;
        public Color TextSecondary;
        public Color TextMuted;

        // Brand & semantic (unified PolaClip brand vermilion #FF5A36 across all controls & modals)
        public Color Brand;       // #FF5A36 primary interactive accent (switches, sliders, tabs, pills, buttons, focus)
        public Color BrandHover;  // #E64825 hover state
        public Color BrandPressed;
        public Color BrandSoft;   // soft badge tint from active AccentTheme
        public Color OnBrand;     // high-contrast foreground text/icon on Brand surface
        public Color Vermilion;   // active AccentTheme primary color
        public Color VermilionSoft;
        public Color Cobalt;      // unified to #FF5A36 (field kept for compatibility)
        public Color Success;
        public Color Warning;
        public Color Danger;
        public Color DangerSoft;
        public Color SwitchOff;

        public static readonly FontFamily UiFont = new FontFamily("Segoe UI Variable Text, Segoe UI, Microsoft YaHei UI");
        public static readonly FontFamily MonoFont = new FontFamily("Cascadia Mono, Consolas, Microsoft YaHei UI");

        public static bool SystemIsDark()
        {
            string mode = Settings.AppearanceMode;
            if (mode == "dark") return true;
            if (mode == "light") return false;
            try
            {
                using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    object v = k == null ? null : k.GetValue("AppsUseLightTheme");
                    return v is int && (int)v == 0;
                }
            }
            catch (Exception) { return false; }
        }

        public static ModernTheme Current()
        {
            bool dark = SystemIsDark();
            bool hc = Settings.HighContrast;
            AccentTheme accentTheme = AccentPalette.CurrentTheme;
            Color brand = AccentPalette.Brand(accentTheme, dark);
            Color brandHover = dark ? AccentPalette.Lighten(brand, 0.10) : AccentPalette.Darken(brand, 0.89);
            Color brandPressed = AccentPalette.Darken(brand, 0.78);
            Color brandSoft = Color.FromArgb(dark ? (byte)0x26 : (byte)0x1F, brand.R, brand.G, brand.B);
            Color onBrand = AccentPalette.OnAccentForeground(accentTheme, dark);
            if (dark)
            {
                return new ModernTheme
                {
                    Dark = true,
                    Canvas = Color.FromRgb(0x16, 0x16, 0x18),
                    Card = Color.FromRgb(0x23, 0x23, 0x27),
                    CardSubtle = Color.FromRgb(0x2C, 0x2C, 0x31),
                    Border = hc ? Color.FromArgb(0x45, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x16, 0xFF, 0xFF, 0xFF),
                    Divider = Color.FromArgb(hc ? (byte)0x38 : (byte)0x14, 0xFF, 0xFF, 0xFF),
                    InputBg = Color.FromRgb(0x1D, 0x1D, 0x21),
                    NavBg = Color.FromRgb(0x1B, 0x1B, 0x1E),
                    TextPrimary = Color.FromRgb(0xF5, 0xF5, 0xF7),
                    TextSecondary = hc ? Color.FromRgb(0xC8, 0xCA, 0xD2) : Color.FromRgb(0x9E, 0x9E, 0xA8),
                    TextMuted = hc ? Color.FromRgb(0x9A, 0x9C, 0xA6) : Color.FromRgb(0x78, 0x78, 0x82),
                    Brand = brand,
                    BrandHover = brandHover,
                    BrandPressed = brandPressed,
                    BrandSoft = brandSoft,
                    OnBrand = onBrand,
                    Vermilion = brand,
                    VermilionSoft = brandSoft,
                    Cobalt = brand,
                    Success = Color.FromRgb(0x2B, 0xB6, 0x73),
                    Warning = Color.FromRgb(0xF5, 0xA6, 0x23),
                    Danger = Color.FromRgb(0xF0, 0x5A, 0x5A),
                    DangerSoft = Color.FromArgb(0x28, 0xF0, 0x5A, 0x5A),
                    SwitchOff = Color.FromArgb(0x2A, 0xFF, 0xFF, 0xFF)
                };
            }
            return new ModernTheme
            {
                Dark = false,
                Canvas = Color.FromRgb(0xF5, 0xF5, 0xF7),
                Card = Color.FromRgb(0xFF, 0xFF, 0xFF),
                CardSubtle = Color.FromRgb(0xF3, 0xF3, 0xF5),
                Border = hc ? Color.FromArgb(0x36, 0x00, 0x00, 0x00) : Color.FromArgb(0x0F, 0x00, 0x00, 0x00),
                Divider = hc ? Color.FromArgb(0x2E, 0x00, 0x00, 0x00) : Color.FromArgb(0x0E, 0x00, 0x00, 0x00),
                InputBg = Color.FromRgb(0xFF, 0xFF, 0xFF),
                NavBg = Color.FromRgb(0xF1, 0xF1, 0xF4),
                TextPrimary = Color.FromRgb(0x18, 0x18, 0x1B),
                TextSecondary = hc ? Color.FromRgb(0x3F, 0x42, 0x4C) : Color.FromRgb(0x71, 0x71, 0x7A),
                TextMuted = hc ? Color.FromRgb(0x5B, 0x5E, 0x68) : Color.FromRgb(0x8E, 0x8E, 0x98),
                Brand = brand,
                BrandHover = brandHover,
                BrandPressed = brandPressed,
                BrandSoft = brandSoft,
                OnBrand = onBrand,
                Vermilion = brand,
                VermilionSoft = brandSoft,
                Cobalt = brand,
                Success = Color.FromRgb(0x22, 0xA0, 0x62),
                Warning = Color.FromRgb(0xD9, 0x77, 0x06),
                Danger = Color.FromRgb(0xE0, 0x3E, 0x2D),
                DangerSoft = Color.FromArgb(0x18, 0xE0, 0x3E, 0x2D),
                SwitchOff = Color.FromRgb(0xE3, 0xE3, 0xE8)
            };
        }

        public static SolidColorBrush B(Color c)
        {
            var br = new SolidColorBrush(c);
            br.Freeze();
            return br;
        }

        public static Color ParseHex(string hex, Color fallback)
        {
            if (string.IsNullOrWhiteSpace(hex)) return fallback;
            string s = hex.Trim().TrimStart('#');
            if (s.Length != 6) return fallback;
            uint v;
            if (!uint.TryParse(s, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out v)) return fallback;
            return Color.FromRgb((byte)((v >> 16) & 0xFF), (byte)((v >> 8) & 0xFF), (byte)(v & 0xFF));
        }

        // ------------------------------------------------------------------ Card & Section containers

        public Border CardBox(UIElement child, Thickness? padding = null, Thickness? margin = null)
        {
            return new Border
            {
                Background = B(Card),
                BorderBrush = B(Border),
                BorderThickness = new Thickness(0.75),
                CornerRadius = new CornerRadius(18),
                Padding = padding ?? new Thickness(18, 16, 18, 16),
                Margin = margin ?? new Thickness(0, 0, 0, 14),
                Effect = new DropShadowEffect
                {
                    Color = Colors.Black,
                    BlurRadius = Dark ? 16 : 12,
                    ShadowDepth = 2,
                    Direction = 270,
                    Opacity = Dark ? 0.24 : 0.042
                },
                Child = child
            };
        }

        public TextBlock SectionHeader(string title, string subtitle = null)
        {
            var tb = new TextBlock
            {
                Text = title,
                FontFamily = UiFont,
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = B(TextPrimary),
                Margin = new Thickness(0, 0, 0, subtitle == null ? 8 : 2)
            };
            return tb;
        }

        public TextBlock SubText(string text, Thickness? margin = null)
        {
            return new TextBlock
            {
                Text = text,
                FontFamily = UiFont,
                FontSize = 11.5,
                Foreground = B(TextSecondary),
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 17,
                Margin = margin ?? new Thickness(0, 0, 0, 8)
            };
        }

        public Border Hairline(Thickness? margin = null)
        {
            return new Border
            {
                Height = 1,
                Background = B(Divider),
                Margin = margin ?? new Thickness(0, 10, 0, 10)
            };
        }

        // ------------------------------------------------------------------ Buttons (Primary / Secondary / Danger)

        public Button PrimaryButton(string text, Action onClick, double height = 34)
        {
            Color bg = Dark ? Colors.White : Color.FromRgb(0x18, 0x18, 0x1B);
            Color hover = Dark ? Color.FromRgb(0xE8, 0xE8, 0xED) : Color.FromRgb(0x2D, 0x2D, 0x33);
            Color press = Dark ? Color.FromRgb(0xD4, 0xD4, 0xDC) : Color.FromRgb(0x0F, 0x0F, 0x12);
            Color fg = Dark ? Color.FromRgb(0x14, 0x14, 0x17) : Colors.White;
            return StyledButton(text, onClick, bg, hover, press, fg, bg, height, FontWeights.SemiBold);
        }

        /// Clean single-chevron custom dropdown pill with native WPF ContextMenu (no double arrows).
        public Border SelectMenu(string[] options, int selectedIndex, Action<int> onSelect, double minWidth = 168)
        {
            int cur = (options != null && selectedIndex >= 0 && selectedIndex < options.Length) ? selectedIndex : 0;
            string currentLabel = (options != null && options.Length > 0) ? options[cur] : "";
            var text = new TextBlock
            {
                Text = currentLabel,
                FontFamily = UiFont,
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = B(TextPrimary),
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis
            };
            var chevron = new Path
            {
                Data = Geometry.Parse("M1,2 L5,6 L9,2"),
                Stroke = B(TextSecondary),
                StrokeThickness = 1.4,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                StrokeLineJoin = PenLineJoin.Round,
                Width = 10,
                Height = 8,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(8, 1, 0, 0)
            };
            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(text);
            Grid.SetColumn(chevron, 1);
            row.Children.Add(chevron);

            var pill = new Border
            {
                MinWidth = minWidth,
                Height = 30,
                CornerRadius = new CornerRadius(8),
                Background = B(InputBg),
                BorderBrush = B(Settings.HighContrast ? Brand : Border),
                BorderThickness = new Thickness(Settings.HighContrast ? 1.2 : 1),
                Padding = new Thickness(10, 0, 10, 0),
                Cursor = Cursors.Hand,
                Child = row
            };
            pill.MouseEnter += delegate
            {
                pill.BorderBrush = B(Brand);
                chevron.Stroke = B(Brand);
            };
            pill.MouseLeave += delegate
            {
                pill.BorderBrush = B(Settings.HighContrast ? Brand : Border);
                chevron.Stroke = B(TextSecondary);
            };
            pill.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                if (options == null || options.Length == 0) return;
                var menu = new ContextMenu { PlacementTarget = pill, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom, MinWidth = Math.Max(minWidth, pill.ActualWidth) };
                for (int i = 0; i < options.Length; i++)
                {
                    int idx = i;
                    var mi = new MenuItem { Header = options[i], IsCheckable = false, IsChecked = (idx == cur) };
                    mi.Click += delegate
                    {
                        cur = idx;
                        text.Text = options[idx];
                        if (onSelect != null) onSelect(idx);
                    };
                    menu.Items.Add(mi);
                }
                menu.IsOpen = true;
            };
            return pill;
        }

        public Button SecondaryButton(string text, Action onClick, double height = 32)
        {
            Color bg = Dark ? Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF) : Colors.White;
            Color hover = Dark ? Color.FromArgb(0x20, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xF6, 0xF6, 0xF9);
            Color press = Dark ? Color.FromArgb(0x2A, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xEC, 0xEC, 0xF1);
            Color border = Dark ? Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xDE, 0xE0, 0xE6);
            return StyledButton(text, onClick, bg, hover, press, TextPrimary, border, height, FontWeights.Medium);
        }

        public Button DangerButton(string text, Action onClick, double height = 32)
        {
            return StyledButton(text, onClick, DangerSoft, Color.FromArgb(0x36, Danger.R, Danger.G, Danger.B), DangerSoft, Danger, Color.FromArgb(0x46, Danger.R, Danger.G, Danger.B), height, FontWeights.SemiBold);
        }

        Button StyledButton(string text, Action onClick, Color bg, Color hoverBg, Color pressBg, Color fg, Color border, double height, FontWeight weight)
        {
            var btn = new Button
            {
                Content = text,
                Height = height,
                MinWidth = 64,
                Padding = new Thickness(15, 0, 15, 0),
                FontFamily = UiFont,
                FontSize = 12.2,
                FontWeight = weight,
                Foreground = B(fg),
                Background = B(bg),
                BorderBrush = B(border),
                BorderThickness = new Thickness(0.9),
                Cursor = Cursors.Hand,
                VerticalContentAlignment = VerticalAlignment.Center,
                HorizontalContentAlignment = HorizontalAlignment.Center
            };

            var tpl = new ControlTemplate(typeof(Button));
            var bd = new FrameworkElementFactory(typeof(WpfBorder));
            bd.Name = "bd";
            bd.SetValue(WpfBorder.CornerRadiusProperty, new CornerRadius(height * 0.5));
            bd.SetValue(WpfBorder.BackgroundProperty, new TemplateBindingExtension(Button.BackgroundProperty));
            bd.SetValue(WpfBorder.BorderBrushProperty, new TemplateBindingExtension(Button.BorderBrushProperty));
            bd.SetValue(WpfBorder.BorderThicknessProperty, new TemplateBindingExtension(Button.BorderThicknessProperty));
            bd.SetValue(WpfBorder.PaddingProperty, new TemplateBindingExtension(Button.PaddingProperty));
            bd.SetValue(WpfBorder.SnapsToDevicePixelsProperty, true);

            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            cp.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            bd.AppendChild(cp);
            tpl.VisualTree = bd;

            var tHover = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            tHover.Setters.Add(new Setter(WpfBorder.BackgroundProperty, B(hoverBg), "bd"));
            tpl.Triggers.Add(tHover);

            var tPress = new Trigger { Property = ButtonBase.IsPressedProperty, Value = true };
            tPress.Setters.Add(new Setter(WpfBorder.BackgroundProperty, B(pressBg), "bd"));
            tpl.Triggers.Add(tPress);

            var tDis = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
            tDis.Setters.Add(new Setter(UIElement.OpacityProperty, 0.45, "bd"));
            tpl.Triggers.Add(tDis);

            btn.Template = tpl;
            if (onClick != null) btn.Click += delegate { onClick(); };
            return btn;
        }

        // ------------------------------------------------------------------ 38x20 Capsule Toggle Switch

        public CheckBox ToggleSwitch(bool initial, Action<bool> onChanged)
        {
            var cb = new CheckBox
            {
                IsChecked = initial,
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center,
                Focusable = true
            };

            var tpl = new ControlTemplate(typeof(CheckBox));
            var track = new FrameworkElementFactory(typeof(WpfBorder));
            track.Name = "track";
            track.SetValue(WpfBorder.WidthProperty, 38.0);
            track.SetValue(WpfBorder.HeightProperty, 22.0);
            track.SetValue(WpfBorder.CornerRadiusProperty, new CornerRadius(11));
            track.SetValue(WpfBorder.BackgroundProperty, B(SwitchOff));
            track.SetValue(WpfBorder.PaddingProperty, new Thickness(2));
            track.SetValue(WpfBorder.SnapsToDevicePixelsProperty, true);

            var knob = new FrameworkElementFactory(typeof(Ellipse));
            knob.Name = "knob";
            knob.SetValue(Ellipse.WidthProperty, 18.0);
            knob.SetValue(Ellipse.HeightProperty, 18.0);
            knob.SetValue(Ellipse.FillProperty, Brushes.White);
            knob.SetValue(Ellipse.HorizontalAlignmentProperty, HorizontalAlignment.Left);
            knob.SetValue(Ellipse.VerticalAlignmentProperty, VerticalAlignment.Center);
            track.AppendChild(knob);

            tpl.VisualTree = track;

            // Match macOS PolaMinimalSwitch: matte charcoal #18181B in light mode, Brand in dark mode!
            Color onTrack = Dark ? Brand : Color.FromRgb(0x18, 0x18, 0x1B);
            var tChecked = new Trigger { Property = ToggleButton.IsCheckedProperty, Value = true };
            tChecked.Setters.Add(new Setter(WpfBorder.BackgroundProperty, B(onTrack), "track"));
            tChecked.Setters.Add(new Setter(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Right, "knob"));
            tpl.Triggers.Add(tChecked);

            var tDis = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
            tDis.Setters.Add(new Setter(UIElement.OpacityProperty, 0.45, "track"));
            tpl.Triggers.Add(tDis);

            cb.Template = tpl;
            if (onChanged != null)
            {
                cb.Checked += delegate { onChanged(true); };
                cb.Unchecked += delegate { onChanged(false); };
            }
            return cb;
        }

        /// Clean setting row: title + optional muted description on left, 38x20 toggle switch on right.
        public Grid ToggleRow(string title, string subtitle, bool initial, Action<bool> onChanged, out CheckBox toggle)
        {
            var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var left = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 14, 0) };
            left.Children.Add(new TextBlock
            {
                Text = title, FontFamily = UiFont, FontSize = 12.8, FontWeight = FontWeights.Medium,
                Foreground = B(TextPrimary), TextWrapping = TextWrapping.Wrap
            });
            if (!string.IsNullOrEmpty(subtitle))
            {
                left.Children.Add(new TextBlock
                {
                    Text = subtitle, FontFamily = UiFont, FontSize = 11.2,
                    Foreground = B(TextSecondary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 0)
                });
            }
            g.Children.Add(left);

            toggle = ToggleSwitch(initial, onChanged);
            Grid.SetColumn(toggle, 1);
            g.Children.Add(toggle);
            return g;
        }

        // ------------------------------------------------------------------ Thin Vermilion Slider + Monospace Pill Badge

        public StackPanel SliderRow(string title, double min, double max, double value, double step, Func<double, string> format, Action<double> onChanged, out Slider sliderOut, out TextBlock badgeOut)
        {
            var host = new StackPanel { Margin = new Thickness(0, 5, 0, 5) };
            var header = new Grid { Margin = new Thickness(0, 0, 0, 5) };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            header.Children.Add(new TextBlock
            {
                Text = title, FontFamily = UiFont, FontSize = 12.5, FontWeight = FontWeights.Medium,
                Foreground = B(TextPrimary), VerticalAlignment = VerticalAlignment.Center
            });

            var badgeText = new TextBlock
            {
                Text = format(value), FontFamily = MonoFont, FontSize = 11.5, FontWeight = FontWeights.SemiBold,
                Foreground = B(Brand), VerticalAlignment = VerticalAlignment.Center
            };
            var badge = new Border
            {
                Background = B(BrandSoft),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(8, 2, 8, 2),
                Child = badgeText
            };
            Grid.SetColumn(badge, 1);
            header.Children.Add(badge);

            var slider = CreateModernSlider(min, max, value, step);
            slider.ValueChanged += (s, e) =>
            {
                double v = step >= 1 ? Math.Round(slider.Value / step) * step : Math.Round(slider.Value, 2);
                badgeText.Text = format(v);
                if (onChanged != null) onChanged(v);
            };

            host.Children.Add(header);
            host.Children.Add(slider);
            sliderOut = slider;
            badgeOut = badgeText;
            return host;
        }

        public Slider CreateModernSlider(double min, double max, double value, double step)
        {
            var slider = new Slider
            {
                Minimum = min,
                Maximum = max,
                Value = value,
                SmallChange = step,
                LargeChange = step * 4,
                IsMoveToPointEnabled = true,
                Height = 20,
                Cursor = Cursors.Hand
            };

            string offHex = string.Format(CultureInfo.InvariantCulture, "#{0:X2}{1:X2}{2:X2}", SwitchOff.R, SwitchOff.G, SwitchOff.B);
            string brandHex = string.Format(CultureInfo.InvariantCulture, "#{0:X2}{1:X2}{2:X2}", Brand.R, Brand.G, Brand.B);
            string xaml =
                "<ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' " +
                "xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='Slider'>" +
                "<Grid VerticalAlignment='Center'>" +
                "<Border Height='4' CornerRadius='2' Background='" + offHex + "' VerticalAlignment='Center'/>" +
                "<Track x:Name='PART_Track'>" +
                "<Track.DecreaseRepeatButton>" +
                "<RepeatButton Command='{x:Static Slider.DecreaseLarge}' Focusable='False'>" +
                "<RepeatButton.Template><ControlTemplate TargetType='RepeatButton'>" +
                "<Border Height='4' CornerRadius='2' Background='" + brandHex + "' VerticalAlignment='Center'/>" +
                "</ControlTemplate></RepeatButton.Template>" +
                "</RepeatButton>" +
                "</Track.DecreaseRepeatButton>" +
                "<Track.IncreaseRepeatButton>" +
                "<RepeatButton Command='{x:Static Slider.IncreaseLarge}' Focusable='False'>" +
                "<RepeatButton.Template><ControlTemplate TargetType='RepeatButton'>" +
                "<Border Height='16' Background='Transparent'/>" +
                "</ControlTemplate></RepeatButton.Template>" +
                "</RepeatButton>" +
                "</Track.IncreaseRepeatButton>" +
                "<Track.Thumb>" +
                "<Thumb Focusable='False'>" +
                "<Thumb.Template><ControlTemplate TargetType='Thumb'>" +
                "<Ellipse Width='15' Height='15' Fill='White' Stroke='" + brandHex + "' StrokeThickness='2.2'/>" +
                "</ControlTemplate></Thumb.Template>" +
                "</Thumb>" +
                "</Track.Thumb>" +
                "</Track>" +
                "</Grid>" +
                "</ControlTemplate>";
            slider.Template = (ControlTemplate)XamlReader.Parse(xaml);
            return slider;
        }

        // ------------------------------------------------------------------ Segmented Pill Control

        public Border SegmentedControl(string[] labels, int selectedIndex, Action<int> onSelect)
        {
            Color trackBg = Dark ? Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF) : Color.FromRgb(0xEE, 0xEF, 0xF3);
            Color activeBg = Dark ? Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Colors.White;
            var outer = new Border
            {
                Background = B(trackBg),
                CornerRadius = new CornerRadius(15),
                Padding = new Thickness(3),
                BorderThickness = new Thickness(0)
            };
            var grid = new Grid();
            var pillBgs = new List<Border>();
            var texts = new List<TextBlock>();
            int active = Math.Max(0, Math.Min(labels.Length - 1, selectedIndex));

            Action<int> paint = idx =>
            {
                active = idx;
                for (int i = 0; i < pillBgs.Count; i++)
                {
                    bool on = i == active;
                    pillBgs[i].Background = on ? B(activeBg) : Brushes.Transparent;
                    pillBgs[i].Effect = on
                        ? new DropShadowEffect { Color = Colors.Black, BlurRadius = 6, ShadowDepth = 1, Direction = 270, Opacity = Dark ? 0.28 : 0.08 }
                        : null;
                    texts[i].Foreground = on ? B(TextPrimary) : B(TextSecondary);
                    texts[i].FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium;
                }
            };

            for (int i = 0; i < labels.Length; i++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                int captured = i;
                var pillBg = new Border
                {
                    CornerRadius = new CornerRadius(12),
                    BorderThickness = new Thickness(0),
                    IsHitTestVisible = false
                };
                var tb = new TextBlock
                {
                    Text = labels[i], FontFamily = UiFont, FontSize = 11.8,
                    HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(10, 5.5, 10, 5.5),
                    TextTrimming = TextTrimming.CharacterEllipsis
                };
                var cell = new Grid { Cursor = Cursors.Hand, Background = Brushes.Transparent };
                cell.Children.Add(pillBg);
                cell.Children.Add(tb);
                cell.MouseLeftButtonUp += delegate
                {
                    paint(captured);
                    if (onSelect != null) onSelect(captured);
                };
                Grid.SetColumn(cell, i);
                grid.Children.Add(cell);
                pillBgs.Add(pillBg);
                texts.Add(tb);
            }
            paint(active);
            outer.Child = grid;
            return outer;
        }

        // ------------------------------------------------------------------ Rounded Input & PasswordBox with Placeholder

        public Border RoundedInput(out TextBox box, string placeholder, double height = 34, bool mono = false)
        {
            var tb = new TextBox
            {
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Foreground = B(TextPrimary),
                CaretBrush = B(Brand),
                FontFamily = mono ? MonoFont : UiFont,
                FontSize = 12.5,
                VerticalContentAlignment = VerticalAlignment.Center,
                Padding = new Thickness(10, 0, 10, 0)
            };
            var ph = new TextBlock
            {
                Text = placeholder ?? "",
                FontFamily = mono ? MonoFont : UiFont,
                FontSize = 12,
                Foreground = B(TextMuted),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(12, 0, 10, 0),
                IsHitTestVisible = false,
                TextTrimming = TextTrimming.CharacterEllipsis
            };
            var wrap = new Grid { Height = height };
            wrap.Children.Add(ph);
            wrap.Children.Add(tb);

            var border = new Border
            {
                Background = B(InputBg),
                BorderBrush = B(Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Child = wrap
            };

            Action syncPh = () => { ph.Visibility = string.IsNullOrEmpty(tb.Text) ? Visibility.Visible : Visibility.Collapsed; };
            tb.TextChanged += delegate { syncPh(); };
            tb.GotKeyboardFocus += delegate { border.BorderBrush = B(Brand); };
            tb.LostKeyboardFocus += delegate { border.BorderBrush = B(Border); };
            syncPh();
            box = tb;
            return border;
        }

        public Border RoundedPasswordInput(out PasswordBox box, string placeholder, double height = 34)
        {
            var pb = new PasswordBox
            {
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Foreground = B(TextPrimary),
                CaretBrush = B(Brand),
                FontFamily = MonoFont,
                FontSize = 12.5,
                VerticalContentAlignment = VerticalAlignment.Center,
                Padding = new Thickness(10, 0, 10, 0)
            };
            var ph = new TextBlock
            {
                Text = placeholder ?? "",
                FontFamily = UiFont,
                FontSize = 12,
                Foreground = B(TextMuted),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(12, 0, 10, 0),
                IsHitTestVisible = false
            };
            var wrap = new Grid { Height = height };
            wrap.Children.Add(ph);
            wrap.Children.Add(pb);

            var border = new Border
            {
                Background = B(InputBg),
                BorderBrush = B(Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Child = wrap
            };

            Action syncPh = () => { ph.Visibility = string.IsNullOrEmpty(pb.Password) ? Visibility.Visible : Visibility.Collapsed; };
            pb.PasswordChanged += delegate { syncPh(); };
            pb.GotKeyboardFocus += delegate { border.BorderBrush = B(Brand); };
            pb.LostKeyboardFocus += delegate { border.BorderBrush = B(Border); };
            syncPh();
            box = pb;
            return border;
        }

        // ------------------------------------------------------------------ Modern Modal Dialogs (Confirm & Input)

        /// Helper to apply Win11 Acrylic system backdrop with safe fallback on older Windows builds,
        /// plus a 1px top luminous glass highlight line.
        public static void ApplyGlassBackdrop(Window win, Border tintHost, bool dark)
        {
            var h = new WindowInteropHelper(win).Handle;
            bool glass = Native.ApplyWin11Backdrop(h, dark, Native.DWMSBT_TRANSIENTWINDOW);
            if (glass)
            {
                win.Background = Brushes.Transparent;
                var src = HwndSource.FromHwnd(h);
                if (src != null && src.CompositionTarget != null)
                    src.CompositionTarget.BackgroundColor = Colors.Transparent;
                if (tintHost != null)
                {
                    tintHost.Background = B(dark ? Color.FromArgb(0xB4, 0x16, 0x18, 0x1D) : Color.FromArgb(0xC2, 0xF5, 0xF6, 0xF8));
                    tintHost.BorderBrush = B(dark ? Color.FromArgb(0x40, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0xC8, 0xFF, 0xFF, 0xFF));
                    tintHost.BorderThickness = new Thickness(0, 1, 0, 0);
                }
            }
            Native.ExcludeFromCapture(h);
        }

        static void PrepareModalForeground(Window dlg, Window owner, Action onReady)
        {
            // When launched from a WS_EX_NOACTIVATE / Topmost drawer (owner == null),
            // a non-topmost dialog opens behind the drawer and looks frozen during ShowDialog().
            if (owner == null || !owner.IsVisible || owner.Topmost)
                dlg.Topmost = true;
            dlg.Loaded += delegate
            {
                try
                {
                    var h = new WindowInteropHelper(dlg).Handle;
                    if (h != IntPtr.Zero)
                    {
                        if (dlg.Topmost)
                            Native.SetWindowPos(h, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE);
                        Native.SetForegroundWindow(h);
                    }
                    dlg.Activate();
                }
                catch (Exception) { }
                if (onReady != null)
                {
                    dlg.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Input, new Action(delegate
                    {
                        try { dlg.Activate(); } catch (Exception) { }
                        onReady();
                    }));
                }
            };
        }

        /// Modern styled confirmation dialog (Win11 Acrylic glass + #FF5A36 vermilion accent + WDA_EXCLUDEFROMCAPTURE).
        public static bool ShowConfirm(Window owner, string title, string headline, string detail, string confirmLabel, bool danger)
        {
            var t = Current();
            bool accepted = false;
            var dlg = new Window
            {
                Title = title,
                Width = 440,
                SizeToContent = SizeToContent.Height,
                ResizeMode = ResizeMode.NoResize,
                WindowStartupLocation = owner != null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
                Owner = owner,
                Background = B(t.Canvas),
                FontFamily = UiFont,
                ShowInTaskbar = false
            };

            var root = new StackPanel { Margin = new Thickness(20) };
            root.Children.Add(new TextBlock
            {
                Text = headline, FontFamily = UiFont, FontSize = 15, FontWeight = FontWeights.SemiBold,
                Foreground = B(t.TextPrimary), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8)
            });
            root.Children.Add(t.CardBox(new TextBlock
            {
                Text = detail, FontFamily = UiFont, FontSize = 12.2, Foreground = B(t.TextSecondary),
                TextWrapping = TextWrapping.Wrap, LineHeight = 19
            }, new Thickness(12, 10, 12, 10), new Thickness(0, 0, 0, 16)));

            var btns = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            var cancel = t.SecondaryButton("取消", () => { accepted = false; dlg.Close(); }, 34);
            cancel.Margin = new Thickness(0, 0, 8, 0);
            var ok = danger
                ? t.DangerButton(confirmLabel, () => { accepted = true; dlg.Close(); }, 34)
                : t.PrimaryButton(confirmLabel, () => { accepted = true; dlg.Close(); }, 34);
            btns.Children.Add(cancel);
            btns.Children.Add(ok);
            root.Children.Add(btns);

            var glassHost = new Border { Child = root };
            dlg.SourceInitialized += delegate { ApplyGlassBackdrop(dlg, glassHost, t.Dark); };
            dlg.Content = glassHost;
            PrepareModalForeground(dlg, owner, delegate { ok.Focus(); });
            dlg.KeyDown += (s, e) => { if (e.Key == Key.Escape) { accepted = false; dlg.Close(); } };
            dlg.ShowDialog();
            return accepted;
        }

        /// Modern styled input prompt dialog (used for Pinboard group/title/manual item creation).
        public static bool ShowInputDialog(Window owner, string title, string label1, string initial1, string placeholder1,
            string label2, string initial2, string placeholder2, out string val1, out string val2)
        {
            var t = Current();
            bool okClicked = false;
            string r1 = initial1 ?? "";
            string r2 = initial2 ?? "";

            var dlg = new Window
            {
                Title = title,
                Width = 420,
                SizeToContent = SizeToContent.Height,
                ResizeMode = ResizeMode.NoResize,
                WindowStartupLocation = owner != null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
                Owner = owner,
                Background = B(t.Canvas),
                FontFamily = UiFont,
                ShowInTaskbar = false
            };

            var root = new StackPanel { Margin = new Thickness(20) };
            root.Children.Add(new TextBlock { Text = label1, FontSize = 12, FontWeight = FontWeights.Medium, Foreground = B(t.TextSecondary), Margin = new Thickness(0, 0, 0, 5) });
            TextBox tb1;
            var inp1 = t.RoundedInput(out tb1, placeholder1, 34);
            tb1.Text = initial1 ?? "";
            inp1.Margin = new Thickness(0, 0, 0, 12);
            root.Children.Add(inp1);

            TextBox tb2 = null;
            if (!string.IsNullOrEmpty(label2))
            {
                root.Children.Add(new TextBlock { Text = label2, FontSize = 12, FontWeight = FontWeights.Medium, Foreground = B(t.TextSecondary), Margin = new Thickness(0, 0, 0, 5) });
                var inp2 = t.RoundedInput(out tb2, placeholder2, 84);
                tb2.AcceptsReturn = true;
                tb2.TextWrapping = TextWrapping.Wrap;
                tb2.VerticalContentAlignment = VerticalAlignment.Top;
                tb2.Padding = new Thickness(10, 8, 10, 8);
                tb2.Text = initial2 ?? "";
                inp2.Margin = new Thickness(0, 0, 0, 14);
                root.Children.Add(inp2);
            }

            var btns = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            var cancel = t.SecondaryButton("取消", () => { dlg.Close(); }, 34);
            cancel.Margin = new Thickness(0, 0, 8, 0);
            var save = t.PrimaryButton("确定", () =>
            {
                r1 = tb1.Text;
                r2 = tb2 == null ? "" : tb2.Text;
                okClicked = true;
                dlg.Close();
            }, 34);
            btns.Children.Add(cancel);
            btns.Children.Add(save);
            root.Children.Add(btns);

            var glassHost = new Border { Child = root };
            dlg.SourceInitialized += delegate { ApplyGlassBackdrop(dlg, glassHost, t.Dark); };
            dlg.Content = glassHost;
            PrepareModalForeground(dlg, owner, delegate { tb1.Focus(); Keyboard.Focus(tb1); tb1.SelectAll(); });
            dlg.KeyDown += (s, e) =>
            {
                if (e.Key == Key.Escape) dlg.Close();
                else if (e.Key == Key.Enter && tb2 == null)
                {
                    r1 = tb1.Text;
                    okClicked = true;
                    dlg.Close();
                }
            };
            dlg.ShowDialog();
            val1 = r1;
            val2 = r2;
            return okClicked;
        }

        /// Authentic PolaClip BrandMark matching macOS Settings & About hero (dark squircle + crisp white ring + vermilion lens dot).
        public static FrameworkElement BuildBrandMark(double size)
        {
            double s = Math.Max(16, size);
            double radius = Math.Round(s * 0.25);
            double ringSize = Math.Round(s * 0.60);
            double ringStroke = Math.Max(1.6, Math.Round(s * 0.085, 1));
            double dotSize = Math.Round(s * 0.28);

            var grid = new Grid { Width = s, Height = s };
            grid.Children.Add(new WpfBorder
            {
                Width = s,
                Height = s,
                CornerRadius = new CornerRadius(radius),
                Background = B(Color.FromRgb(0x18, 0x18, 0x1B)),
                BorderBrush = B(Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF)),
                BorderThickness = new Thickness(0.8)
            });
            grid.Children.Add(new Ellipse
            {
                Width = ringSize,
                Height = ringSize,
                Stroke = Brushes.White,
                StrokeThickness = ringStroke,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            });
            grid.Children.Add(new Ellipse
            {
                Width = dotSize,
                Height = dotSize,
                Fill = B(Color.FromRgb(0xFF, 0x54, 0x36)),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            });
            return grid;
        }

        public WpfBorder HairlineDivider(Thickness? margin = null)
        {
            return new WpfBorder
            {
                Height = 1,
                Background = B(Dark ? Color.FromArgb(0x22, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x16, 0x00, 0x00, 0x00)),
                Margin = margin ?? new Thickness(0, 10, 0, 10)
            };
        }

        /// Replaces classic Win32 gray scrollbar with a sleek 6px macOS-style rounded overlay scrollbar (no arrow buttons).
        public void ApplyModernScrollBar(ScrollViewer sv)
        {
            if (sv == null) return;
            string thumbHex = Dark ? "#44FFFFFF" : "#30000000";
            string thumbHoverHex = Dark ? "#70FFFFFF" : "#55000000";
            string xaml =
                "<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' " +
                "xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='ScrollBar'>" +
                "<Setter Property='Width' Value='8'/>" +
                "<Setter Property='MinWidth' Value='8'/>" +
                "<Setter Property='Background' Value='Transparent'/>" +
                "<Setter Property='Margin' Value='0,6,3,6'/>" +
                "<Setter Property='Template'>" +
                "<Setter.Value>" +
                "<ControlTemplate TargetType='ScrollBar'>" +
                "<Grid Background='Transparent'>" +
                "<Track x:Name='PART_Track' IsDirectionReversed='True'>" +
                "<Track.Thumb>" +
                "<Thumb>" +
                "<Thumb.Template>" +
                "<ControlTemplate TargetType='Thumb'>" +
                "<Border x:Name='tb' Width='5' CornerRadius='2.5' Background='" + thumbHex + "' HorizontalAlignment='Right'/>" +
                "<ControlTemplate.Triggers>" +
                "<Trigger Property='IsMouseOver' Value='True'><Setter TargetName='tb' Property='Background' Value='" + thumbHoverHex + "'/></Trigger>" +
                "<Trigger Property='IsDragging' Value='True'><Setter TargetName='tb' Property='Background' Value='" + thumbHoverHex + "'/></Trigger>" +
                "</ControlTemplate.Triggers>" +
                "</ControlTemplate>" +
                "</Thumb.Template>" +
                "</Thumb>" +
                "</Track.Thumb>" +
                "</Track>" +
                "</Grid>" +
                "</ControlTemplate>" +
                "</Setter.Value>" +
                "</Setter>" +
                "</Style>";
            try
            {
                var style = (Style)XamlReader.Parse(xaml);
                sv.Resources[typeof(ScrollBar)] = style;
            }
            catch (Exception) { }
        }
    }
}
