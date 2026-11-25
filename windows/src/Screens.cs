using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using Forms = System.Windows.Forms;

namespace PolaClip
{
    /// Pixel and screen bookkeeping. The app is per monitor DPI aware (v2):
    /// everything outside a window (the pointer, screens, capture areas,
    /// card frames) is in device pixels, and each window turns them into its
    /// own WPF units with the scale of the screen it is on.
    static class Screens
    {
        public static void Init()
        {
            // The manifest already asks for this; the calls cover a stripped
            // manifest. WPF must also be told to follow DPI changes, before it
            // reads the switch with its first window.
            AppContext.SetSwitch("Switch.System.Windows.DoNotScaleForDpiChanges", false);
            try { if (Native.SetProcessDpiAwarenessContext(Native.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)) return; }
            catch (EntryPointNotFoundException) { }
            try { Native.SetProcessDpiAwareness(2); return; }
            catch (DllNotFoundException) { }
            catch (EntryPointNotFoundException) { }
            Native.SetProcessDPIAware();
        }

        /// Device pixels per WPF unit on the screen holding a point.
        public static double ScaleAt(System.Drawing.Point p)
        {
            try
            {
                var monitor = Native.MonitorFromPoint(new Native.POINT { X = p.X, Y = p.Y }, Native.MONITOR_DEFAULTTONEAREST);
                uint dx, dy;
                if (Native.GetDpiForMonitor(monitor, 0, out dx, out dy) == 0 && dx > 0) return dx / 96.0;
            }
            catch (DllNotFoundException) { }
            catch (EntryPointNotFoundException) { }
            using (var g = System.Drawing.Graphics.FromHwnd(IntPtr.Zero)) return g.DpiX / 96.0;
        }

        public static double ScaleOf(Forms.Screen s)
        {
            var b = s.Bounds;
            return ScaleAt(new System.Drawing.Point(b.X + b.Width / 2, b.Y + b.Height / 2));
        }

        public static Native.POINT Cursor()
        {
            Native.POINT p;
            Native.GetCursorPos(out p);
            return p;
        }

        public static Forms.Screen UnderPointer()
        {
            var p = Cursor();
            return Forms.Screen.FromPoint(new System.Drawing.Point(p.X, p.Y));
        }

        public static Rect ToRect(System.Drawing.Rectangle r)
        {
            return new Rect(r.X, r.Y, r.Width, r.Height);
        }

        /// The top strip of a screen that plays the part of the Mac menu bar:
        /// the taskbar when it sits at the top, otherwise the very top edge
        /// you push the pointer against.
        public static System.Drawing.Rectangle TopBand(Forms.Screen s)
        {
            int h = s.WorkingArea.Top - s.Bounds.Top;
            if (h < 2) h = 2;
            return new System.Drawing.Rectangle(s.Bounds.X, s.Bounds.Y, s.Bounds.Width, h);
        }
    }

    /// A borderless window placed by device pixels. It draws at the scale of
    /// the screen it is on, even when that differs from the one WPF last saw:
    /// a hidden window moved across screens does not always hear about it.
    class ScreenWindow : Window
    {
        /// Where the window is, in device pixels.
        public System.Drawing.Rectangle PixelBounds;
        /// Device pixels per unit of this window's content.
        public double Scale = 1;
        IntPtr hwnd;

        public ScreenWindow()
        {
            DpiChanged += delegate
            {
                // WPF resizes to the size Windows suggests; put it back.
                Dispatcher.BeginInvoke(new Action(delegate { if (!PixelBounds.IsEmpty) Place(PixelBounds); }));
            };
        }

        /// The width of the content, in its own units.
        public double DipWidth { get { return PixelBounds.Width / Scale; } }

        public void Place(System.Drawing.Rectangle px)
        {
            PixelBounds = px;
            Scale = Screens.ScaleAt(new System.Drawing.Point(px.X + px.Width / 2, px.Y + px.Height / 2));
            if (hwnd == IntPtr.Zero) hwnd = new WindowInteropHelper(this).EnsureHandle();
            const uint flags = Native.SWP_NOZORDER | Native.SWP_NOACTIVATE;
            Native.SetWindowPos(hwnd, IntPtr.Zero, px.X, px.Y, px.Width, px.Height, flags);
            // Landing on a screen with another DPI resizes the window on the way.
            Native.RECT r;
            if (Native.GetWindowRect(hwnd, out r) && (r.Left != px.X || r.Top != px.Y || r.Right != px.Right || r.Bottom != px.Bottom))
                Native.SetWindowPos(hwnd, IntPtr.Zero, px.X, px.Y, px.Width, px.Height, flags);
            var root = Content as FrameworkElement;
            if (root == null) return;
            double f = Scale / VisualTreeHelper.GetDpi(this).DpiScaleX;
            var current = root.LayoutTransform as ScaleTransform;
            if (Math.Abs((current == null ? 1 : current.ScaleX) - f) < 0.001) return;
            root.LayoutTransform = Math.Abs(f - 1) < 0.001 ? null : new ScaleTransform(f, f);
        }

        /// A point in device pixels, in this window's content units.
        public Point ToLocal(Native.POINT p)
        {
            return new Point((p.X - PixelBounds.X) / Scale, (p.Y - PixelBounds.Y) / Scale);
        }

        /// A rectangle in this window's content units, in device pixels.
        public Rect ToScreen(Rect r)
        {
            return new Rect(PixelBounds.X + r.X * Scale, PixelBounds.Y + r.Y * Scale, r.Width * Scale, r.Height * Scale);
        }
    }
}
