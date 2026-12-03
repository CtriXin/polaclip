using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Threading;

namespace PolaClip
{
    sealed class OcrRegion
    {
        public string Text;
        public double X;
        public double Y;
        public double Width;
        public double Height;
    }

    static class WindowsOcr
    {
        public const string MissingLanguageMessage = "当前系统未安装文字识别语言包，请在 Windows 设置 → 时间和语言 → 语言 中添加中文或英文";
        const int UpscaleThresholdPixels = 1600;

        public static string SelectPreferredLanguageTag(IEnumerable<string> tags)
        {
            var list = (tags ?? Enumerable.Empty<string>()).Where(tag => !string.IsNullOrEmpty(tag)).ToList();
            string x = list.FirstOrDefault(t => t.StartsWith("zh-Hans", StringComparison.OrdinalIgnoreCase) || t.Equals("zh-CN", StringComparison.OrdinalIgnoreCase));
            if (x != null) return x;
            string y = list.FirstOrDefault(t => t.StartsWith("zh-Hant", StringComparison.OrdinalIgnoreCase) || t.Equals("zh-TW", StringComparison.OrdinalIgnoreCase) || t.Equals("zh-HK", StringComparison.OrdinalIgnoreCase));
            if (y != null) return y;
            y = list.FirstOrDefault(t => t.Equals("en-US", StringComparison.OrdinalIgnoreCase));
            if (y != null) return y;
            y = list.FirstOrDefault(t => t.StartsWith("en", StringComparison.OrdinalIgnoreCase));
            return y ?? (list.Count == 0 ? null : list[0]);
        }

        public static string JoinLines(IEnumerable<string> lines)
        {
            return string.Join("\n", (lines ?? Enumerable.Empty<string>())
                .Where(x => x != null)
                .Select(x => NormalizeCjkLineText(x))
                .Where(x => x.Length > 0)).Trim();
        }

        /// WinRT OcrEngine inserts an ASCII space between every CJK character/word ("你 好 世 界").
        /// Collapse spaces adjacent to CJK/fullwidth characters while preserving normal Latin word spaces.
        public static string NormalizeCjkLineText(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            string s = raw.Trim();
            var sb = new StringBuilder(s.Length);
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == ' ' || c == '\t')
                {
                    // Skip duplicate spaces
                    while (i + 1 < s.Length && (s[i + 1] == ' ' || s[i + 1] == '\t')) i++;
                    char prev = sb.Length > 0 ? sb[sb.Length - 1] : '\0';
                    char next = i + 1 < s.Length ? s[i + 1] : '\0';
                    if (IsCjkOrFullwidth(prev) || IsCjkOrFullwidth(next))
                    {
                        // Drop WinRT's artificial space between CJK chars or CJK punctuation
                        continue;
                    }
                    sb.Append(' ');
                }
                else
                {
                    sb.Append(c);
                }
            }
            return sb.ToString().Trim();
        }

        static bool IsCjkOrFullwidth(char c)
        {
            return (c >= 0x4E00 && c <= 0x9FFF)
                || (c >= 0x3400 && c <= 0x4DBF)
                || (c >= 0x3000 && c <= 0x303F)
                || (c >= 0xFF00 && c <= 0xFFEF)
                || (c >= 0x2000 && c <= 0x206F);
        }

        static Type GetEngineType()
        {
            return Type.GetType("Windows.Media.Ocr.OcrEngine, Windows.Media.Ocr, ContentType=WindowsRuntime");
        }

        public static bool IsAvailable
        {
            get
            {
                try { return GetEngineType() != null; }
                catch (PlatformNotSupportedException) { return false; }
            }
        }

        /// Mirrors macOS ImageOCR.prepareImageForOCR: upscales small screenshots (<1600px longest edge)
        /// by 2x with high-quality bicubic interpolation for markedly higher CJK & small-font recall.
        static byte[] PreparePngForOcr(byte[] png, out double scaleFactor)
        {
            scaleFactor = 1.0;
            try
            {
                using (var ms = new MemoryStream(png))
                using (var img = Image.FromStream(ms, false, false))
                {
                    int w = img.Width;
                    int h = img.Height;
                    if (w <= 0 || h <= 0 || Math.Max(w, h) >= UpscaleThresholdPixels)
                        return png;

                    int tw = w * 2;
                    int th = h * 2;
                    using (var dst = new Bitmap(tw, th, PixelFormat.Format32bppPArgb))
                    using (var g = Graphics.FromImage(dst))
                    {
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.SmoothingMode = SmoothingMode.HighQuality;
                        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                        g.CompositingQuality = CompositingQuality.HighQuality;
                        g.DrawImage(img, new Rectangle(0, 0, tw, th));
                        using (var outMs = new MemoryStream())
                        {
                            dst.Save(outMs, ImageFormat.Png);
                            scaleFactor = 2.0;
                            return outMs.ToArray();
                        }
                    }
                }
            }
            catch (Exception)
            {
                scaleFactor = 1.0;
                return png;
            }
        }

        /// Creates the highest-recall WinRT OcrEngine available on this PC.
        /// Explicitly prefers zh-Hans / zh-CN (which handles BOTH Simplified Chinese AND English/numbers),
        /// then zh-Hant, then user profile languages, then en-US — preventing English-first PCs from
        /// silently garbling Chinese screenshots.
        static object CreateBestEngine(Type engineType)
        {
            Type languageType = Type.GetType("Windows.Globalization.Language, Windows.Globalization, ContentType=WindowsRuntime");
            object engine = null;
            if (languageType != null)
            {
                try
                {
                    var langs = engineType.GetProperty("AvailableRecognizerLanguages", BindingFlags.Public | BindingFlags.Static).GetValue(null, null) as System.Collections.IEnumerable;
                    var names = new List<string>();
                    PropertyInfo tagProp = languageType.GetProperty("LanguageTag");
                    if (langs != null && tagProp != null)
                        foreach (object lang in langs) names.Add(Convert.ToString(tagProp.GetValue(lang, null)));
                    string preferred = SelectPreferredLanguageTag(names);
                    if (!string.IsNullOrEmpty(preferred))
                    {
                        object language = Activator.CreateInstance(languageType, new object[] { preferred });
                        MethodInfo tryFromLang = FindMethod(engineType, "TryCreateFromLanguage", BindingFlags.Public | BindingFlags.Static, 1);
                        engine = tryFromLang.Invoke(null, new[] { language });
                    }
                }
                catch (Exception) { }
            }
            if (engine == null)
            {
                MethodInfo tryUser = engineType.GetMethod("TryCreateFromUserProfileLanguages", BindingFlags.Public | BindingFlags.Static, null, Type.EmptyTypes, null);
                if (tryUser != null) engine = tryUser.Invoke(null, null);
            }
            if (engine == null) throw new InvalidOperationException(MissingLanguageMessage);
            return engine;
        }

        public static string Recognize(byte[] png)
        {
            IList<OcrRegion> regions = RecognizeRegions(png);
            return JoinLines(regions.Select(r => r.Text));
        }

        public static IList<OcrRegion> RecognizeRegions(byte[] png)
        {
            if (png == null || png.Length < 8) throw new InvalidOperationException("图片数据无效");
            try
            {
                Type engineType = GetEngineType();
                Type ocrResultType = Type.GetType("Windows.Media.Ocr.OcrResult, Windows.Media.Ocr, ContentType=WindowsRuntime");
                Type ocrLineType = Type.GetType("Windows.Media.Ocr.OcrLine, Windows.Media.Ocr, ContentType=WindowsRuntime");
                Type streamType = Type.GetType("Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType=WindowsRuntime");
                Type writerType = Type.GetType("Windows.Storage.Streams.DataWriter, Windows.Storage.Streams, ContentType=WindowsRuntime");
                Type decoderType = Type.GetType("Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime");
                Type pixelFormatType = Type.GetType("Windows.Graphics.Imaging.BitmapPixelFormat, Windows.Graphics.Imaging, ContentType=WindowsRuntime");
                Type alphaModeType = Type.GetType("Windows.Graphics.Imaging.BitmapAlphaMode, Windows.Graphics.Imaging, ContentType=WindowsRuntime");
                if (engineType == null || ocrResultType == null || ocrLineType == null || streamType == null ||
                    writerType == null || decoderType == null)
                    throw new PlatformNotSupportedException(MissingLanguageMessage);

                object engine = CreateBestEngine(engineType);
                double scaleFactor;
                byte[] prepared = PreparePngForOcr(png, out scaleFactor);

                using (var stream = (IDisposable)Activator.CreateInstance(streamType))
                {
                    MethodInfo writeBytes = FindMethod(writerType, "WriteBytes", BindingFlags.Public | BindingFlags.Instance, 1);
                    MethodInfo storeAsync = FindMethod(writerType, "StoreAsync", BindingFlags.Public | BindingFlags.Instance, 0);
                    MethodInfo flushAsync = FindMethod(writerType, "FlushAsync", BindingFlags.Public | BindingFlags.Instance, 0);
                    MethodInfo detachStream = FindMethod(writerType, "DetachStream", BindingFlags.Public | BindingFlags.Instance, 0);
                    using (var writer = (IDisposable)Activator.CreateInstance(writerType, new[] { stream }))
                    {
                        writeBytes.Invoke(writer, new object[] { prepared });
                        Await(storeAsync.Invoke(writer, null), storeAsync.ReturnType);
                        Await(flushAsync.Invoke(writer, null), flushAsync.ReturnType);
                        // Detach before disposing DataWriter, otherwise WinRT closes the underlying InMemoryRandomAccessStream (RO_E_CLOSED).
                        detachStream.Invoke(writer, null);
                    }
                    FindMethod(streamType, "Seek", BindingFlags.Public | BindingFlags.Instance, 1).Invoke(stream, new object[] { (ulong)0 });
                    MethodInfo createDecoder = FindMethod(decoderType, "CreateAsync", BindingFlags.Public | BindingFlags.Static, 1);
                    object decoder = Await(createDecoder.Invoke(null, new[] { stream }), createDecoder.ReturnType);
                    object bitmap = null;
                    try
                    {
                        MethodInfo getBitmap2 = (pixelFormatType != null && alphaModeType != null)
                            ? FindMethod(decoderType, "GetSoftwareBitmapAsync", BindingFlags.Public | BindingFlags.Instance, 2) : null;
                        if (getBitmap2 != null)
                        {
                            object bgra8 = Enum.Parse(pixelFormatType, "Bgra8");
                            object premul = Enum.Parse(alphaModeType, "Premultiplied");
                            bitmap = Await(getBitmap2.Invoke(decoder, new[] { bgra8, premul }), getBitmap2.ReturnType);
                        }
                        else
                        {
                            MethodInfo getBitmap0 = FindMethod(decoderType, "GetSoftwareBitmapAsync", BindingFlags.Public | BindingFlags.Instance, 0);
                            bitmap = Await(getBitmap0.Invoke(decoder, null), getBitmap0.ReturnType);
                        }

                        MethodInfo recognizeAsync = FindMethod(engineType, "RecognizeAsync", BindingFlags.Public | BindingFlags.Instance, 1);
                        object result = Await(recognizeAsync.Invoke(engine, new[] { bitmap }), recognizeAsync.ReturnType);
                        var regions = new List<OcrRegion>();
                        PropertyInfo linesProp = ocrResultType.GetProperty("Lines");
                        PropertyInfo lineTextProp = ocrLineType.GetProperty("Text");
                        PropertyInfo lineRectProp = ocrLineType.GetProperty("BoundingRect");
                        PropertyInfo wordsProp = ocrLineType.GetProperty("Words");
                        Type wordType = Type.GetType("Windows.Media.Ocr.OcrWord, Windows.Media.Ocr, ContentType=WindowsRuntime");
                        PropertyInfo wordTextProp = wordType == null ? null : wordType.GetProperty("Text");
                        PropertyInfo wordRectProp = wordType == null ? null : wordType.GetProperty("BoundingRect");
                        var enumerable = linesProp == null ? null : linesProp.GetValue(result, null) as System.Collections.IEnumerable;
                        if (enumerable != null)
                        {
                            foreach (object line in enumerable)
                            {
                                // Group words into clean line-level blocks matching macOS Vision VNRecognizedTextObservation!
                                string lineText = lineTextProp == null ? "" : Convert.ToString(lineTextProp.GetValue(line, null));
                                string cleanedLine = NormalizeCjkLineText(lineText);
                                double minX = double.MaxValue, minY = double.MaxValue, maxX = double.MinValue, maxY = double.MinValue;
                                bool hasRect = false;

                                var words = wordsProp == null ? null : wordsProp.GetValue(line, null) as System.Collections.IEnumerable;
                                var wordTexts = new List<string>();
                                if (words != null && wordRectProp != null)
                                {
                                    foreach (object word in words)
                                    {
                                        if (wordTextProp != null)
                                        {
                                            string wt = Convert.ToString(wordTextProp.GetValue(word, null));
                                            if (!string.IsNullOrWhiteSpace(wt)) wordTexts.Add(wt.Trim());
                                        }
                                        OcrRegion wr = ToRegion("", wordRectProp.GetValue(word, null), scaleFactor);
                                        if (wr != null && wr.Width > 0 && wr.Height > 0)
                                        {
                                            if (wr.X < minX) minX = wr.X;
                                            if (wr.Y < minY) minY = wr.Y;
                                            if (wr.X + wr.Width > maxX) maxX = wr.X + wr.Width;
                                            if (wr.Y + wr.Height > maxY) maxY = wr.Y + wr.Height;
                                            hasRect = true;
                                        }
                                    }
                                }

                                if (string.IsNullOrEmpty(cleanedLine) && wordTexts.Count > 0)
                                    cleanedLine = NormalizeCjkLineText(string.Join(" ", wordTexts.ToArray()));

                                if (!hasRect && lineRectProp != null)
                                {
                                    OcrRegion lr = ToRegion(cleanedLine, lineRectProp.GetValue(line, null), scaleFactor);
                                    if (lr != null && !string.IsNullOrEmpty(lr.Text))
                                        regions.Add(lr);
                                }
                                else if (hasRect && !string.IsNullOrEmpty(cleanedLine))
                                {
                                    regions.Add(new OcrRegion
                                    {
                                        Text = cleanedLine,
                                        X = minX,
                                        Y = minY,
                                        Width = Math.Max(2, maxX - minX),
                                        Height = Math.Max(2, maxY - minY)
                                    });
                                }
                            }
                        }
                        // Reading order: top-to-bottom, then left-to-right for same-row columns
                        regions.Sort(delegate(OcrRegion a, OcrRegion b)
                        {
                            double lineTol = Math.Max(4.0, Math.Min(a.Height, b.Height) * 0.45);
                            if (Math.Abs(a.Y - b.Y) <= lineTol) return a.X.CompareTo(b.X);
                            return a.Y.CompareTo(b.Y);
                        });
                        return regions;
                    }
                    finally
                    {
                        var disp = bitmap as IDisposable;
                        if (disp != null) disp.Dispose();
                    }
                }
            }
            catch (TargetInvocationException ex)
            {
                Exception inner = ex.InnerException;
                throw new InvalidOperationException(inner == null ? MissingLanguageMessage : inner.Message, inner);
            }
        }

        static OcrRegion ToRegion(string text, object rect, double scaleFactor)
        {
            if (rect == null) return null;
            Type type = rect.GetType();
            PropertyInfo x = type.GetProperty("X");
            PropertyInfo y = type.GetProperty("Y");
            PropertyInfo width = type.GetProperty("Width");
            PropertyInfo height = type.GetProperty("Height");
            if (x == null || y == null || width == null || height == null) return null;
            double inv = scaleFactor > 0 ? (1.0 / scaleFactor) : 1.0;
            return new OcrRegion
            {
                Text = text == null ? "" : text.Trim(),
                X = Convert.ToDouble(x.GetValue(rect, null)) * inv,
                Y = Convert.ToDouble(y.GetValue(rect, null)) * inv,
                Width = Convert.ToDouble(width.GetValue(rect, null)) * inv,
                Height = Convert.ToDouble(height.GetValue(rect, null)) * inv
            };
        }

        static MethodInfo FindMethod(Type type, string name, BindingFlags flags, int paramCount)
        {
            foreach (MethodInfo m in type.GetMethods(flags))
            {
                if (m.Name == name && m.GetParameters().Length == paramCount) return m;
            }
            throw new MissingMethodException(type.FullName, name + "(" + paramCount + ")");
        }

        static object Await(object operation, Type declaredReturnType)
        {
            if (operation == null) throw new InvalidOperationException(MissingLanguageMessage);
            Type asyncInfoType = Type.GetType("Windows.Foundation.IAsyncInfo, Windows.Foundation, ContentType=WindowsRuntime");
            Type opType = declaredReturnType ?? operation.GetType();
            PropertyInfo statusProp = (asyncInfoType == null ? null : asyncInfoType.GetProperty("Status")) ?? opType.GetProperty("Status") ?? operation.GetType().GetProperty("Status");
            PropertyInfo errorProp = (asyncInfoType == null ? null : asyncInfoType.GetProperty("ErrorCode")) ?? opType.GetProperty("ErrorCode");
            DateTime until = DateTime.UtcNow.AddSeconds(15);
            while (statusProp != null && Convert.ToInt32(statusProp.GetValue(operation, null)) == 0)
            {
                if (DateTime.UtcNow > until) throw new TimeoutException("Windows OCR 超时");
                Thread.Sleep(10);
            }
            int code = statusProp == null ? 1 : Convert.ToInt32(statusProp.GetValue(operation, null));
            try
            {
                if (code == 3)
                {
                    Exception err = errorProp == null ? null : errorProp.GetValue(operation, null) as Exception;
                    throw new InvalidOperationException(err == null || string.IsNullOrEmpty(err.Message) ? MissingLanguageMessage : err.Message, err);
                }
                if (code == 2) throw new OperationCanceledException("文字识别已取消");
                MethodInfo get = opType.GetMethod("GetResults", Type.EmptyTypes) ?? operation.GetType().GetMethod("GetResults", Type.EmptyTypes);
                return get == null ? null : get.Invoke(operation, null);
            }
            finally
            {
                var d = operation as IDisposable;
                if (d != null) d.Dispose();
            }
        }
    }
}
