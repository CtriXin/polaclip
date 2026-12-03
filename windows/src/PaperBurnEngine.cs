using System;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace PolaClip
{
    /// Real-time 60fps 2D FBM (Fractal Brownian Motion) burning-paper engine ported 1:1 from macOS MetalPaperBurn.swift.
    /// Captures live sticky-note pixels and visibly scorches sepia -> chars carbon black -> ignites along a crackling
    /// incandescent blackbody ember filament -> burns completely transparent to the desktop beneath, with rising wispy
    /// smoke and drifting glowing embers across 5 randomized organic ignition topologies.
    sealed class PaperBurnEngine
    {
        public const double DurationSeconds = 1.05;
        const int MaxSimDim = 216;

        readonly int width;
        readonly int height;
        readonly float aspect;
        readonly float seed;
        readonly byte[] srcBgra;
        readonly byte[] dstBgra;
        readonly float[] field;
        readonly float[] gradX;
        readonly float[] gradY;
        readonly float[] fiber;
        readonly WriteableBitmap target;

        public WriteableBitmap Bitmap { get { return target; } }

        PaperBurnEngine(int w, int h, float seed, byte[] src)
        {
            width = w;
            height = h;
            aspect = (float)w / Math.Max(1f, (float)h);
            this.seed = seed;
            srcBgra = src;
            dstBgra = new byte[w * h * 4];
            field = new float[w * h];
            gradX = new float[w * h];
            gradY = new float[w * h];
            fiber = new float[w * h];
            target = new WriteableBitmap(w, h, 96, 96, PixelFormats.Pbgra32, null);

            PrecomputeField();
            Buffer.BlockCopy(srcBgra, 0, dstBgra, 0, srcBgra.Length);
            target.WritePixels(new Int32Rect(0, 0, w, h), dstBgra, w * 4, 0);
        }

        public static PaperBurnEngine CreateFromVisual(FrameworkElement visual, float seed)
        {
            if (visual == null) return null;
            double vw = visual.ActualWidth;
            double vh = visual.ActualHeight;
            if (vw < 16 || vh < 16) return null;

            double scale = Math.Min(1.0, (double)MaxSimDim / Math.Max(vw, vh));
            int simW = Math.Max(24, (int)Math.Round(vw * scale));
            int simH = Math.Max(24, (int)Math.Round(vh * scale));

            var dv = new DrawingVisual();
            using (var dc = dv.RenderOpen())
            {
                var brush = new VisualBrush(visual)
                {
                    Stretch = Stretch.Fill,
                    ViewboxUnits = BrushMappingMode.RelativeToBoundingBox,
                    Viewbox = new Rect(0, 0, 1, 1)
                };
                dc.DrawRectangle(brush, null, new Rect(0, 0, simW, simH));
            }
            var rtb = new RenderTargetBitmap(simW, simH, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(dv);

            byte[] pixels = new byte[simW * simH * 4];
            rtb.CopyPixels(pixels, simW * 4, 0);

            int visible = 0;
            for (int i = 3; i < pixels.Length; i += 4)
            {
                if (pixels[i] > 28) visible++;
            }
            if (visible < 24) return null;

            return new PaperBurnEngine(simW, simH, seed, pixels);
        }

        void PrecomputeField()
        {
            int style = (int)Math.Floor(Fract(seed * 0.6180339f) * 5.0f);
            float diag = Math.Max(0.75f, (float)Math.Sqrt(aspect * aspect + 1.0f));
            float seedOffX = seed * 3.71f;
            float seedOffY = seed * 2.13f;

            // Topology anchors precomputed once
            float c0x = (0.36f + 0.28f * Fract(seed * 1.93f)) * aspect;
            float c0y = 0.34f + 0.32f * Fract(seed * 2.71f);

            float c1x = (0.18f + 0.64f * Fract(seed * 1.37f)) * aspect;
            float c1y = 0.18f + 0.64f * Fract(seed * 2.19f);
            float c2x = (0.18f + 0.64f * Fract(seed * 3.11f)) * aspect;
            float c2y = 0.18f + 0.64f * Fract(seed * 4.07f);
            float c3x = (0.18f + 0.64f * Fract(seed * 5.23f)) * aspect;
            float c3y = 0.18f + 0.64f * Fract(seed * 6.41f);

            int corner = (int)Math.Floor(Fract(seed * 3.73f) * 4.0f);
            float cornerX = ((corner == 1 || corner == 3) ? 1.0f : 0.0f) * aspect;
            float cornerY = (corner >= 2) ? 1.0f : 0.0f;
            bool bottomUp = Fract(seed * 4.19f) < 0.72f;

            float invW = 1.0f / Math.Max(1, width - 1);
            float invH = 1.0f / Math.Max(1, height - 1);

            for (int y = 0; y < height; y++)
            {
                float v = y * invH;
                int rowOff = y * width;
                for (int x = 0; x < width; x++)
                {
                    float u = x * invW;
                    float px = u * aspect;
                    float py = v;

                    float wx = Fbm3(px * 2.6f + seedOffX, py * 2.6f + seedOffY);
                    float wy = Fbm3(px * 2.6f + seedOffX + 5.2f, py * 2.6f + seedOffY + 1.3f);
                    float macro = Fbm4(px * 2.9f + wx * 0.72f + seedOffX, py * 2.9f + wy * 0.72f + seedOffY);
                    float micro = Fbm3(px * 11.5f + wx * 1.4f - seedOffX, py * 11.5f + wy * 1.4f - seedOffY);

                    float shape;
                    if (style == 0)
                    {
                        float dx = px - c0x;
                        float dy = py - c0y;
                        shape = Clamp01((float)Math.Sqrt(dx * dx + dy * dy) / (diag * 0.60f));
                    }
                    else if (style == 1)
                    {
                        float d1 = Dist(px, py, c1x, c1y) / (diag * 0.58f);
                        float d2 = Dist(px, py, c2x, c2y) / (diag * 0.62f) + 0.08f;
                        float d3 = Dist(px, py, c3x, c3y) / (diag * 0.64f) + 0.16f;
                        const float k = 0.22f;
                        float h12 = Clamp01(0.5f + 0.5f * (d2 - d1) / k);
                        float r = Lerp(d2, d1, h12) - k * h12 * (1.0f - h12);
                        float h123 = Clamp01(0.5f + 0.5f * (d3 - r) / k);
                        shape = Clamp01(Lerp(d3, r, h123) - k * h123 * (1.0f - h123));
                    }
                    else if (style == 2)
                    {
                        shape = Clamp01(Dist(px, py, cornerX, cornerY) / (diag * 0.96f));
                    }
                    else if (style == 3)
                    {
                        float edgeDist = Math.Min(Math.Min(u, 1.0f - u), Math.Min(v, 1.0f - v));
                        shape = Clamp01(edgeDist * 2.1f);
                    }
                    else
                    {
                        shape = bottomUp ? (1.0f - v) : v;
                    }

                    float raw = shape * 0.56f + macro * 0.44f + (micro - 0.5f) * 0.10f;
                    int idx = rowOff + x;
                    field[idx] = Clamp01((raw - 0.14f) / 0.68f);
                    fiber[idx] = micro;
                }
            }

            // Finite-difference gradients for subtle paper heat-curl distortion
            for (int y = 0; y < height; y++)
            {
                int yNext = Math.Min(height - 1, y + 1);
                int row = y * width;
                int rowNext = yNext * width;
                for (int x = 0; x < width; x++)
                {
                    int xNext = Math.Min(width - 1, x + 1);
                    int idx = row + x;
                    float f0 = field[idx];
                    gradX[idx] = field[row + xNext] - f0;
                    gradY[idx] = field[rowNext + x] - f0;
                }
            }
        }

        public void RenderFrame(float progressRaw, float time)
        {
            float pRaw = Clamp01(progressRaw);
            float pSmooth = pRaw * pRaw * (3.0f - 2.0f * pRaw);
            float p = Lerp(pRaw, pSmooth, 0.30f);
            float threshold = Lerp(-0.06f, 1.08f, p);
            float burnActive = SmoothStep(0.0f, 0.05f, pRaw) * SmoothStep(1.0f, 0.90f, pRaw);
            float curlActive = SmoothStep(0.0f, 0.08f, pRaw);

            float invW = 1.0f / Math.Max(1, width - 1);
            float invH = 1.0f / Math.Max(1, height - 1);
            float sinTime = (float)Math.Sin(time * 2.2f) * 0.35f;
            float time46 = time * 4.6f;
            float time26 = time * 2.6f;
            float time175 = time * 1.75f;
            float time038 = time * 0.38f;

            for (int y = 0; y < height; y++)
            {
                float v = y * invH;
                int row = y * width;
                for (int x = 0; x < width; x++)
                {
                    int idx = row + x;
                    int pIdx = idx << 2;
                    float f = field[idx];
                    float d = f - threshold;

                    byte origA = srcBgra[pIdx + 3];
                    if (origA == 0)
                    {
                        dstBgra[pIdx] = 0;
                        dstBgra[pIdx + 1] = 0;
                        dstBgra[pIdx + 2] = 0;
                        dstBgra[pIdx + 3] = 0;
                        continue;
                    }

                    // Fast untouched paper path
                    if (d > 0.25f)
                    {
                        dstBgra[pIdx] = srcBgra[pIdx];
                        dstBgra[pIdx + 1] = srcBgra[pIdx + 1];
                        dstBgra[pIdx + 2] = srcBgra[pIdx + 2];
                        dstBgra[pIdx + 3] = origA;
                        continue;
                    }

                    // Fast fully burned-out path
                    if (d < -0.34f || burnActive <= 0.001f && d < 0.0f)
                    {
                        dstBgra[pIdx] = 0;
                        dstBgra[pIdx + 1] = 0;
                        dstBgra[pIdx + 2] = 0;
                        dstBgra[pIdx + 3] = 0;
                        continue;
                    }

                    // Heat-curl sample offset right along the burning perimeter
                    int sIdx = pIdx;
                    float absD = d < 0 ? -d : d;
                    if (absD < 0.10f && curlActive > 0.01f)
                    {
                        float curlZone = SmoothStep(0.10f, 0.0f, absD) * curlActive;
                        int sx = ClampInt(x + (int)Math.Round(gradX[idx] * curlZone * 16.0f), 0, width - 1);
                        int sy = ClampInt(y + (int)Math.Round(gradY[idx] * curlZone * 16.0f), 0, height - 1);
                        sIdx = (sy * width + sx) << 2;
                    }

                    float baseAlpha = srcBgra[sIdx + 3] * (1.0f / 255.0f);
                    float invAlpha = baseAlpha > 0.002f ? (1.0f / (255.0f * baseAlpha)) : 0.0f;
                    float baseB = Clamp01(srcBgra[sIdx] * invAlpha);
                    float baseG = Clamp01(srcBgra[sIdx + 1] * invAlpha);
                    float baseR = Clamp01(srcBgra[sIdx + 2] * invAlpha);

                    float u = x * invW;
                    float px = u * aspect;
                    float py = v;

                    // Animated fire turbulence & spatial ember pulse
                    float fireTurb = ValueNoise(px * 16.0f + sinTime, py * 16.0f + time46) * 0.65f + fiber[idx] * 0.35f;
                    float sparkle = ValueNoise(px * 44.0f + time * 2.1f, py * 44.0f + time * 7.2f);
                    float emberPulse = SmoothStep(0.20f, 0.85f, ValueNoise(px * 9.0f + seed * 4.1f, py * 9.0f + time26));

                    // 1. Paper survival mask (crisp fibrous cut)
                    float paperMask = SmoothStep(-0.0025f, 0.0045f, d) * baseAlpha;

                    // 2. Multi-zone scorch & carbon soot soaking into real card pixels
                    float scorchSepia = SmoothStep(0.24f, 0.035f, d) * burnActive;
                    float scorchSoot = SmoothStep(0.13f, 0.020f, d) * burnActive;
                    float charCrust = SmoothStep(0.044f, 0.007f, d) * burnActive;

                    float sepAmt = scorchSepia * (0.62f + 0.25f * fireTurb);
                    float sR = Lerp(baseR, baseR * 0.54f, sepAmt);
                    float sG = Lerp(baseG, baseG * 0.27f, sepAmt);
                    float sB = Lerp(baseB, baseB * 0.055f, sepAmt);

                    float sootAmt = Math.Min(0.92f, scorchSoot * (0.76f + 0.20f * fireTurb));
                    sR = Lerp(sR, 0.065f, sootAmt);
                    sG = Lerp(sG, 0.048f, sootAmt);
                    sB = Lerp(sB, 0.040f, sootAmt);

                    float crustAmt = Math.Min(0.99f, charCrust * 0.97f);
                    sR = Lerp(sR, 0.028f, crustAmt);
                    sG = Lerp(sG, 0.020f, crustAmt);
                    sB = Lerp(sB, 0.018f, crustAmt);

                    // 3. Razor-thin crackling incandescent blackbody ember wire
                    float rimCenter = 0.003f + (fireTurb - 0.5f) * 0.0045f;
                    float rimDist = Math.Abs(d - rimCenter);
                    float rimWidth = 0.0048f + 0.0040f * fireTurb * (0.4f + 0.6f * emberPulse);
                    float ratio = rimDist / Math.Max(0.0020f, rimWidth);
                    float emberCore = (float)Math.Exp(-(ratio * ratio)) * (0.38f + 0.88f * emberPulse) * burnActive * baseAlpha;

                    // Glowing ember cracks inside the carbon crust
                    float crackZone = SmoothStep(0.048f, 0.010f, d) * SmoothStep(0.003f, 0.012f, d) * burnActive * baseAlpha;
                    float crkBase = Clamp01(sparkle * fireTurb * 1.55f);
                    float cracks = crkBase * crkBase * crkBase * crackZone * (0.35f + 0.65f * emberPulse);

                    // Warm ember bloom kissing the char edge
                    float dPos = d > 0 ? d : 0;
                    float fireBloom = (float)Math.Exp(-Math.Pow(dPos / 0.034f, 1.7)) * (0.20f + 0.24f * emberPulse) * burnActive * baseAlpha;

                    float eR, eG, eB;
                    BlackbodyFire(Clamp01(emberCore * (0.55f + 0.45f * fireTurb + 0.35f * sparkle)), out eR, out eG, out eB);
                    float emberBoost = 1.32f * emberCore;

                    float cR, cG, cB;
                    BlackbodyFire(0.35f + 0.40f * sparkle, out cR, out cG, out cB);

                    float outR = (sR + 0.92f * fireBloom * 0.48f + cR * cracks) * paperMask + eR * emberBoost;
                    float outG = (sG + 0.24f * fireBloom * 0.48f + cG * cracks) * paperMask + eG * emberBoost;
                    float outB = (sB + 0.03f * fireBloom * 0.48f + cB * cracks) * paperMask + eB * emberBoost;
                    float outA = Math.Max(paperMask, Clamp01(emberCore * 1.10f) * 0.92f);

                    // 4. Rising wispy smoke + drifting glowing embers & ash flakes in the burned wake
                    if (d < 0.015f && baseAlpha > 0.02f && burnActive > 0.01f)
                    {
                        float wake = SmoothStep(-0.32f, -0.012f, d) * SmoothStep(0.015f, -0.020f, d);
                        float smokeN = ValueNoise(px * 5.0f + (float)Math.Sin(v * 7.5f + time * 2.4f) * 0.16f, py * 5.0f + time175);
                        float smokeDensity = SmoothStep(0.42f, 0.84f, smokeN) * wake * 0.28f * burnActive * baseAlpha;
                        if (smokeDensity > 0.002f)
                        {
                            float smR = Lerp(0.11f, 0.24f, fireTurb * 0.45f);
                            float smG = Lerp(0.095f, 0.17f, fireTurb * 0.45f);
                            float smB = Lerp(0.088f, 0.12f, fireTurb * 0.45f);
                            outR += smR * smokeDensity;
                            outG += smG * smokeDensity;
                            outB += smB * smokeDensity;
                            outA = Clamp01(outA + smokeDensity);
                        }

                        // Sparse rising embers & dark ash specks
                        float sgx = px * 24.0f;
                        float sgy = (py + time038) * 24.0f;
                        float cellX = (float)Math.Floor(sgx);
                        float cellY = (float)Math.Floor(sgy);
                        float fx = sgx - cellX;
                        float fy = sgy - cellY;
                        float rx = Hash21(cellX + seed * 13.0f, cellY + 7.0f);
                        if (rx > 0.79f)
                        {
                            float ry = Hash21(cellX + 31.7f, cellY + seed * 9.3f);
                            float cx = 0.2f + 0.6f * rx + (float)Math.Sin(time * (3.8f + ry * 4.5f) + rx * 20.0f) * 0.14f;
                            float cy = 0.2f + 0.6f * ry;
                            float dist = Dist(fx, fy, cx, cy);
                            float sparkSize = Lerp(0.065f, 0.135f, Fract(rx * 19.3f));
                            float dotMask = SmoothStep(sparkSize, sparkSize * 0.18f, dist) * wake * burnActive * baseAlpha;
                            if (dotMask > 0.005f)
                            {
                                if (Fract(ry * 11.7f) > 0.40f)
                                {
                                    float spR, spG, spB;
                                    BlackbodyFire(0.48f + 0.48f * Fract(rx * 7.1f + time * 0.9f), out spR, out spG, out spB);
                                    outR += spR * 1.25f * dotMask;
                                    outG += spG * 1.25f * dotMask;
                                    outB += spB * 1.25f * dotMask;
                                    outA = Clamp01(outA + dotMask * 0.85f);
                                }
                                else
                                {
                                    outR += 0.07f * dotMask * 0.80f;
                                    outG += 0.055f * dotMask * 0.80f;
                                    outB += 0.05f * dotMask * 0.80f;
                                    outA = Clamp01(outA + dotMask * 0.72f);
                                }
                            }
                        }
                    }

                    // Premultiplied BGRA clamp (WPF Pbgra32 requires channel <= alpha for clean DWM composition)
                    float aClamped = Clamp01(outA);
                    dstBgra[pIdx] = (byte)(Clamp01(Math.Min(outB, aClamped)) * 255.0f + 0.5f);
                    dstBgra[pIdx + 1] = (byte)(Clamp01(Math.Min(outG, aClamped)) * 255.0f + 0.5f);
                    dstBgra[pIdx + 2] = (byte)(Clamp01(Math.Min(outR, aClamped)) * 255.0f + 0.5f);
                    dstBgra[pIdx + 3] = (byte)(aClamped * 255.0f + 0.5f);
                }
            }

            target.WritePixels(new Int32Rect(0, 0, width, height), dstBgra, width * 4, 0);
        }

        static void BlackbodyFire(float heat, out float r, out float g, out float b)
        {
            heat = Clamp01(heat);
            float t1 = SmoothStep(0.0f, 0.42f, heat);
            float t2 = SmoothStep(0.38f, 0.78f, heat);
            float t3 = SmoothStep(0.76f, 1.0f, heat);

            r = Lerp(0.42f, 0.98f, t1);
            g = Lerp(0.025f, 0.26f, t1);
            b = Lerp(0.004f, 0.018f, t1);

            r = Lerp(r, 1.00f, t2);
            g = Lerp(g, 0.66f, t2);
            b = Lerp(b, 0.10f, t2);

            r = Lerp(r, 1.00f, t3);
            g = Lerp(g, 0.96f, t3);
            b = Lerp(b, 0.76f, t3);
        }

        static float Hash21(float x, float y)
        {
            float px = Fract(x * 123.34f);
            float py = Fract(y * 456.21f);
            float d = px * (px + 45.32f) + py * (py + 45.32f);
            px += d;
            py += d;
            return Fract(px * py);
        }

        static float ValueNoise(float x, float y)
        {
            float ix = (float)Math.Floor(x);
            float iy = (float)Math.Floor(y);
            float fx = x - ix;
            float fy = y - iy;
            float ux = fx * fx * (3.0f - 2.0f * fx);
            float uy = fy * fy * (3.0f - 2.0f * fy);
            float a = Hash21(ix, iy);
            float b = Hash21(ix + 1.0f, iy);
            float c = Hash21(ix, iy + 1.0f);
            float d = Hash21(ix + 1.0f, iy + 1.0f);
            return Lerp(Lerp(a, b, ux), Lerp(c, d, ux), uy);
        }

        static float Fbm4(float x, float y)
        {
            float v = 0.0f;
            float amp = 0.52f;
            for (int i = 0; i < 4; i++)
            {
                v += amp * ValueNoise(x, y);
                float nx = (0.80f * x - 0.60f * y) * 2.04f + 17.1f;
                float ny = (0.60f * x + 0.80f * y) * 2.04f + 31.7f;
                x = nx;
                y = ny;
                amp *= 0.50f;
            }
            return v;
        }

        static float Fbm3(float x, float y)
        {
            float v = 0.0f;
            float amp = 0.54f;
            for (int i = 0; i < 3; i++)
            {
                v += amp * ValueNoise(x, y);
                float nx = (0.80f * x - 0.60f * y) * 2.05f + 11.3f;
                float ny = (0.60f * x + 0.80f * y) * 2.05f + 23.9f;
                x = nx;
                y = ny;
                amp *= 0.50f;
            }
            return v;
        }

        static float Fract(float v) { return v - (float)Math.Floor(v); }
        static float Clamp01(float v) { return v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v); }
        static int ClampInt(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }
        static float Lerp(float a, float b, float t) { return a + (b - a) * t; }
        static float Dist(float x1, float y1, float x2, float y2)
        {
            float dx = x1 - x2;
            float dy = y1 - y2;
            return (float)Math.Sqrt(dx * dx + dy * dy);
        }
        static float SmoothStep(float e0, float e1, float x)
        {
            float t = Clamp01((x - e0) / (e1 - e0));
            return t * t * (3.0f - 2.0f * t);
        }
    }
}
