using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;

namespace PolaClip
{
    enum DoubleTapModifier
    {
        None = 0, LeftAlt = 0xA4, RightAlt = 0xA5, LeftCtrl = 0xA2,
        RightCtrl = 0xA3, LeftShift = 0xA0, RightShift = 0xA1
    }

    enum MouseTriggerOption { None, XButton1, XButton2, MiddleLongPress }

    [Flags]
    enum ScreenCorner { None = 0, TopLeft = 1, TopRight = 2, BottomLeft = 4, BottomRight = 8, All = 15 }

    [Flags]
    enum HotkeyModifiers : uint { None = 0, Alt = 1, Control = 2, Shift = 4, Windows = 8 }

    struct ShortcutHotkey : IEquatable<ShortcutHotkey>
    {
        public static readonly ShortcutHotkey DefaultDrawer = new ShortcutHotkey(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'P');
        public readonly HotkeyModifiers Modifiers;
        public readonly uint VirtualKey;
        public bool IsSet { get { return VirtualKey != 0; } }

        public ShortcutHotkey(HotkeyModifiers modifiers, uint virtualKey)
        {
            Modifiers = modifiers;
            VirtualKey = virtualKey;
        }

        public bool IsValid
        {
            get
            {
                const HotkeyModifiers known = HotkeyModifiers.Alt | HotkeyModifiers.Control | HotkeyModifiers.Shift | HotkeyModifiers.Windows;
                return (Modifiers & ~known) == 0 && VirtualKey >= 0x08 && VirtualKey <= 0xFE
                    && VirtualKey != 0x1B && VirtualKey != 0x7B   // Esc cancels recording, F12 is reserved.
                    && VirtualKey != 0x10 && VirtualKey != 0x11 && VirtualKey != 0x12
                    && VirtualKey != 0x5B && VirtualKey != 0x5C && !(VirtualKey >= 0xA0 && VirtualKey <= 0xA5)
                    && (Modifiers != HotkeyModifiers.None || VirtualKey == 0x2C || (VirtualKey >= 0x70 && VirtualKey <= 0x87));
            }
        }

        public bool Equals(ShortcutHotkey other)
        {
            return Modifiers == other.Modifiers && VirtualKey == other.VirtualKey;
        }

        public string ToSetting()
        {
            return IsSet ? ((uint)Modifiers).ToString(CultureInfo.InvariantCulture) + "+" + VirtualKey.ToString(CultureInfo.InvariantCulture) : "none";
        }

        public static ShortcutHotkey FromSetting(string value, ShortcutHotkey fallback)
        {
            if (string.Equals(value, "none", StringComparison.OrdinalIgnoreCase)) return new ShortcutHotkey();
            if (value == null) return fallback;
            string[] parts = value.Split('+');
            uint modifiers, key;
            if (parts.Length != 2 || !uint.TryParse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture, out modifiers)
                || !uint.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out key)) return fallback;
            var result = new ShortcutHotkey((HotkeyModifiers)modifiers, key);
            return result.IsValid ? result : fallback;
        }
    }

    sealed class CustomTriggerSettings
    {
        public DoubleTapModifier DoubleTap;
        public MouseTriggerOption MouseButton;
        public ScreenCorner Corners;
        public bool BottomEdge;
        public double CornerDwellMs = ScreenCornerDetector.DefaultDwellMs;
        public ShortcutHotkey DrawerHotkey = ShortcutHotkey.DefaultDrawer;
        public ShortcutHotkey CaptureHotkey;

        public static CustomTriggerSettings Load(IKeyValueStore store)
        {
            var settings = new CustomTriggerSettings();
            DoubleTapModifier modifier;
            if (Enum.TryParse(store.GetString("trigger.doubleTap"), true, out modifier) && Enum.IsDefined(typeof(DoubleTapModifier), modifier))
                settings.DoubleTap = modifier;
            MouseTriggerOption mouse;
            if (Enum.TryParse(store.GetString("trigger.mouseButton"), true, out mouse) && Enum.IsDefined(typeof(MouseTriggerOption), mouse))
                settings.MouseButton = mouse;
            ScreenCorner corners;
            if (Enum.TryParse(store.GetString("trigger.corners"), true, out corners) && (corners & ~ScreenCorner.All) == 0)
                settings.Corners = corners;
            settings.BottomEdge = store.GetString("trigger.bottomEdge") == "1";
            double dwell;
            if (double.TryParse(store.GetString("trigger.cornerDwellMs"), NumberStyles.Float, CultureInfo.InvariantCulture, out dwell)
                && dwell >= 50 && dwell <= 600) settings.CornerDwellMs = dwell;
            settings.DrawerHotkey = ShortcutHotkey.FromSetting(store.GetString("hotkey.drawer"), ShortcutHotkey.DefaultDrawer);
            settings.CaptureHotkey = ShortcutHotkey.FromSetting(store.GetString("hotkey.capture"), new ShortcutHotkey());
            return settings;
        }

        public void Save(IKeyValueStore store)
        {
            SaveValue(store, "trigger.doubleTap", DoubleTap.ToString());
            SaveValue(store, "trigger.mouseButton", MouseButton.ToString());
            SaveValue(store, "trigger.corners", Corners.ToString());
            SaveValue(store, "trigger.bottomEdge", BottomEdge ? "1" : "0");
            SaveValue(store, "trigger.cornerDwellMs", CornerDwellMs.ToString("0.###", CultureInfo.InvariantCulture));
            SaveValue(store, "hotkey.drawer", DrawerHotkey.ToSetting());
            SaveValue(store, "hotkey.capture", CaptureHotkey.ToSetting());
        }

        static void SaveValue(IKeyValueStore store, string key, string value)
        {
            if (store.GetString(key) != value) store.SetString(key, value);
        }
    }

    sealed class DoubleTapModifierDetector
    {
        public const double WindowMs = 320;
        readonly int modifier;
        readonly HashSet<int> heldKeys = new HashSet<int>();
        double? pressAt, firstTapAt;

        public DoubleTapModifierDetector(DoubleTapModifier modifier) { this.modifier = (int)modifier; }

        // A clean tap requires both transitions and an otherwise idle keyboard throughout.
        public bool Update(int virtualKey, bool down, double nowMs)
        {
            if (modifier == 0) return false;
            if (virtualKey != modifier)
            {
                if (down) heldKeys.Add(virtualKey);
                else heldKeys.Remove(virtualKey);
                Cancel();
                return false;
            }
            if (down)
            {
                if (heldKeys.Add(virtualKey) && heldKeys.Count == 1) pressAt = nowMs;
                return false;
            }
            heldKeys.Remove(virtualKey);
            if (!pressAt.HasValue) return false;
            double start = pressAt.Value;
            pressAt = null;
            if (nowMs - start >= WindowMs)
            {
                firstTapAt = null;
                return false;
            }
            if (firstTapAt.HasValue && nowMs - firstTapAt.Value < WindowMs)
            {
                firstTapAt = null;
                return true;
            }
            firstTapAt = start;
            return false;
        }

        public void Cancel() { pressAt = firstTapAt = null; }
    }

    sealed class MiddleLongPressDetector
    {
        public const double HoldMs = 220;
        double? pressedAt;
        bool fired;

        public bool Update(double nowMs, bool down)
        {
            if (!down)
            {
                pressedAt = null;
                fired = false;
                return false;
            }
            if (!pressedAt.HasValue) pressedAt = nowMs;
            if (fired || nowMs - pressedAt.Value < HoldMs) return false;
            fired = true;
            return true;
        }
    }

    sealed class ScreenCornerDetector
    {
        public const int CornerSizePx = 28;
        public const double DefaultDwellMs = 160;
        double dwellMs;
        Rectangle currentBounds;
        ScreenCorner currentCorner;
        double enteredAt;
        bool fired;

        public ScreenCornerDetector(double dwellMs = DefaultDwellMs) { this.dwellMs = dwellMs; }

        public static ScreenCorner HitTest(Rectangle bounds, Point point, ScreenCorner enabled)
        {
            if (!bounds.Contains(point)) return ScreenCorner.None;
            int width = Math.Min(CornerSizePx, bounds.Width / 2);
            int height = Math.Min(CornerSizePx, bounds.Height / 2);
            bool top = point.Y < bounds.Top + height;
            bool bottom = point.Y >= bounds.Bottom - height;
            ScreenCorner corner = ScreenCorner.None;
            if (point.X < bounds.Left + width)
                corner = top ? ScreenCorner.TopLeft : (bottom ? ScreenCorner.BottomLeft : ScreenCorner.None);
            else if (point.X >= bounds.Right - width)
                corner = top ? ScreenCorner.TopRight : (bottom ? ScreenCorner.BottomRight : ScreenCorner.None);
            return corner & enabled;
        }

        public void SetDwell(double value)
        {
            // The next sample starts a fresh timing window after a setting change.
            if (value >= 50 && value <= 600)
            {
                dwellMs = value;
                enteredAt = 0;
                fired = false;
                currentCorner = ScreenCorner.None;
                currentBounds = Rectangle.Empty;
            }
        }

        public ScreenCorner Update(double nowMs, Rectangle bounds, Point point, ScreenCorner enabled, bool canTrigger = true)
        {
            ScreenCorner next = HitTest(bounds, point, enabled);
            if (next != currentCorner || bounds != currentBounds)
            {
                currentCorner = next;
                currentBounds = bounds;
                enteredAt = nowMs;
                fired = false;
            }
            if (!canTrigger) enteredAt = nowMs;
            if (next == ScreenCorner.None || fired || !canTrigger || nowMs - enteredAt < dwellMs) return ScreenCorner.None;
            fired = true;
            return next;
        }
    }

    static class BottomEdgeGeometry
    {
        public const int DefaultThicknessPx = 8;

        // With a bottom taskbar, the strip ends just above it, at the working-area boundary.
        public static Rectangle TriggerRect(Rectangle bounds, Rectangle workingArea, int thickness = DefaultThicknessPx)
        {
            Rectangle usable = Rectangle.Intersect(bounds, workingArea);
            int left = Math.Max(usable.Left, bounds.Left + ScreenCornerDetector.CornerSizePx);
            int right = Math.Min(usable.Right, bounds.Right - ScreenCornerDetector.CornerSizePx);
            if (right <= left || usable.Height <= 0 || thickness <= 0) return Rectangle.Empty;
            return Rectangle.FromLTRB(left, Math.Max(usable.Top, usable.Bottom - thickness), right, usable.Bottom);
        }
    }

    /// Windows desktop ergonomics helpers: unlike macOS (which reserves a system menu bar at y=0),
    /// maximized Windows browsers place tab strips and the close button (×) flush against the top edge.
    /// These pure rules guide corner-triggered drawer placement and Windows-friendly trigger advice.
    static class WindowsTriggerStrategy
    {
        public static bool IsLeftCorner(ScreenCorner corner)
        {
            return corner == ScreenCorner.TopLeft || corner == ScreenCorner.BottomLeft;
        }

        public static bool IsRightCorner(ScreenCorner corner)
        {
            return corner == ScreenCorner.TopRight || corner == ScreenCorner.BottomRight;
        }

        /// True when a corner overlaps the Windows maximized-window close button (×) at top-right.
        public static bool HasCloseButtonConflict(ScreenCorner corner)
        {
            return corner == ScreenCorner.TopRight;
        }

        /// Recommended Windows hot corners that avoid browser tabs, top-right close button, and tray icons.
        public const ScreenCorner RecommendedCorners = ScreenCorner.BottomLeft | ScreenCorner.TopLeft;

        public static string CornerAdvice(ScreenCorner corner)
        {
            switch (corner)
            {
                case ScreenCorner.BottomLeft: return "推荐 · Win11 居中任务栏左下留空，最顺手";
                case ScreenCorner.TopLeft: return "推荐 · 避开右上关闭按钮与底部任务栏";
                case ScreenCorner.BottomRight: return "靠近系统托盘，建议调高停留时长";
                case ScreenCorner.TopRight: return "靠近最大化窗口关闭按钮 ×，易误触";
                default: return "";
            }
        }
    }
}
