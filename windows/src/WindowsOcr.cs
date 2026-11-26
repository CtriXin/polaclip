using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.IO;

namespace PolaClip
{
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

        public static string Recognize(byte[] png)
        {
            if (png == null || png.Length < 8) throw new InvalidOperationException("图片数据无效");
            try
            {
                Type engineType = Type.GetType("Windows.Media.Ocr.OcrEngine, Windows.Media.Ocr, ContentType=WindowsRuntime");
                Type streamType = Type.GetType("Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType=WindowsRuntime");
                if (engineType == null || streamType == null) throw new PlatformNotSupportedException(MissingLanguageMessage);
                object engine = engineType.GetMethod("TryCreateFromUserProfileLanguages", BindingFlags.Public | BindingFlags.Static).Invoke(null, null);
                if (engine == null)
                {
                    var langs = engineType.GetProperty("AvailableRecognizerLanguages").GetValue(null, null) as System.Collections.IEnumerable;
                    var names = new List<string>();
                    if (langs != null) foreach (object lang in langs) names.Add(Convert.ToString(lang.GetType().GetProperty("LanguageTag").GetValue(lang, null)));
                    string preferred = SelectPreferredLanguageTag(names);
                    if (preferred == null) throw new InvalidOperationException(MissingLanguageMessage);
                    Type languageType = Type.GetType("Windows.Globalization.Language, Windows.Globalization, ContentType=WindowsRuntime");
                    object language = Activator.CreateInstance(languageType, new object[] { preferred });
                    engine = engineType.GetMethod("TryCreateFromLanguage", BindingFlags.Public | BindingFlags.Static).Invoke(null, new[] { language });
                }
                if (engine == null) throw new InvalidOperationException(MissingLanguageMessage);
                using (var stream = (IDisposable)Activator.CreateInstance(streamType))
                {
                    Type writerType = Type.GetType("Windows.Storage.Streams.DataWriter, Windows.Storage.Streams, ContentType=WindowsRuntime");
                    using (var writer = (IDisposable)Activator.CreateInstance(writerType, new[] { stream }))
                    {
                        writerType.GetMethod("WriteBytes").Invoke(writer, new object[] { png });
                        Await(writerType.GetMethod("StoreAsync").Invoke(writer, null));
                        Await(writerType.GetMethod("FlushAsync").Invoke(writer, null));
                    }
                    streamType.GetMethod("Seek").Invoke(stream, new object[] { (ulong)0 });
                    Type decoderType = Type.GetType("Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime");
                    object decoder = Await(decoderType.GetMethod("CreateAsync", BindingFlags.Public | BindingFlags.Static).Invoke(null, new[] { stream }));
                    object bitmap = Await(decoderType.GetMethod("GetSoftwareBitmapAsync").Invoke(decoder, null));
                    Type bitmapType = bitmap.GetType();
                    object result = Await(engineType.GetMethod("RecognizeAsync").Invoke(engine, new[] { bitmap }));
                    var lines = new List<string>();
                    var enumerable = result.GetType().GetProperty("Lines").GetValue(result, null) as System.Collections.IEnumerable;
                    if (enumerable != null) foreach (object line in enumerable)
                    {
                        object text = line.GetType().GetProperty("Text").GetValue(line, null);
                        lines.Add(Convert.ToString(text));
                    }
                    return JoinLines(lines);
                }
            }
            catch (TargetInvocationException ex) { throw new InvalidOperationException(ex.InnerException == null ? MissingLanguageMessage : ex.InnerException.Message); }
        }

        static object Await(object operation)
        {
            if (operation == null) throw new InvalidOperationException(MissingLanguageMessage);
            Type t = operation.GetType();
            PropertyInfo status = t.GetProperty("Status");
            DateTime until = DateTime.UtcNow.AddSeconds(15);
            while (status != null && Convert.ToInt32(status.GetValue(operation, null)) == 0)
            {
                if (DateTime.UtcNow > until) throw new TimeoutException("Windows OCR 超时");
                Thread.Sleep(10);
            }
            int code = status == null ? 1 : Convert.ToInt32(status.GetValue(operation, null));
            try
            {
                if (code == 3) throw new InvalidOperationException(MissingLanguageMessage);
                MethodInfo get = t.GetMethod("GetResults");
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
