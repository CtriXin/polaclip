using System;
using System.Collections.Generic;
using System.Drawing;

namespace PolaClip
{
    static class CustomTriggersTests
    {
        sealed class Store : IKeyValueStore
        {
            readonly Dictionary<string, string> values = new Dictionary<string, string>();
            public string GetString(string key) { string value; return values.TryGetValue(key, out value) ? value : null; }
            public void SetString(string key, string value) { values[key] = value; }
        }

        static void Check(bool ok, string name, ref int failures)
        {
            Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
            if (!ok) failures++;
        }

        public static int Run()
        {
            int failures = 0;
            var detector = new DoubleTapModifierDetector(DoubleTapModifier.LeftAlt);
            Check(!detector.Update((int)DoubleTapModifier.LeftAlt, true, 100), "double tap first down waits", ref failures);
            Check(!detector.Update((int)DoubleTapModifier.LeftAlt, false, 140), "double tap first release waits", ref failures);
            Check(!detector.Update((int)DoubleTapModifier.LeftAlt, true, 220), "double tap second down waits", ref failures);
            Check(detector.Update((int)DoubleTapModifier.LeftAlt, false, 260), "clean double tap fires", ref failures);

            detector = new DoubleTapModifierDetector(DoubleTapModifier.LeftAlt);
            detector.Update((int)DoubleTapModifier.LeftAlt, true, 100);
            detector.Update((int)DoubleTapModifier.LeftAlt, false, 140);
            detector.Update((int)'A', true, 180);
            detector.Update((int)'A', false, 190);
            detector.Update((int)DoubleTapModifier.LeftAlt, true, 220);
            Check(!detector.Update((int)DoubleTapModifier.LeftAlt, false, 260), "intervening key cancels", ref failures);

            detector = new DoubleTapModifierDetector(DoubleTapModifier.LeftAlt);
            detector.Update((int)DoubleTapModifier.LeftAlt, true, 100);
            detector.Update((int)DoubleTapModifier.LeftAlt, false, 450);
            detector.Update((int)DoubleTapModifier.LeftAlt, true, 500);
            Check(!detector.Update((int)DoubleTapModifier.LeftAlt, false, 520), "slow tap over 320ms cancels", ref failures);

            detector = new DoubleTapModifierDetector(DoubleTapModifier.LeftAlt);
            detector.Update((int)DoubleTapModifier.LeftAlt, true, 100);
            detector.Update((int)DoubleTapModifier.LeftAlt, false, 140);
            detector.Update((int)DoubleTapModifier.RightAlt, true, 180);
            detector.Update((int)DoubleTapModifier.RightAlt, false, 190);
            detector.Update((int)DoubleTapModifier.LeftAlt, true, 220);
            Check(!detector.Update((int)DoubleTapModifier.LeftAlt, false, 260), "wrong modifier cancels", ref failures);

            var corners = new ScreenCornerDetector(160);
            var screen = new Rectangle(0, 0, 1920, 1080);
            Check(corners.Update(0, screen, new Point(10, 10), ScreenCorner.TopLeft) == ScreenCorner.None, "corner dwell starts", ref failures);
            Check(corners.Update(159, screen, new Point(10, 10), ScreenCorner.TopLeft) == ScreenCorner.None, "corner before dwell ignored", ref failures);
            Check(corners.Update(160, screen, new Point(10, 10), ScreenCorner.TopLeft) == ScreenCorner.TopLeft, "corner dwell fires", ref failures);
            Check(corners.Update(200, screen, new Point(10, 10), ScreenCorner.TopLeft) == ScreenCorner.None, "corner fires once per entry", ref failures);
            Check(corners.Update(220, screen, new Point(300, 300), ScreenCorner.TopLeft) == ScreenCorner.None, "corner exit resets", ref failures);
            Check(corners.Update(379, screen, new Point(10, 10), ScreenCorner.TopLeft) == ScreenCorner.None, "corner re-entry restarts dwell", ref failures);
            Check(corners.Update(538, screen, new Point(10, 10), ScreenCorner.TopLeft) == ScreenCorner.None, "corner re-entry waits full dwell", ref failures);
            Check(corners.Update(539, screen, new Point(10, 10), ScreenCorner.TopLeft) == ScreenCorner.TopLeft, "corner re-entry fires", ref failures);
            Check(corners.Update(0, screen, new Point(10, 10), ScreenCorner.BottomRight) == ScreenCorner.None, "disabled corner ignored", ref failures);

            var bottom = BottomEdgeGeometry.TriggerRect(screen, new Rectangle(0, 0, 1920, 1040));
            Check(bottom.Bottom == 1040 && bottom.Top == 1032, "bottom edge stops above bottom taskbar", ref failures);
            Check(bottom.Left == 28 && bottom.Right == 1892, "bottom edge excludes outer corners", ref failures);
            var sideTaskbar = BottomEdgeGeometry.TriggerRect(screen, new Rectangle(0, 0, 1880, 1080));
            Check(sideTaskbar.Top == 1072 && sideTaskbar.Bottom == 1080, "side taskbar leaves center bottom open", ref failures);
            Check(sideTaskbar.Left == 28 && sideTaskbar.Right == 1880, "side taskbar leaves center open", ref failures);

            var source = new Store();
            var saved = new CustomTriggerSettings
            {
                DoubleTap = DoubleTapModifier.RightCtrl,
                MouseButton = MouseTriggerOption.MiddleLongPress,
                Corners = ScreenCorner.TopRight | ScreenCorner.BottomLeft,
                BottomEdge = true,
                CornerDwellMs = 240,
                DrawerHotkey = new ShortcutHotkey(HotkeyModifiers.Control | HotkeyModifiers.Shift, (uint)'K'),
                CaptureHotkey = new ShortcutHotkey(HotkeyModifiers.Alt, 0x2C)
            };
            saved.Save(source);
            var loaded = CustomTriggerSettings.Load(source);
            Check(loaded.DoubleTap == saved.DoubleTap && loaded.MouseButton == saved.MouseButton, "trigger settings round trip", ref failures);
            Check(loaded.Corners == saved.Corners && loaded.BottomEdge && Math.Abs(loaded.CornerDwellMs - 240) < 0.01, "corner and bottom settings round trip", ref failures);
            Check(loaded.DrawerHotkey.Equals(saved.DrawerHotkey) && loaded.CaptureHotkey.Equals(saved.CaptureHotkey), "hotkey settings round trip", ref failures);
            return failures;
        }
    }
}
