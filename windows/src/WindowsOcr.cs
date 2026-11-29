using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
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
            return string.Join("\n", (lines ?? Enumerable.Empty<string>()).Where(x => x != null).Select(x => x.Trim()).Where(x => x.Length > 0)).Trim();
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

        public static string Recognize(byte[] png)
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
                Type languageType = Type.GetType("Windows.Globalization.Language, Windows.Globalization, ContentType=WindowsRuntime");
                if (engineType == null || ocrResultType == null || ocrLineType == null || streamType == null || writerType == null || decoderType == null)
                    throw new PlatformNotSupportedException(MissingLanguageMessage);

                object engine = engineType.GetMethod("TryCreateFromUserProfileLanguages", BindingFlags.Public | BindingFlags.Static, null, Type.EmptyTypes, null).Invoke(null, null);
                if (engine == null && languageType != null)
                {
                    var langs = engineType.GetProperty("AvailableRecognizerLanguages", BindingFlags.Public | BindingFlags.Static).GetValue(null, null) as System.Collections.IEnumerable;
                    var names = new List<string>();
                    PropertyInfo tagProp = languageType.GetProperty("LanguageTag");
                    if (langs != null && tagProp != null)
                        foreach (object lang in langs) names.Add(Convert.ToString(tagProp.GetValue(lang, null)));
                    string preferred = SelectPreferredLanguageTag(names);
                    if (preferred == null) throw new InvalidOperationException(MissingLanguageMessage);
                    object language = Activator.CreateInstance(languageType, new object[] { preferred });
                    MethodInfo tryFromLang = FindMethod(engineType, "TryCreateFromLanguage", BindingFlags.Public | BindingFlags.Static, 1);
                    engine = tryFromLang.Invoke(null, new[] { language });
                }
                if (engine == null) throw new InvalidOperationException(MissingLanguageMessage);

                using (var stream = (IDisposable)Activator.CreateInstance(streamType))
                {
                    MethodInfo writeBytes = FindMethod(writerType, "WriteBytes", BindingFlags.Public | BindingFlags.Instance, 1);
                    MethodInfo storeAsync = FindMethod(writerType, "StoreAsync", BindingFlags.Public | BindingFlags.Instance, 0);
                    MethodInfo flushAsync = FindMethod(writerType, "FlushAsync", BindingFlags.Public | BindingFlags.Instance, 0);
                    MethodInfo detachStream = FindMethod(writerType, "DetachStream", BindingFlags.Public | BindingFlags.Instance, 0);
                    using (var writer = (IDisposable)Activator.CreateInstance(writerType, new[] { stream }))
                    {
                        writeBytes.Invoke(writer, new object[] { png });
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
                            ? FindMethod(decoderType, "GetSoftwareBitmapAsync", BindingFlags.Public | BindingFlags.Instance, 2)
                            : null;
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
                        var lines = new List<string>();
                        PropertyInfo linesProp = ocrResultType.GetProperty("Lines");
                        PropertyInfo textProp = ocrLineType.GetProperty("Text");
                        var enumerable = linesProp == null ? null : linesProp.GetValue(result, null) as System.Collections.IEnumerable;
                        if (enumerable != null && textProp != null)
                        {
                            foreach (object line in enumerable)
                            {
                                object text = textProp.GetValue(line, null);
                                lines.Add(Convert.ToString(text));
                            }
                        }
                        return JoinLines(lines);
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

                object engine = engineType.GetMethod("TryCreateFromUserProfileLanguages", BindingFlags.Public | BindingFlags.Static, null, Type.EmptyTypes, null).Invoke(null, null);
                if (engine == null) throw new InvalidOperationException(MissingLanguageMessage);

                using (var stream = (IDisposable)Activator.CreateInstance(streamType))
                {
                    MethodInfo writeBytes = FindMethod(writerType, "WriteBytes", BindingFlags.Public | BindingFlags.Instance, 1);
                    MethodInfo storeAsync = FindMethod(writerType, "StoreAsync", BindingFlags.Public | BindingFlags.Instance, 0);
                    MethodInfo flushAsync = FindMethod(writerType, "FlushAsync", BindingFlags.Public | BindingFlags.Instance, 0);
                    MethodInfo detachStream = FindMethod(writerType, "DetachStream", BindingFlags.Public | BindingFlags.Instance, 0);
                    using (var writer = (IDisposable)Activator.CreateInstance(writerType, new[] { stream }))
                    {
                        writeBytes.Invoke(writer, new object[] { png });
                        Await(storeAsync.Invoke(writer, null), storeAsync.ReturnType);
                        Await(flushAsync.Invoke(writer, null), flushAsync.ReturnType);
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
                                var words = wordsProp == null ? null : wordsProp.GetValue(line, null) as System.Collections.IEnumerable;
                                bool addedWord = false;
                                if (words != null && wordTextProp != null && wordRectProp != null)
                                {
                                    foreach (object word in words)
                                    {
                                        string wordText = Convert.ToString(wordTextProp.GetValue(word, null));
                                        object rect = wordRectProp.GetValue(word, null);
                                        OcrRegion region = ToRegion(wordText, rect);
                                        if (region != null && !string.IsNullOrEmpty(region.Text))
                                        {
                                            regions.Add(region);
                                            addedWord = true;
                                        }
                                    }
                                }
                                if (!addedWord && lineTextProp != null && lineRectProp != null)
                                {
                                    OcrRegion region = ToRegion(Convert.ToString(lineTextProp.GetValue(line, null)), lineRectProp.GetValue(line, null));
                                    if (region != null && !string.IsNullOrEmpty(region.Text)) regions.Add(region);
                                }
                            }
                        }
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

        static OcrRegion ToRegion(string text, object rect)
        {
            if (rect == null) return null;
            Type type = rect.GetType();
            PropertyInfo x = type.GetProperty("X");
            PropertyInfo y = type.GetProperty("Y");
            PropertyInfo width = type.GetProperty("Width");
            PropertyInfo height = type.GetProperty("Height");
            if (x == null || y == null || width == null || height == null) return null;
            return new OcrRegion
            {
                Text = text == null ? "" : text.Trim(),
                X = Convert.ToDouble(x.GetValue(rect, null)),
                Y = Convert.ToDouble(y.GetValue(rect, null)),
                Width = Convert.ToDouble(width.GetValue(rect, null)),
                Height = Convert.ToDouble(height.GetValue(rect, null))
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
