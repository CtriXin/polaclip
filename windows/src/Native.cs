using System;
using System.Runtime.InteropServices;
using System.Text;

namespace PolaClip
{
    /// Win32 and DWM interop that WPF and WinForms do not expose directly.
    static class Native
    {
        public const int GWL_EXSTYLE = -20;
        public const int WS_EX_TRANSPARENT = 0x20;
        public const int WS_EX_TOOLWINDOW = 0x80;
        public const int WS_EX_LAYERED = 0x80000;
        public const int WS_EX_NOACTIVATE = 0x08000000;

        public const int WM_HOTKEY = 0x0312;
        public const int WM_CLIPBOARDUPDATE = 0x031D;
        public const int WM_MOUSEACTIVATE = 0x0021;
        public const int MA_NOACTIVATE = 3;

        public const uint MOD_ALT = 0x1;
        public const uint MOD_CONTROL = 0x2;
        public const uint MOD_SHIFT = 0x4;
        public const uint MOD_WIN = 0x8;
        public const uint MOD_NOREPEAT = 0x4000;
        public const byte VK_SHIFT = 0x10, VK_LWIN = 0x5B;
        public const uint KEYEVENTF_KEYUP = 0x2;

        public const int VK_LBUTTON = 0x01;
        public const int VK_RBUTTON = 0x02, VK_MBUTTON = 0x04;
        public const int VK_ESCAPE = 0x1B;

        public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
        public static readonly IntPtr HWND_MESSAGE = new IntPtr(-3);
        public const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10;
        public static readonly IntPtr DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = new IntPtr(-4);
        public const uint MONITOR_DEFAULTTONEAREST = 2;

        // DWM attributes (Win10 2004+ / Win11 22H2+)
        public const int DWMWA_USE_IMMERSIVE_DARK_MODE_OLD = 19;
        public const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
        public const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
        public const int DWMWA_SYSTEMBACKDROP_TYPE = 38;
        public const int DWMWCP_ROUND = 2;
        public const int DWMSBT_MAINWINDOW = 2;        // Mica
        public const int DWMSBT_TRANSIENTWINDOW = 3;   // Acrylic
        public const int DWMSBT_TABBEDWINDOW = 4;      // Mica Alt

        [StructLayout(LayoutKind.Sequential)]
        public struct MARGINS { public int Left, Right, Top, Bottom; }

        // Screen-capture exclusion (Win10 2004+ / Win11)
        public const uint WDA_NONE = 0x00000000;
        public const uint WDA_MONITOR = 0x00000001;
        public const uint WDA_EXCLUDEFROMCAPTURE = 0x00000011;

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT { public int X, Y; }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int Left, Top, Right, Bottom; }

        [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
        [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int value);
        [DllImport("shcore.dll")] public static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint dpiX, out uint dpiY);
        [DllImport("user32.dll")] public static extern IntPtr MonitorFromPoint(POINT p, uint flags);
        [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
        [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hwnd, int index);
        [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hwnd, int index, int value);
        [DllImport("user32.dll")]
        public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT r);
        [DllImport("user32.dll")] public static extern IntPtr GetShellWindow();
        [DllImport("user32.dll")] public static extern IntPtr GetDesktopWindow();
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetClassName(IntPtr hwnd, StringBuilder name, int max);
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(IntPtr hwnd, uint dwAffinity);

        [DllImport("dwmapi.dll")]
        public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        [DllImport("dwmapi.dll")]
        public static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref MARGINS pMarInset);

        [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
        [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hwnd, int id, uint mods, uint vk);
        [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hwnd, int id);
        [DllImport("user32.dll")] public static extern bool AddClipboardFormatListener(IntPtr hwnd);
        [DllImport("user32.dll")] public static extern bool RemoveClipboardFormatListener(IntPtr hwnd);
        [DllImport("user32.dll")] public static extern IntPtr GetClipboardOwner();

        public const int WH_KEYBOARD_LL = 13, WH_MOUSE_LL = 14;
        public const int WM_XBUTTONDOWN = 0x020B;
        public const uint LLKHF_INJECTED = 0x10, LLKHF_UP = 0x80, LLMHF_INJECTED = 0x01;

        [StructLayout(LayoutKind.Sequential)]
        public struct LowLevelKeyboardData { public uint Key, ScanCode, Flags, Time; public UIntPtr ExtraInfo; }

        [StructLayout(LayoutKind.Sequential)]
        public struct LowLevelMouseData { public POINT Position; public uint MouseData, Flags, Time; public UIntPtr ExtraInfo; }

        public delegate IntPtr HookProc(int code, IntPtr message, IntPtr data);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr SetWindowsHookEx(int hook, HookProc callback, IntPtr module, uint threadId);
        [DllImport("user32.dll", SetLastError = true)] public static extern bool UnhookWindowsHookEx(IntPtr hook);
        [DllImport("user32.dll")] public static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandle(string name);

        [DllImport("shell32.dll")]
        public static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid id, uint flags,
                                                      IntPtr token, out IntPtr path);

        public static void SetExStyle(IntPtr hwnd, int flags, bool on)
        {
            if (hwnd == IntPtr.Zero) return;
            int style = GetWindowLong(hwnd, GWL_EXSTYLE);
            int next = on ? (style | flags) : (style & ~flags);
            if (next != style) SetWindowLong(hwnd, GWL_EXSTYLE, next);
        }

        /// Applies or clears screen-capture exclusion (WDA_EXCLUDEFROMCAPTURE) based on Privacy.ExcludeFromCapture.
        public static void ExcludeFromCapture(IntPtr hwnd)
        {
            SetCaptureExcluded(hwnd, Privacy.ExcludeFromCapture);
        }

        public static void SetCaptureExcluded(IntPtr hwnd, bool exclude)
        {
            if (hwnd == IntPtr.Zero) return;
            try
            {
                if (!exclude)
                {
                    SetWindowDisplayAffinity(hwnd, WDA_NONE);
                    return;
                }
                if (!SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE))
                    SetWindowDisplayAffinity(hwnd, WDA_MONITOR);
            }
            catch (Exception) { }
        }

        /// Enables Win11 rounded corners (DWMWCP_ROUND) and dark titlebar attribute.
        public static void ApplyWin11Chrome(IntPtr hwnd, bool dark)
        {
            if (hwnd == IntPtr.Zero) return;
            try
            {
                int useDark = dark ? 1 : 0;
                if (DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref useDark, 4) != 0)
                    DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE_OLD, ref useDark, 4);
                int corner = DWMWCP_ROUND;
                DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref corner, 4);
            }
            catch (Exception) { }
        }

        /// Enables Win11 22H2+ Acrylic/Mica system backdrop (DWMWA_SYSTEMBACKDROP_TYPE).
        /// Returns true only when DWM confirms backdrop support so Win10 falls back cleanly without black artifacts.
        public static bool ApplyWin11Backdrop(IntPtr hwnd, bool dark, int backdropType)
        {
            ApplyWin11Chrome(hwnd, dark);
            if (hwnd == IntPtr.Zero) return false;
            try
            {
                int bt = backdropType;
                int hr = DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, ref bt, 4);
                if (hr != 0) return false;
                var m = new MARGINS { Left = -1, Right = -1, Top = -1, Bottom = -1 };
                return DwmExtendFrameIntoClientArea(hwnd, ref m) == 0;
            }
            catch (Exception) { return false; }
        }

        public static string ClassName(IntPtr hwnd)
        {
            var sb = new StringBuilder(256);
            GetClassName(hwnd, sb, sb.Capacity);
            return sb.ToString();
        }

        public static string ForegroundProcessName()
        {
            try
            {
                IntPtr fg = GetForegroundWindow();
                if (fg == IntPtr.Zero) return "";
                uint pid;
                GetWindowThreadProcessId(fg, out pid);
                if (pid == 0) return "";
                using (var p = System.Diagnostics.Process.GetProcessById((int)pid))
                    return p.ProcessName ?? "";
            }
            catch (Exception) { return ""; }
        }

        public static string ScreenshotsFolder()
        {
            var id = new Guid("b7bede81-df94-4682-a7d8-57a52620b86f");
            IntPtr p;
            if (SHGetKnownFolderPath(id, 0, IntPtr.Zero, out p) == 0)
            {
                string path = Marshal.PtrToStringUni(p);
                Marshal.FreeCoTaskMem(p);
                return path;
            }
            return System.IO.Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), "Screenshots");
        }
    }

    /// Owns opt-in input hooks on the WPF message loop. Callbacks only detect and enqueue a gesture.
    sealed class InputTriggerHooks : IDisposable
    {
        readonly Native.HookProc keyboardProc, mouseProc;
        readonly Action enqueueQuickOpen;
        readonly System.Diagnostics.Stopwatch clock;
        IntPtr keyboard, mouse;
        DoubleTapModifierDetector detector;
        MouseTriggerOption sideButton;
        bool paused;

        public InputTriggerHooks(System.Diagnostics.Stopwatch clock, Action enqueueQuickOpen)
        {
            this.clock = clock;
            this.enqueueQuickOpen = enqueueQuickOpen;
            keyboardProc = OnKeyboard;
            mouseProc = OnMouse;
        }

        public bool SetModifier(DoubleTapModifier modifier)
        {
            if (modifier == DoubleTapModifier.None)
            {
                Remove(ref keyboard);
                detector = null;
                return true;
            }
            if (keyboard == IntPtr.Zero)
                keyboard = Install(Native.WH_KEYBOARD_LL, keyboardProc);
            if (keyboard == IntPtr.Zero) return false;
            detector = new DoubleTapModifierDetector(modifier);
            return true;
        }

        public bool SetMouseButton(MouseTriggerOption option)
        {
            if (option != MouseTriggerOption.XButton1 && option != MouseTriggerOption.XButton2)
            {
                Remove(ref mouse);
                sideButton = MouseTriggerOption.None;
                return true;
            }
            if (mouse == IntPtr.Zero)
                mouse = Install(Native.WH_MOUSE_LL, mouseProc);
            if (mouse == IntPtr.Zero) return false;
            sideButton = option;
            return true;
        }

        public void SetPaused(bool value)
        {
            paused = value;
            if (detector != null) detector.Cancel();
        }

        public void Dispose()
        {
            Remove(ref keyboard);
            Remove(ref mouse);
        }

        static IntPtr Install(int hook, Native.HookProc callback)
        {
            IntPtr handle = Native.SetWindowsHookEx(hook, callback, Native.GetModuleHandle(null), 0);
            if (handle == IntPtr.Zero) Trace.Write("input hook " + hook + " failed: " + Marshal.GetLastWin32Error());
            return handle;
        }

        static void Remove(ref IntPtr handle)
        {
            if (handle != IntPtr.Zero) Native.UnhookWindowsHookEx(handle);
            handle = IntPtr.Zero;
        }

        IntPtr OnKeyboard(int code, IntPtr message, IntPtr data)
        {
            if (code == 0 && detector != null)
            {
                var input = Marshal.PtrToStructure<Native.LowLevelKeyboardData>(data);
                if ((input.Flags & Native.LLKHF_INJECTED) != 0) detector.Cancel();
                else if (detector.Update((int)input.Key, (input.Flags & Native.LLKHF_UP) == 0, clock.Elapsed.TotalMilliseconds)
                    && !paused) enqueueQuickOpen();
            }
            return Native.CallNextHookEx(IntPtr.Zero, code, message, data);
        }

        IntPtr OnMouse(int code, IntPtr message, IntPtr data)
        {
            if (code == 0 && !paused && message.ToInt32() == Native.WM_XBUTTONDOWN)
            {
                var input = Marshal.PtrToStructure<Native.LowLevelMouseData>(data);
                uint button = input.MouseData >> 16;
                if ((input.Flags & Native.LLMHF_INJECTED) == 0 &&
                    ((button == 1 && sideButton == MouseTriggerOption.XButton1) ||
                     (button == 2 && sideButton == MouseTriggerOption.XButton2))) enqueueQuickOpen();
            }
            return Native.CallNextHookEx(IntPtr.Zero, code, message, data);
        }
    }
}
