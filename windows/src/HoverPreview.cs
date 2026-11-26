using System;
using System.Collections.Generic;
using System.Linq;

namespace PolaClip
{
    sealed class RectD
    {
        public double X, Y, Width, Height;
        public RectD() { }
        public RectD(double x, double y, double width, double height) { X = x; Y = y; Width = width; Height = height; }
        public double Left { get { return X; } }
        public double Top { get { return Y; } }
        public double Right { get { return X + Width; } }
        public double Bottom { get { return Y + Height; } }
        public bool Contains(PointD p) { return p.X >= Left && p.X <= Right && p.Y >= Top && p.Y <= Bottom; }
        public bool Equals(RectD other) { return other != null && X == other.X && Y == other.Y && Width == other.Width && Height == other.Height; }
    }

    sealed class PointD { public double X, Y; public PointD(double x, double y) { X = x; Y = y; } }
    sealed class SizeD { public double Width, Height; public SizeD(double width, double height) { Width = width; Height = height; } }

    static class HoverPreviewGeometry
    {
        public const double Inset = 12;
        public static RectD VisibleFrame(PointD point, RectD panelFrame, IEnumerable<RectD> screens)
        {
            var list = (screens ?? Enumerable.Empty<RectD>()).ToList();
            RectD hit = list.FirstOrDefault(r => r.Contains(point));
            if (hit != null) return hit;
            double best = 0; RectD selected = list.Count == 0 ? panelFrame : list[0];
            foreach (RectD r in list) { double area = IntersectionArea(r, panelFrame); if (area > best) { best = area; selected = r; } }
            return selected;
        }
        public static RectD Clamp(RectD frame, RectD visibleFrame)
        {
            double maxW = Math.Max(0, visibleFrame.Width - Inset * 2), maxH = Math.Max(0, visibleFrame.Height - Inset * 2);
            double w = Math.Min(frame.Width, maxW), h = Math.Min(frame.Height, maxH);
            double x = Math.Max(visibleFrame.Left + Inset, Math.Min(frame.X, visibleFrame.Right - Inset - w));
            double y = Math.Max(visibleFrame.Top + Inset, Math.Min(frame.Y, visibleFrame.Bottom - Inset - h));
            return new RectD(x, y, w, h);
        }
        public static RectD TopFrame(SizeD size, double cardMidX, double trayBottomY, RectD visibleFrame)
        { return Clamp(new RectD(cardMidX - size.Width / 2, trayBottomY + 10, size.Width, size.Height), visibleFrame); }
        public static RectD SideFrame(SizeD size, RectD panelFrame, bool leftSide, double pointerY, RectD visibleFrame)
        { return Clamp(new RectD(leftSide ? panelFrame.Right + Inset : panelFrame.Left - Inset - size.Width, pointerY - size.Height / 2, size.Width, size.Height), visibleFrame); }
        static double IntersectionArea(RectD a, RectD b)
        { double x = Math.Max(0, Math.Min(a.Right, b.Right) - Math.Max(a.Left, b.Left)); double y = Math.Max(0, Math.Min(a.Bottom, b.Bottom) - Math.Max(a.Top, b.Top)); return x * y; }
    }

    // HoverPreviewWindow is defined in the WPF UI compilation unit (DrawerWindow.cs).
}
