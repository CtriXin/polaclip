using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;

namespace PolaClip
{
    /// Exact industrial-design geometry for the right-hand Polaroid camera silhouette,
    /// horizontal Fresnel xenon flash lamp, sculpted 6-blade optical lens barrel, and bottom film slot.
    /// Mirrors macOS `PolaroidOptics` in TopTray.swift 1:1.
    struct PolaroidOptics
    {
        public double Width;
        public double Height;
        public double H;
        public double LensDiam;
        public double TrailingPad;
        public Point LensCenter;
        public Size FlashSize;
        public Point FlashCenter;
        public double FlashLeftX;
        public double ViewfinderSize;
        public Point ViewfinderCenter;
        public double SlotWidth;
        public Point SlotCenter;

        public static PolaroidOptics Compute(double width, double height)
        {
            var o = new PolaroidOptics();
            o.Width = Math.Max(160.0, width);
            o.Height = Math.Max(120.0, height);
            o.H = Math.Max(140.0, o.Height);
            o.LensDiam = Math.Round(o.H * 0.745);
            o.TrailingPad = Math.Max(56.0, Math.Round(o.H * 0.27));
            o.LensCenter = new Point(
                o.Width - o.TrailingPad - o.LensDiam * 0.5,
                Math.Round(o.H * 0.425));
            o.FlashSize = new Size(
                Math.Max(46.0, Math.Round(o.LensDiam * 0.45)),
                Math.Max(20.0, Math.Round(o.LensDiam * 0.205)));
            o.FlashCenter = new Point(
                o.LensCenter.X - Math.Round(o.LensDiam * 0.93),
                o.LensCenter.Y - Math.Round(o.LensDiam * 0.145));
            o.FlashLeftX = o.FlashCenter.X - o.FlashSize.Width * 0.5;
            o.ViewfinderSize = Math.Max(16.0, Math.Round(o.LensDiam * 0.155));
            o.ViewfinderCenter = new Point(
                o.FlashCenter.X - o.FlashSize.Width * 0.10 + 6.0,
                o.LensCenter.Y + Math.Round(o.LensDiam * 0.185));
            o.SlotWidth = Math.Max(106.0, Math.Round(o.LensDiam * 0.94));
            o.SlotCenter = new Point(
                o.LensCenter.X - Math.Round(o.LensDiam * 0.56),
                o.H - 13.0);
            return o;
        }
    }

    /// Multi-layer Gaussian-blurred, 2x-supersampled offscreen-baked (`RenderTargetBitmap`) ceramic Polaroid camera chassis.
    /// Matches macOS `PolaroidBodyEtch` optical softness:
    /// - Layer 1 (Blur 0.7): sculpted shoulder contour, Fresnel flash, viewfinder, 128 milled knurling grooves, film slot
    /// - Layer 2 (Blur 1.3): frosted 6-blade wide-arc optical iris & pearl pupil clipped inside glass well
    /// - Layer 3 (Blur 5.8): dreamy frosted-glass dome upper-left sheen + luminous crescent highlight + lower-right bounce
    /// - Layer 4 (Blur 4.0): velvety recessed inner glass cavity shadow ring + soft grounding rim
    /// - Layer 5 (Crisp 0): curved `POLACLIP LENS` / `f/2.8 · · 28mm` barrel typography & debossed `PolaClip` bottom-right stamp
    /// Baked once per cache key into a frozen GPU texture -> zero per-frame WPF visual tree or blur cost.
    static class PolaroidChassis
    {
        sealed class CacheEntry
        {
            public BitmapSource Bitmap;
            public long LastTick;
        }

        static readonly Dictionary<string, CacheEntry> cache = new Dictionary<string, CacheEntry>(StringComparer.Ordinal);
        static long lruClock;
        const int MaxCacheEntries = 24;

        public static BitmapSource RenderCached(
            double width,
            double height,
            bool dark,
            bool lensCapClosed,
            bool flashPulse,
            double cardsOccupiedWidth,
            bool showSpec,
            int itemCount,
            int limit,
            double dpiScale)
        {
            int w = Math.Max(160, (int)Math.Round(width));
            int h = Math.Max(120, (int)Math.Round(height));
            // Always supersample at >= 2.0x so curves, knurling, and curved typography are razor-silky even on 100% DPI screens.
            double scale = Math.Max(2.0, dpiScale > 0.5 && dpiScale <= 4.0 ? dpiScale : 2.0);
            var optics = PolaroidOptics.Compute(w, h);
            bool flashOccluded = cardsOccupiedWidth > 0 && cardsOccupiedWidth >= optics.FlashLeftX - 16;
            bool lensOccluded = cardsOccupiedWidth > 0 && cardsOccupiedWidth >= (optics.LensCenter.X - optics.LensDiam * 0.48);
            int occBucket = lensOccluded ? 2 : (flashOccluded ? 1 : 0);

            string key = w.ToString(CultureInfo.InvariantCulture) + "x" + h.ToString(CultureInfo.InvariantCulture)
                + "|" + (dark ? "D" : "L")
                + "|" + (lensCapClosed ? "S" : "O")
                + "|" + (flashPulse ? "F" : "N")
                + "|" + occBucket.ToString(CultureInfo.InvariantCulture)
                + "|" + (showSpec ? (itemCount.ToString(CultureInfo.InvariantCulture) + "/" + limit.ToString(CultureInfo.InvariantCulture)) : "NS")
                + "|" + Math.Round(scale * 100).ToString(CultureInfo.InvariantCulture);

            CacheEntry hit;
            if (cache.TryGetValue(key, out hit) && hit != null && hit.Bitmap != null)
            {
                hit.LastTick = ++lruClock;
                return hit.Bitmap;
            }

            BitmapSource bmp = RenderBitmap(w, h, optics, dark, lensCapClosed, flashPulse, flashOccluded, lensOccluded, showSpec, itemCount, limit, scale);
            if (cache.Count >= MaxCacheEntries)
                EvictOldest();
            cache[key] = new CacheEntry { Bitmap = bmp, LastTick = ++lruClock };
            return bmp;
        }

        static void EvictOldest()
        {
            string oldestKey = null;
            long oldestTick = long.MaxValue;
            foreach (var kv in cache)
            {
                if (kv.Value.LastTick < oldestTick)
                {
                    oldestTick = kv.Value.LastTick;
                    oldestKey = kv.Key;
                }
            }
            if (oldestKey != null) cache.Remove(oldestKey);
        }

        static Color InkColor(bool dark)
        {
            return dark ? Colors.White : Color.FromRgb(0x57, 0x69, 0x66); // Soft celadon-graphite ink
        }

        static Color Alpha(Color c, double a)
        {
            double clamped = Math.Max(0.0, Math.Min(1.0, a));
            return Color.FromArgb((byte)Math.Round(clamped * 255.0), c.R, c.G, c.B);
        }

        static BitmapSource RenderBitmap(
            double w, double h, PolaroidOptics optics,
            bool dark, bool lensCapClosed, bool flashPulse,
            bool flashOccluded, bool lensOccluded,
            bool showSpec, int itemCount, int limit, double dpiScale)
        {
            double chassisOpacity = lensOccluded ? 0.30 : (flashOccluded ? 0.62 : 1.0);
            double flashOpacity = flashOccluded ? 0.16 : 1.0;
            double irisOpen = lensCapClosed ? 0.0 : (flashPulse ? 0.36 : 1.0);
            Color ink = InkColor(dark);
            double glassR = optics.LensDiam * 0.323;

            var rootVisual = new DrawingVisual();
            rootVisual.Clip = new RectangleGeometry(new Rect(0, 0, w, h));

            // Layer 1: Camera shoulder, Fresnel flash, viewfinder, outer lens barrel & 128 milled knurling grooves, film slot (soft 0.7px feather)
            var bodyVisual = new DrawingVisual();
            bodyVisual.Effect = new BlurEffect { Radius = 0.7, KernelType = KernelType.Gaussian };
            using (DrawingContext dc = bodyVisual.RenderOpen())
            {
                dc.PushOpacity(chassisOpacity);
                DrawCameraShoulder(dc, optics, w, h, dark, ink);
                DrawLensBarrelOuter(dc, optics.LensCenter, optics.LensDiam, dark, ink);
                DrawFilmEjectionSlot(dc, optics.SlotCenter, optics.SlotWidth, dark, ink);
                dc.Pop();

                dc.PushOpacity(flashOpacity);
                DrawFresnelFlash(dc, optics.FlashCenter, optics.FlashSize, dark, ink, flashPulse && !flashOccluded, flashOccluded);
                DrawViewfinderAndTimer(dc, optics.ViewfinderCenter, optics.ViewfinderSize, dark, ink);
                dc.Pop();
            }
            rootVisual.Children.Add(bodyVisual);

            // Layer 2: Frosted optical glass cavity + calm 6-blade circular-arc iris (soft 1.3px optical veil)
            var irisVisual = new DrawingVisual();
            irisVisual.Opacity = chassisOpacity;
            irisVisual.Clip = new EllipseGeometry(optics.LensCenter, glassR, glassR);
            irisVisual.Effect = new BlurEffect { Radius = 1.3, KernelType = KernelType.Gaussian };
            using (DrawingContext dc = irisVisual.RenderOpen())
            {
                DrawOpticalIrisLayer(dc, optics.LensCenter, glassR, irisOpen, dark, ink);
            }
            rootVisual.Children.Add(irisVisual);

            // Layer 3: Dreamy Frosted-Glass Dome Reflection (broad upper-left wash + crescent sheen + lower-right bounce, soft 5.8px Gaussian bloom!)
            var domeVisual = new DrawingVisual();
            domeVisual.Opacity = chassisOpacity;
            domeVisual.Clip = new EllipseGeometry(optics.LensCenter, glassR, glassR);
            domeVisual.Effect = new BlurEffect { Radius = 5.8, KernelType = KernelType.Gaussian };
            using (DrawingContext dc = domeVisual.RenderOpen())
            {
                DrawGlassDomeSheenLayer(dc, optics.LensCenter, glassR, irisOpen, dark);
            }
            rootVisual.Children.Add(domeVisual);

            // Layer 4: Velvety recessed inner glass cavity shadow ring (4.0px Gaussian depth) + subtle matte grounding rim (0.9px)
            var wellShadowVisual = new DrawingVisual();
            wellShadowVisual.Opacity = chassisOpacity;
            wellShadowVisual.Clip = new EllipseGeometry(optics.LensCenter, glassR, glassR);
            wellShadowVisual.Effect = new BlurEffect { Radius = 4.0, KernelType = KernelType.Gaussian };
            using (DrawingContext dc = wellShadowVisual.RenderOpen())
            {
                var wellRim = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
                if (dark)
                {
                    wellRim.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.48), 0.0));
                    wellRim.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.16), 1.0));
                }
                else
                {
                    wellRim.GradientStops.Add(new GradientStop(Alpha(ink, 0.34), 0.0));
                    wellRim.GradientStops.Add(new GradientStop(Alpha(ink, 0.11), 0.48));
                    wellRim.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.65), 1.0));
                }
                dc.DrawEllipse(null, new Pen(wellRim, 3.8), optics.LensCenter, glassR - 1.5, glassR - 1.5);
            }
            rootVisual.Children.Add(wellShadowVisual);

            var wellRimVisual = new DrawingVisual();
            wellRimVisual.Opacity = chassisOpacity;
            wellRimVisual.Effect = new BlurEffect { Radius = 0.9, KernelType = KernelType.Gaussian };
            using (DrawingContext dc = wellRimVisual.RenderOpen())
            {
                var groundRim = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
                if (dark)
                {
                    groundRim.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.16), 0.0));
                    groundRim.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.05), 1.0));
                }
                else
                {
                    groundRim.GradientStops.Add(new GradientStop(Alpha(ink, 0.28), 0.0));
                    groundRim.GradientStops.Add(new GradientStop(Alpha(ink, 0.12), 0.5));
                    groundRim.GradientStops.Add(new GradientStop(Alpha(ink, 0.20), 1.0));
                }
                dc.DrawEllipse(null, new Pen(groundRim, 1.05), optics.LensCenter, glassR, glassR);
            }
            rootVisual.Children.Add(wellRimVisual);

            // Layer 5: Crisp unblurred curved barrel lettering, secret-vault closed eye, and bottom-right PolaClip watermark
            var crispVisual = new DrawingVisual();
            using (DrawingContext dc = crispVisual.RenderOpen())
            {
                dc.PushOpacity(chassisOpacity);
                DrawArcText(dc, "POLACLIP LENS", optics.LensCenter, optics.LensDiam * 0.460, -90.0, 4.35, false, Math.Max(6.8, optics.LensDiam * 0.044), Alpha(ink, dark ? 0.36 : 0.48), dpiScale);
                DrawArcText(dc, lensCapClosed ? "ENCRYPT · E2EE" : "f/2.8 · · 28mm", optics.LensCenter, optics.LensDiam * 0.416, 90.0, 4.15, true, Math.Max(6.4, optics.LensDiam * 0.041), Alpha(ink, dark ? 0.32 : 0.44), dpiScale);
                if (irisOpen < 0.25)
                    DrawClosedEyeEmblem(dc, optics.LensCenter, glassR, irisOpen, dark, ink);
                dc.Pop();

                if (showSpec)
                {
                    dc.PushOpacity(lensOccluded ? 0.45 : 1.0);
                    DrawBottomRightStamp(dc, w, h, dark, ink, lensCapClosed, itemCount, limit, dpiScale);
                    dc.Pop();
                }
            }
            rootVisual.Children.Add(crispVisual);

            int pxW = Math.Max(1, (int)Math.Ceiling(w * dpiScale));
            int pxH = Math.Max(1, (int)Math.Ceiling(h * dpiScale));
            double dpi = 96.0 * dpiScale;
            var rtb = new RenderTargetBitmap(pxW, pxH, dpi, dpi, PixelFormats.Pbgra32);
            rtb.Render(rootVisual);
            rtb.Freeze();
            return rtb;
        }

        // ------------------------------------------------------------------ 1. Camera Shoulder Silhouette

        static void DrawCameraShoulder(DrawingContext dc, PolaroidOptics optics, double w, double h, bool dark, Color ink)
        {
            double topY = Math.Max(8.0, optics.LensCenter.Y - optics.LensDiam * 0.58);
            double leftX = Math.Max(18.0, optics.FlashLeftX - optics.LensDiam * 0.42);
            double cornerR = Math.Min(78.0, optics.LensDiam * 0.56);
            double endX = w - 12.0;
            double bottomY = h - 4.0;

            var pts = new List<Point>(64);
            double climbEndY = topY + cornerR;
            int climbSteps = 12;
            for (int i = 0; i < climbSteps; i++)
            {
                double t = (double)i / climbSteps;
                pts.Add(new Point(leftX, bottomY + (climbEndY - bottomY) * t));
            }
            int arcSteps = 22;
            for (int i = 0; i <= arcSteps; i++)
            {
                double t = (double)i / arcSteps;
                double a = Math.PI + t * (Math.PI * 0.5);
                pts.Add(new Point(leftX + cornerR + Math.Cos(a) * cornerR, topY + cornerR + Math.Sin(a) * cornerR));
            }
            int topSteps = 22;
            double topStartX = leftX + cornerR;
            for (int i = 1; i <= topSteps; i++)
            {
                double t = (double)i / topSteps;
                pts.Add(new Point(topStartX + (endX - topStartX) * t, topY));
            }

            var widths = new double[pts.Count];
            var innerPts = new List<Point>(pts.Count);
            var innerWidths = new double[pts.Count];
            for (int i = 0; i < pts.Count; i++)
            {
                double u = (double)i / Math.Max(1, pts.Count - 1);
                double fadeIn = Math.Min(1.0, u / 0.22);
                double fadeOut = Math.Min(1.0, (1.0 - u) / 0.26);
                double elbowSwell = 0.72 + 0.28 * Math.Exp(-Math.Pow((u - 0.36) / 0.20, 2));
                double breath = 0.92 + 0.08 * Math.Sin(u * 11.0 + 0.6);
                double wVal = 1.55 * Math.Pow(fadeIn * fadeOut, 0.68) * elbowSwell * breath;
                widths[i] = wVal;
                innerWidths[i] = wVal * 0.85;
                innerPts.Add(new Point(pts[i].X + 1.2, pts[i].Y + 1.2));
            }

            var hlBrush = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(leftX, bottomY),
                EndPoint = new Point(endX, topY)
            };
            hlBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.0), 0.0));
            hlBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, dark ? 0.09 : 0.72), 0.32));
            hlBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, dark ? 0.05 : 0.42), 0.68));
            hlBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.0), 1.0));
            FillRibbon(dc, innerPts, innerWidths, hlBrush);

            var mainBrush = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(leftX, bottomY),
                EndPoint = new Point(endX, topY)
            };
            mainBrush.GradientStops.Add(new GradientStop(Alpha(ink, 0.0), 0.0));
            mainBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.28 : 0.32), 0.30));
            mainBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.22 : 0.24), 0.66));
            mainBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.04 : 0.05), 1.0));
            FillRibbon(dc, pts, widths, mainBrush);
        }

        // ------------------------------------------------------------------ 2. Fresnel Xenon Flash Lamp

        static void DrawFresnelFlash(DrawingContext dc, Point center, Size sz, bool dark, Color ink, bool firing, bool occluded)
        {
            var rect = new Rect(center.X - sz.Width * 0.5, center.Y - sz.Height * 0.5, sz.Width, sz.Height);
            double cr = 6.5;

            if (firing)
            {
                var bloom = new RadialGradientBrush { Center = new Point(0.5, 0.5), GradientOrigin = new Point(0.5, 0.5), RadiusX = 0.5, RadiusY = 0.5 };
                bloom.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0xFF, 0xFA, 0xE8), 0.88), 0.0));
                bloom.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0xFF, 0xEA, 0xC6), 0.36), 0.52));
                bloom.GradientStops.Add(new GradientStop(Colors.Transparent, 1.0));
                dc.DrawEllipse(bloom, null, center, sz.Width * 0.95, sz.Height * 1.3);
            }

            var wellBrush = new LinearGradientBrush { StartPoint = new Point(0.5, 0), EndPoint = new Point(0.5, 1) };
            if (dark)
            {
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.Black, firing ? 0.05 : 0.32), 0.0));
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, firing ? 0.65 : 0.07), 0.52));
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, firing ? 0.32 : 0.03), 1.0));
            }
            else
            {
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.095), 0.0));
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.032), 0.55));
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.42), 1.0));
            }
            dc.DrawRoundedRectangle(wellBrush, null, rect, cr, cr);

            if (!occluded)
            {
                var glow = new RadialGradientBrush { Center = new Point(0.5, 0.48), GradientOrigin = new Point(0.5, 0.48), RadiusX = 0.5, RadiusY = 0.5 };
                if (firing)
                {
                    glow.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0xFF, 0xFA, 0xEB), 0.96), 0.0));
                    glow.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0xFF, 0xE3, 0xB8), 0.44), 0.55));
                    glow.GradientStops.Add(new GradientStop(Colors.Transparent, 1.0));
                }
                else
                {
                    glow.GradientStops.Add(new GradientStop(Alpha(Colors.White, dark ? 0.24 : 0.92), 0.0));
                    glow.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0xFA, 0xFC, 0xF7), dark ? 0.08 : 0.32), 0.58));
                    glow.GradientStops.Add(new GradientStop(Colors.Transparent, 1.0));
                }
                dc.DrawEllipse(glow, null, new Point(center.X, center.Y - 0.5), rect.Width * 0.44, rect.Height * 0.46);
            }

            int ribCount = 18;
            double insetX = 5.0;
            double usableW = Math.Max(10.0, rect.Width - insetX * 2.0);
            for (int i = 0; i < ribCount; i++)
            {
                double u = (double)i / Math.Max(1, ribCount - 1);
                double x = rect.Left + insetX + usableW * u;
                double org = Math.Sin(i * 1.43 + 0.4) * 0.55 + Math.Cos(i * 3.17) * 0.45;
                double centerLight = Math.Exp(-Math.Pow((u - 0.50) / 0.28, 2));
                double topPad = 2.2 + Math.Max(0.0, org) * 1.6;
                double botPad = 2.4 + Math.Max(0.0, -org) * 1.8;
                double orgNorm = 0.5 + 0.5 * org;
                double ribWidth = 0.42 + 0.52 * orgNorm * (1.0 - 0.35 * centerLight);
                double baseAlpha = dark ? (firing ? 0.26 : 0.19) : (firing ? 0.05 : 0.18);
                double ribAlpha = baseAlpha * (0.42 + 0.58 * (1.0 - centerLight * 0.65)) * (0.68 + 0.32 * orgNorm);

                Point p1 = new Point(x, rect.Top + topPad);
                Point p2 = new Point(x, rect.Bottom - botPad);
                var ribBrush = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = p1, EndPoint = p2 };
                ribBrush.GradientStops.Add(new GradientStop(Alpha(ink, ribAlpha * 0.18), 0.0));
                ribBrush.GradientStops.Add(new GradientStop(Alpha(ink, ribAlpha), 0.36));
                ribBrush.GradientStops.Add(new GradientStop(Alpha(ink, ribAlpha * 0.80), 0.72));
                ribBrush.GradientStops.Add(new GradientStop(Alpha(ink, ribAlpha * 0.12), 1.0));
                dc.DrawLine(new Pen(ribBrush, ribWidth) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, p1, p2);

                Point b1 = new Point(x + 0.9, rect.Top + topPad + 0.8);
                Point b2 = new Point(x + 0.9, rect.Bottom - botPad - 0.8);
                var bBrush = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = b1, EndPoint = b2 };
                bBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.0), 0.0));
                bBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, (dark ? 0.14 : 0.62) * (0.45 + 0.55 * centerLight)), 0.5));
                bBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.0), 1.0));
                dc.DrawLine(new Pen(bBrush, 0.65) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, b1, b2);
            }

            var topLipBrush = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(rect.Left, rect.Top),
                EndPoint = new Point(rect.Right, rect.Bottom)
            };
            topLipBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.30 : 0.24), 0.0));
            topLipBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.10 : 0.06), 1.0));
            FillOpenRoundedRectRibbon(dc, rect, cr, 0.66, 1.34, 1.35, topLipBrush);

            var botRect = new Rect(rect.X + 0.4, rect.Y + 0.5, rect.Width, rect.Height);
            FillOpenRoundedRectRibbon(dc, botRect, cr, 0.22, 0.60, 1.15, new SolidColorBrush(Alpha(Colors.White, dark ? 0.14 : 0.82)));
        }

        // ------------------------------------------------------------------ 3. Viewfinder & Self-Timer Dimple

        static void DrawViewfinderAndTimer(DrawingContext dc, Point center, double vf, bool dark, Color ink)
        {
            double dotD = Math.Max(5.5, Math.Round(vf * 0.28));
            double gap = Math.Max(6.5, Math.Round(vf * 0.44));
            double totalW = vf + gap + dotD;
            double leftX = center.X - totalW * 0.5;
            var rect = new Rect(leftX, center.Y - vf * 0.5, vf, vf);
            double cr = Math.Max(4.5, Math.Round(vf * 0.27));

            var wellBrush = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
            if (dark)
            {
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.24), 0.0));
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.05), 1.0));
            }
            else
            {
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.052), 0.0));
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.014), 0.5));
                wellBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.45), 1.0));
            }
            dc.DrawRoundedRectangle(wellBrush, null, rect, cr, cr);

            var edgeBrush = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(rect.Left, rect.Top),
                EndPoint = new Point(rect.Right, rect.Bottom)
            };
            edgeBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.30 : 0.23), 0.0));
            edgeBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.12 : 0.08), 1.0));
            FillOpenRoundedRectRibbon(dc, rect, cr, 0.62, 1.38, 1.25, edgeBrush);

            var catchRect = new Rect(rect.X + 0.45, rect.Y + 0.45, rect.Width, rect.Height);
            FillOpenRoundedRectRibbon(dc, catchRect, cr, 0.24, 0.60, 1.05, new SolidColorBrush(Alpha(Colors.White, dark ? 0.14 : 0.78)));

            Point dotCenter = new Point(rect.Right + gap + dotD * 0.5, center.Y);
            var dotFill = new RadialGradientBrush { Center = new Point(0.38, 0.38), GradientOrigin = new Point(0.38, 0.38), RadiusX = 0.65, RadiusY = 0.65 };
            if (dark)
            {
                dotFill.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.32), 0.0));
                dotFill.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.06), 1.0));
            }
            else
            {
                dotFill.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.09), 0.0));
                dotFill.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.025), 1.0));
            }
            dc.DrawEllipse(dotFill, null, dotCenter, dotD * 0.5, dotD * 0.5);
            FillTaperedArcRibbon(dc, dotCenter, dotD * 0.5, 130, 350, 1.0, 0.0, new SolidColorBrush(Alpha(ink, dark ? 0.30 : 0.22)), 0.0, 20);
            FillTaperedArcRibbon(dc, dotCenter, dotD * 0.5 + 0.45, 14, 112, 0.85, 0.0, new SolidColorBrush(Alpha(Colors.White, dark ? 0.14 : 0.78)), 0.0, 14);
        }

        // ------------------------------------------------------------------ 4. Outer Lens Barrel + 128 Milled Knurling Grooves

        static void DrawLensBarrelOuter(DrawingContext dc, Point center, double d, bool dark, Color ink)
        {
            double outerR = d * 0.486;
            double stepR = d * 0.456;
            double tickOuterR = d * 0.438;
            double tickInnerR = d * 0.388;
            double midBezelR = d * 0.372;

            var ao = new RadialGradientBrush { Center = new Point(0.5, 0.5), GradientOrigin = new Point(0.5, 0.5), RadiusX = 0.5, RadiusY = 0.5 };
            ao.GradientStops.Add(new GradientStop(Alpha(dark ? Colors.Black : ink, dark ? 0.22 : 0.07), 0.74));
            ao.GradientStops.Add(new GradientStop(Alpha(dark ? Colors.Black : ink, dark ? 0.07 : 0.025), 0.88));
            ao.GradientStops.Add(new GradientStop(Colors.Transparent, 1.0));
            dc.DrawEllipse(ao, null, new Point(center.X + 2.5, center.Y + 3.5), outerR * 1.08, outerR * 1.08);

            var outerBrush = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(center.X - outerR, center.Y - outerR),
                EndPoint = new Point(center.X + outerR, center.Y + outerR)
            };
            outerBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.07 : 0.06), 0.0));
            outerBrush.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.19 : 0.17), 1.0));
            FillTaperedArcRibbon(dc, center, outerR, -46, 226, 1.35, 0.0, outerBrush, 0.26, 72);

            FillTaperedArcRibbon(dc, center, stepR, 142, 234, 0.95, 0.0, new SolidColorBrush(Alpha(ink, dark ? 0.12 : 0.11)), 0.20, 32);
            var stepBrush2 = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(center.X, center.Y - stepR),
                EndPoint = new Point(center.X + stepR, center.Y + stepR)
            };
            stepBrush2.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.06 : 0.05), 0.0));
            stepBrush2.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.18 : 0.15), 1.0));
            FillTaperedArcRibbon(dc, center, stepR, -38, 122, 1.10, 0.0, stepBrush2, 0.20, 42);

            const int tickCount = 128;
            for (int i = 0; i < tickCount; i++)
            {
                double deg = i * (360.0 / tickCount);
                if ((deg >= 232 && deg <= 308) || (deg >= 56 && deg <= 124)) continue;

                double distTop = Math.Min(Math.Abs(deg - 232), Math.Abs(deg - 308));
                double distBot = Math.Min(Math.Abs(deg - 56), Math.Abs(deg - 124));
                double windowFade = Math.Min(1.0, Math.Min(distTop, distBot) / 18.0);

                double rad = deg * Math.PI / 180.0;
                double lightFacing = Math.Cos((deg + 132.0) * Math.PI / 180.0);
                double shadowFactor = 0.28 + 0.72 * Math.Pow(Math.Max(0.0, 0.5 - 0.5 * lightFacing), 0.85);
                double grazingFactor = 0.58 + 0.42 * Math.Abs(Math.Sin((deg + 132.0) * Math.PI / 180.0));

                double orgA = Math.Sin(i * 0.87 + 0.3);
                double orgB = Math.Cos(i * 2.19 - 0.5);
                double orgC = Math.Sin(i * 4.71 + 1.1);
                double cluster = 0.5 + 0.5 * (orgA * 0.48 + orgB * 0.34 + orgC * 0.18);

                double alpha = 0.26 * windowFade * shadowFactor * grazingFactor * (0.30 + 0.70 * cluster);
                if (alpha <= 0.015) continue;

                double lw = 0.38 + 0.72 * cluster * (0.38 + 0.62 * shadowFactor);
                double spanScale = 0.68 + 0.32 * windowFade * (0.74 + 0.26 * cluster);
                double midR = (tickOuterR + tickInnerR) * 0.5;
                double halfSpan = (tickOuterR - tickInnerR) * 0.5 * spanScale;
                double r1 = midR - halfSpan + orgB * 1.05;
                double r2 = midR + halfSpan + orgC * 0.90;

                Point p1 = new Point(center.X + Math.Cos(rad) * r1, center.Y + Math.Sin(rad) * r1);
                Point p2 = new Point(center.X + Math.Cos(rad) * r2, center.Y + Math.Sin(rad) * r2);
                var gBrush = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = p1, EndPoint = p2 };
                gBrush.GradientStops.Add(new GradientStop(Alpha(ink, alpha * 0.30), 0.0));
                gBrush.GradientStops.Add(new GradientStop(Alpha(ink, alpha), 0.5));
                gBrush.GradientStops.Add(new GradientStop(Alpha(ink, alpha * 0.38), 1.0));
                dc.DrawLine(new Pen(gBrush, lw) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, p1, p2);
            }

            var midFill = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
            if (dark)
            {
                midFill.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.06), 0.0));
                midFill.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.18), 1.0));
            }
            else
            {
                midFill.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.54), 0.0));
                midFill.GradientStops.Add(new GradientStop(Alpha(ink, 0.07), 1.0));
            }
            dc.DrawEllipse(midFill, null, center, midBezelR, midBezelR);

            var mb1 = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(center.X - midBezelR, center.Y + midBezelR * 0.4),
                EndPoint = new Point(center.X + midBezelR * 0.6, center.Y - midBezelR)
            };
            mb1.GradientStops.Add(new GradientStop(Alpha(ink, 0.08), 0.0));
            mb1.GradientStops.Add(new GradientStop(Alpha(ink, 0.22), 0.5));
            mb1.GradientStops.Add(new GradientStop(Alpha(ink, 0.07), 1.0));
            FillTaperedArcRibbon(dc, center, midBezelR, 152, 322, 1.50, 0.0, mb1, 0.18, 48);

            var mb2 = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                StartPoint = new Point(center.X + midBezelR, center.Y - midBezelR * 0.2),
                EndPoint = new Point(center.X - midBezelR * 0.4, center.Y + midBezelR)
            };
            mb2.GradientStops.Add(new GradientStop(Alpha(ink, 0.07), 0.0));
            mb2.GradientStops.Add(new GradientStop(Alpha(ink, 0.24), 0.5));
            mb2.GradientStops.Add(new GradientStop(Alpha(ink, 0.08), 1.0));
            FillTaperedArcRibbon(dc, center, midBezelR, -14, 130, 1.65, 0.0, mb2, 0.18, 44);
        }

        // ------------------------------------------------------------------ 5. Frosted 6-Blade Optical Iris Layer

        static void DrawOpticalIrisLayer(DrawingContext dc, Point center, double glassR, double open, bool dark, Color ink)
        {
            var cavity = new RadialGradientBrush { Center = new Point(0.42, 0.40), GradientOrigin = new Point(0.42, 0.40), RadiusX = 0.54, RadiusY = 0.54 };
            if (dark)
            {
                cavity.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0x9E, 0xB8, 0xBD), 0.09 * open + 0.03), 0.0));
                cavity.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.42), 1.0));
            }
            else
            {
                cavity.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0xDB, 0xE6, 0xE6), 0.55), 0.0));
                cavity.GradientStops.Add(new GradientStop(Alpha(Color.FromRgb(0xA8, 0xBA, 0xBA), 0.24 + 0.08 * (1.0 - open)), 1.0));
            }
            dc.DrawEllipse(cavity, null, center, glassR, glassR);

            double pupilR = glassR * 0.39 * open;
            double rho = glassR * 1.04;
            double dcDist = rho - pupilR;
            double rimR = glassR * 1.03;
            double cosPhi = Math.Max(-0.98, Math.Min(0.98, (dcDist * dcDist + rho * rho - rimR * rimR) / Math.Max(0.001, 2.0 * dcDist * rho)));
            double phi = Math.Acos(cosPhi);
            double twist = (1.0 - open) * 0.45 - 0.32;

            for (int i = 0; i < 6; i++)
            {
                double alpha = i * (Math.PI / 3.0) + twist;
                Point arcCenter = new Point(center.X + Math.Cos(alpha) * dcDist, center.Y + Math.Sin(alpha) * dcDist);
                double aStart = alpha + Math.PI;
                double aEnd = aStart + phi;
                Point startPt = new Point(arcCenter.X + Math.Cos(aStart) * rho, arcCenter.Y + Math.Sin(aStart) * rho);
                Point endPt = new Point(arcCenter.X + Math.Cos(aEnd) * rho, arcCenter.Y + Math.Sin(aEnd) * rho);
                double endAngleFromLens = Math.Atan2(endPt.Y - center.Y, endPt.X - center.X);

                double nextAlpha = alpha + (Math.PI / 3.0);
                Point nextArcCenter = new Point(center.X + Math.Cos(nextAlpha) * dcDist, center.Y + Math.Sin(nextAlpha) * dcDist);
                double nextStart = nextAlpha + Math.PI;
                double nextEnd = nextStart + phi;
                Point nextEndPt = new Point(nextArcCenter.X + Math.Cos(nextEnd) * rho, nextArcCenter.Y + Math.Sin(nextEnd) * rho);
                double nextEndAngleFromLens = Math.Atan2(nextEndPt.Y - center.Y, nextEndPt.X - center.X);

                var petalGeo = new StreamGeometry();
                using (var sgc = petalGeo.Open())
                {
                    sgc.BeginFigure(startPt, true, true);
                    AppendSampledArc(sgc, arcCenter, rho, aStart, aEnd, 18);
                    AppendSampledArc(sgc, center, rimR, endAngleFromLens, NormalizeAngleAfter(endAngleFromLens, nextEndAngleFromLens), 12);
                    AppendSampledArc(sgc, nextArcCenter, rho, nextEnd, nextStart, 18);
                    if (pupilR > 0.5)
                    {
                        AppendSampledArc(sgc, center, pupilR, nextAlpha + Math.PI, alpha + Math.PI, 10);
                    }
                }
                petalGeo.Freeze();

                double leafLight = 0.5 + 0.5 * Math.Cos(alpha + 2.1);
                var petalBrush = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = startPt, EndPoint = nextEndPt };
                if (dark)
                {
                    petalBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.05 + 0.05 * (1.0 - open) + 0.03 * leafLight), 0.0));
                    petalBrush.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.09), 1.0));
                }
                else
                {
                    petalBrush.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.28 + 0.14 * leafLight), 0.0));
                    petalBrush.GradientStops.Add(new GradientStop(Alpha(ink, 0.07 + 0.05 * (1.0 - open)), 1.0));
                }
                dc.DrawGeometry(petalBrush, null, petalGeo);

                var seamBrush = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = startPt, EndPoint = endPt };
                seamBrush.GradientStops.Add(new GradientStop(Alpha(ink, 0.24 + 0.12 * (1.0 - open)), 0.0));
                seamBrush.GradientStops.Add(new GradientStop(Alpha(ink, 0.11), 0.52));
                seamBrush.GradientStops.Add(new GradientStop(Alpha(ink, 0.03), 1.0));
                FillTaperedArcRibbon(dc, arcCenter, rho, aStart * 180.0 / Math.PI, aEnd * 180.0 / Math.PI, 0.95, 0.0, seamBrush, 0.0, 28);
            }

            if (open > 0.06)
            {
                var pupilFill = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
                if (dark)
                {
                    pupilFill.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.07 * open), 0.0));
                    pupilFill.GradientStops.Add(new GradientStop(Alpha(Colors.Black, 0.22 * open), 1.0));
                }
                else
                {
                    pupilFill.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.46 * open), 0.0));
                    pupilFill.GradientStops.Add(new GradientStop(Alpha(ink, 0.06 * open), 1.0));
                }
                dc.DrawEllipse(pupilFill, null, center, pupilR, pupilR);
                FillTaperedArcRibbon(dc, center, pupilR, 138, 350, 0.85, 0.0, new SolidColorBrush(Alpha(ink, 0.18 * open)), 0.05, 28);
            }
        }

        // ------------------------------------------------------------------ 6. Frosted Glass Dome Reflection Layer (Gaussian Blurred!)

        static void DrawGlassDomeSheenLayer(DrawingContext dc, Point center, double glassR, double open, bool dark)
        {
            double gloss = 0.26 + 0.74 * open;

            var domeWash = new RadialGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                Center = new Point(center.X - glassR * 0.30, center.Y - glassR * 0.38),
                GradientOrigin = new Point(center.X - glassR * 0.30, center.Y - glassR * 0.38),
                RadiusX = glassR * 0.86,
                RadiusY = glassR * 0.86
            };
            domeWash.GradientStops.Add(new GradientStop(Alpha(Colors.White, (dark ? 0.20 : 0.66) * gloss), 0.0));
            domeWash.GradientStops.Add(new GradientStop(Alpha(Colors.White, (dark ? 0.06 : 0.24) * gloss), 0.55));
            domeWash.GradientStops.Add(new GradientStop(Colors.Transparent, 1.0));
            dc.DrawEllipse(domeWash, null, new Point(center.X - glassR * 0.27, center.Y - glassR * 0.37), glassR * 0.69, glassR * 0.59);

            DrawCrescentHighlight(dc, center, glassR, dark, gloss);

            FillTaperedArcRibbon(dc, center, glassR * 0.80, 18, 82, Math.Max(3.2, glassR * 0.105), 0.0,
                new SolidColorBrush(Alpha(Colors.White, (dark ? 0.14 : 0.56) * gloss)), 0.0, 24);
        }

        static void DrawCrescentHighlight(DrawingContext dc, Point c, double R, bool dark, double gloss)
        {
            double outerArcR = R * 0.84;
            double innerArcR = R * 0.56;
            double startA = 198.0 * Math.PI / 180.0;
            double endA = 266.0 * Math.PI / 180.0;
            const int steps = 30;

            var geo = new StreamGeometry();
            using (var sgc = geo.Open())
            {
                for (int i = 0; i <= steps; i++)
                {
                    double t = (double)i / steps;
                    double a = startA + (endA - startA) * t;
                    double bulge = Math.Pow(Math.Sin(Math.PI * t), 0.90);
                    double rOut = outerArcR - (outerArcR - innerArcR) * 0.16 * (1.0 - bulge);
                    Point pt = new Point(c.X + Math.Cos(a) * rOut, c.Y + Math.Sin(a) * rOut);
                    if (i == 0) sgc.BeginFigure(pt, true, true);
                    else sgc.LineTo(pt, true, false);
                }
                for (int i = steps; i >= 0; i--)
                {
                    double t = (double)i / steps;
                    double a = startA + (endA - startA) * t;
                    double bulge = Math.Pow(Math.Sin(Math.PI * t), 0.90);
                    double rIn = outerArcR - (outerArcR - innerArcR) * bulge;
                    Point pt = new Point(c.X + Math.Cos(a) * rIn, c.Y + Math.Sin(a) * rIn);
                    sgc.LineTo(pt, true, false);
                }
            }
            geo.Freeze();

            var brush = new RadialGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute,
                Center = new Point(c.X - R * 0.40, c.Y - R * 0.46),
                GradientOrigin = new Point(c.X - R * 0.40, c.Y - R * 0.46),
                RadiusX = R * 0.62,
                RadiusY = R * 0.62
            };
            brush.GradientStops.Add(new GradientStop(Alpha(Colors.White, (dark ? 0.40 : 0.92) * gloss), 0.0));
            brush.GradientStops.Add(new GradientStop(Alpha(Colors.White, (dark ? 0.18 : 0.48) * gloss), 0.55));
            brush.GradientStops.Add(new GradientStop(Colors.Transparent, 1.0));
            dc.DrawGeometry(brush, null, geo);
        }

        static void DrawClosedEyeEmblem(DrawingContext dc, Point center, double glassR, double open, bool dark, Color ink)
        {
            double eyeAlpha = Math.Max(0.0, 1.0 - open * 2.2) * (dark ? 0.38 : 0.44);
            var eyePen = new Pen(new SolidColorBrush(Alpha(ink, eyeAlpha)), Math.Max(1.6, glassR * 0.055))
            {
                StartLineCap = PenLineCap.Round,
                EndLineCap = PenLineCap.Round
            };
            double ew = glassR * 0.38;
            double eh = glassR * 0.22;
            var eyeGeo = new StreamGeometry();
            using (var sgc = eyeGeo.Open())
            {
                sgc.BeginFigure(new Point(center.X - ew, center.Y), false, false);
                sgc.QuadraticBezierTo(new Point(center.X, center.Y - eh * 1.4), new Point(center.X + ew, center.Y), true, false);
                sgc.QuadraticBezierTo(new Point(center.X, center.Y + eh * 1.4), new Point(center.X - ew, center.Y), true, false);
            }
            eyeGeo.Freeze();
            dc.DrawGeometry(null, eyePen, eyeGeo);
            dc.DrawEllipse(new SolidColorBrush(Alpha(ink, eyeAlpha)), null, center, eh * 0.45, eh * 0.45);
            dc.DrawLine(eyePen, new Point(center.X - ew * 0.85, center.Y + eh * 1.15), new Point(center.X + ew * 0.85, center.Y - eh * 1.15));
        }

        static void DrawArcText(DrawingContext dc, string text, Point center, double radius, double centerAngleDeg, double stepDeg, bool flipBottom, double fontSize, Color color, double pixelsPerDip)
        {
            if (string.IsNullOrEmpty(text)) return;
            var typeface = new Typeface(ModernTheme.UiFont, FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var brush = new SolidColorBrush(color);
            double totalSpan = (text.Length - 1) * stepDeg;
            double startDeg = flipBottom ? (centerAngleDeg + totalSpan * 0.5) : (centerAngleDeg - totalSpan * 0.5);

            for (int i = 0; i < text.Length; i++)
            {
                char ch = text[i];
                if (ch == ' ') continue;
                double angleDeg = flipBottom ? (startDeg - i * stepDeg) : (startDeg + i * stepDeg);
                double rad = angleDeg * Math.PI / 180.0;
                double px = center.X + Math.Cos(rad) * radius;
                double py = center.Y + Math.Sin(rad) * radius;
                double rotDeg = (flipBottom ? (rad - Math.PI * 0.5) : (rad + Math.PI * 0.5)) * 180.0 / Math.PI;

                var ft = new FormattedText(
                    ch.ToString(),
                    CultureInfo.InvariantCulture,
                    FlowDirection.LeftToRight,
                    typeface,
                    fontSize,
                    brush,
                    pixelsPerDip);

                var tg = new TransformGroup();
                tg.Children.Add(new RotateTransform(rotDeg));
                tg.Children.Add(new TranslateTransform(px, py));
                dc.PushTransform(tg);
                dc.DrawText(ft, new Point(-ft.Width * 0.5, -ft.Height * 0.5));
                dc.Pop();
            }
        }

        // ------------------------------------------------------------------ 7. Recessed Film Ejection Slit & Watermark

        static void DrawFilmEjectionSlot(DrawingContext dc, Point center, double width, bool dark, Color ink)
        {
            double totalW = width + 32.0;
            double x0 = center.X - totalW * 0.5;
            double x1 = center.X + totalW * 0.5;
            double slotX0 = x0 + 16.0;
            double slotX1 = x1 - 16.0;
            double slotW = Math.Max(32.0, slotX1 - slotX0);
            double midY = center.Y;

            var whisker = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = new Point(x0 + 2, midY), EndPoint = new Point(x1 - 2, midY) };
            whisker.GradientStops.Add(new GradientStop(Alpha(ink, 0.0), 0.0));
            whisker.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.13 : 0.085), 0.25));
            whisker.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.13 : 0.085), 0.75));
            whisker.GradientStops.Add(new GradientStop(Alpha(ink, 0.0), 1.0));
            dc.DrawLine(new Pen(whisker, 0.85) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, new Point(x0 + 2, midY), new Point(x1 - 2, midY));

            var slitRect = new Rect(slotX0, midY - 1.75, slotW, 3.5);
            var slitFill = new LinearGradientBrush { StartPoint = new Point(0.5, 0), EndPoint = new Point(0.5, 1) };
            slitFill.GradientStops.Add(new GradientStop(Alpha(Colors.Black, dark ? 0.72 : 0.28), 0.0));
            slitFill.GradientStops.Add(new GradientStop(Alpha(Colors.Black, dark ? 0.30 : 0.11), 1.0));
            dc.DrawRoundedRectangle(slitFill, null, slitRect, 1.75, 1.75);

            var topLip = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = new Point(slotX0, slitRect.Top), EndPoint = new Point(slotX1, slitRect.Top) };
            topLip.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.08 : 0.06), 0.0));
            topLip.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.30 : 0.24), 0.5));
            topLip.GradientStops.Add(new GradientStop(Alpha(ink, dark ? 0.08 : 0.06), 1.0));
            dc.DrawLine(new Pen(topLip, 0.9), new Point(slotX0 + 2, slitRect.Top - 0.1), new Point(slotX1 - 2, slitRect.Top - 0.1));

            var botLip = new LinearGradientBrush { MappingMode = BrushMappingMode.Absolute, StartPoint = new Point(slotX0, slitRect.Bottom), EndPoint = new Point(slotX1, slitRect.Bottom) };
            botLip.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.0), 0.0));
            botLip.GradientStops.Add(new GradientStop(Alpha(Colors.White, dark ? 0.12 : 0.80), 0.5));
            botLip.GradientStops.Add(new GradientStop(Alpha(Colors.White, 0.0), 1.0));
            dc.DrawLine(new Pen(botLip, 0.85), new Point(slotX0 + 4, slitRect.Bottom + 0.55), new Point(slotX1 - 4, slitRect.Bottom + 0.55));
        }

        static void DrawBottomRightStamp(DrawingContext dc, double w, double h, bool dark, Color ink, bool isSecretVault, int itemCount, int limit, double pixelsPerDip)
        {
            var titleTf = new Typeface(ModernTheme.UiFont, FontStyles.Normal, FontWeights.Heavy, FontStretches.Normal);
            var titleFt = new FormattedText(
                "PolaClip",
                CultureInfo.InvariantCulture,
                FlowDirection.LeftToRight,
                titleTf,
                11.5,
                new SolidColorBrush(Alpha(ink, dark ? 0.24 : 0.21)),
                pixelsPerDip);

            string verLabel = "v" + AppVersionInfo.Version + " · b" + AppVersionInfo.Build;
            string subText = isSecretVault
                ? ("ENCRYPT · " + verLabel)
                : (verLabel + " · " + itemCount.ToString("00", CultureInfo.InvariantCulture) + "/" + Math.Max(1, limit).ToString("00", CultureInfo.InvariantCulture));
            var subTf = new Typeface(ModernTheme.MonoFont, FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var subFt = new FormattedText(
                subText,
                CultureInfo.InvariantCulture,
                FlowDirection.LeftToRight,
                subTf,
                8.5,
                new SolidColorBrush(Alpha(ink, dark ? 0.30 : 0.26)),
                pixelsPerDip);

            double rightEdge = w - 16.0;
            double bottomEdge = h - 10.0;
            dc.DrawText(subFt, new Point(rightEdge - subFt.Width, bottomEdge - subFt.Height));
            dc.DrawText(titleFt, new Point(rightEdge - titleFt.Width, bottomEdge - subFt.Height - titleFt.Height - 1.5));
        }

        // ------------------------------------------------------------------ Calligraphic Variable-Width Ribbon Primitives

        static void FillRibbon(DrawingContext dc, IList<Point> points, double[] widths, Brush brush)
        {
            int n = points.Count;
            if (n < 2 || widths.Length < n) return;
            var left = new Point[n];
            var right = new Point[n];
            for (int i = 0; i < n; i++)
            {
                Point pPrev = points[Math.Max(0, i - 1)];
                Point pNext = points[Math.Min(n - 1, i + 1)];
                double dx = pNext.X - pPrev.X;
                double dy = pNext.Y - pPrev.Y;
                double len = Math.Max(0.0001, Math.Sqrt(dx * dx + dy * dy));
                double nx = -dy / len;
                double ny = dx / len;
                double hw = Math.Max(0.0, widths[i]) * 0.5;
                left[i] = new Point(points[i].X + nx * hw, points[i].Y + ny * hw);
                right[i] = new Point(points[i].X - nx * hw, points[i].Y - ny * hw);
            }

            var geo = new StreamGeometry();
            using (var sgc = geo.Open())
            {
                sgc.BeginFigure(left[0], true, true);
                for (int i = 1; i < n; i++) sgc.LineTo(left[i], true, false);
                for (int i = n - 1; i >= 0; i--) sgc.LineTo(right[i], true, false);
            }
            geo.Freeze();
            dc.DrawGeometry(brush, null, geo);
        }

        static void FillTaperedArcRibbon(
            DrawingContext dc, Point center, double radius,
            double startDeg, double endDeg,
            double maxWidth, double minWidth,
            Brush brush, double organicAmp, int steps)
        {
            int count = Math.Max(8, steps);
            var pts = new Point[count + 1];
            var ws = new double[count + 1];
            for (int i = 0; i <= count; i++)
            {
                double t = (double)i / count;
                double deg = startDeg + (endDeg - startDeg) * t;
                double rad = deg * Math.PI / 180.0;
                pts[i] = new Point(center.X + Math.Cos(rad) * radius, center.Y + Math.Sin(rad) * radius);
                double taper = Math.Pow(Math.Sin(Math.PI * t), 0.65);
                double org = 1.0 + organicAmp * Math.Sin(t * 9.5 + 0.7) * 0.5;
                ws[i] = Math.Max(minWidth, maxWidth * taper * org);
            }
            FillRibbon(dc, pts, ws, brush);
        }

        static void FillOpenRoundedRectRibbon(
            DrawingContext dc, Rect rect, double cornerRadius,
            double startFraction, double endFraction,
            double maxWidth, Brush brush)
        {
            double cr = Math.Min(cornerRadius, Math.Min(rect.Width, rect.Height) * 0.5);
            var ring = new List<Point>(100);
            AppendLineSamples(ring, new Point(rect.Left + cr, rect.Top), new Point(rect.Right - cr, rect.Top), 14);
            AppendCornerSamples(ring, new Point(rect.Right - cr, rect.Top + cr), cr, -90, 0, 8);
            AppendLineSamples(ring, new Point(rect.Right, rect.Top + cr), new Point(rect.Right, rect.Bottom - cr), 10);
            AppendCornerSamples(ring, new Point(rect.Right - cr, rect.Bottom - cr), cr, 0, 90, 8);
            AppendLineSamples(ring, new Point(rect.Right - cr, rect.Bottom), new Point(rect.Left + cr, rect.Bottom), 14);
            AppendCornerSamples(ring, new Point(rect.Left + cr, rect.Bottom - cr), cr, 90, 180, 8);
            AppendLineSamples(ring, new Point(rect.Left, rect.Bottom - cr), new Point(rect.Left, rect.Top + cr), 10);
            AppendCornerSamples(ring, new Point(rect.Left + cr, rect.Top + cr), cr, 180, 270, 8);

            int total = ring.Count;
            if (total < 8 || endFraction <= startFraction) return;
            int sampleCount = Math.Max(16, (int)((endFraction - startFraction) * total));
            var pts = new Point[sampleCount + 1];
            var ws = new double[sampleCount + 1];
            for (int i = 0; i <= sampleCount; i++)
            {
                double t = (double)i / sampleCount;
                double frac = (startFraction + (endFraction - startFraction) * t) % 1.0;
                if (frac < 0) frac += 1.0;
                double exact = frac * total;
                int idx0 = ((int)Math.Floor(exact)) % total;
                int idx1 = (idx0 + 1) % total;
                double f = exact - Math.Floor(exact);
                Point p0 = ring[idx0];
                Point p1 = ring[idx1];
                pts[i] = new Point(p0.X + (p1.X - p0.X) * f, p0.Y + (p1.Y - p0.Y) * f);
                double taper = Math.Pow(Math.Sin(Math.PI * t), 0.62);
                double breath = 0.88 + 0.12 * Math.Sin(t * 7.5 + 0.3);
                ws[i] = maxWidth * taper * breath;
            }
            FillRibbon(dc, pts, ws, brush);
        }

        static void AppendLineSamples(List<Point> dst, Point a, Point b, int n)
        {
            for (int i = 0; i < n; i++)
            {
                double t = (double)i / n;
                dst.Add(new Point(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t));
            }
        }

        static void AppendCornerSamples(List<Point> dst, Point c, double r, double startDeg, double endDeg, int n)
        {
            for (int i = 0; i < n; i++)
            {
                double a = (startDeg + (endDeg - startDeg) * ((double)i / n)) * Math.PI / 180.0;
                dst.Add(new Point(c.X + Math.Cos(a) * r, c.Y + Math.Sin(a) * r));
            }
        }

        static void AppendSampledArc(StreamGeometryContext sgc, Point c, double r, double startRad, double endRad, int steps)
        {
            for (int i = 1; i <= steps; i++)
            {
                double t = (double)i / steps;
                double a = startRad + (endRad - startRad) * t;
                sgc.LineTo(new Point(c.X + Math.Cos(a) * r, c.Y + Math.Sin(a) * r), true, false);
            }
        }

        static double NormalizeAngleAfter(double a0, double a1)
        {
            double res = a1;
            while (res < a0) res += Math.PI * 2.0;
            while (res - a0 > Math.PI * 2.0) res -= Math.PI * 2.0;
            return res;
        }
    }
}
