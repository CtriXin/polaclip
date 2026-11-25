using System;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace PolaClip
{
    /// Listens for clipboard changes on a hidden message-only window, reads text / bare images once
    /// the clipboard has settled, and owns the global "toggle drawer" hotkey (Ctrl+Alt+P).
    sealed class ClipboardWatcher
    {
        static DateTime ignoreUntil = DateTime.MinValue;
        static readonly uint fmtExclude = RegisterClipboardFormatW("ExcludeClipboardContentFromMonitorProcessing");

        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        static extern uint RegisterClipboardFormatW(string lpszFormat);
        [System.Runtime.InteropServices.DllImport("user32.dll")]
        static extern bool IsClipboardFormatAvailable(uint format);

        const int ToggleKeyId = 0x504C;      // 'PL'
        readonly HwndSource window;
        readonly Action onToggle;
        readonly DispatcherTimer settle = new DispatcherTimer();
        ulong lastImageHash;
        DateTime lastImageAt;

        public Action<string> OnText;
        public Action<byte[]> OnImage;
        public bool HotKeyRegistered { get; private set; }

        /// Our own writes (copying a card, an OTP) must not be caught and re-sent.
        public static void IgnoreNext()
        {
            ignoreUntil = DateTime.UtcNow.AddSeconds(1);
        }

        public ClipboardWatcher(Action onToggle)
        {
            this.onToggle = onToggle;
            var p = new HwndSourceParameters("PolaClipMessages") { ParentWindow = Native.HWND_MESSAGE, Width = 0, Height = 0 };
            window = new HwndSource(p);
            window.AddHook(WndProc);
            Native.AddClipboardFormatListener(window.Handle);
            HotKeyRegistered = Native.RegisterHotKey(window.Handle, ToggleKeyId,
                Native.MOD_CONTROL | Native.MOD_ALT | Native.MOD_NOREPEAT, (uint)'P');
            settle.Interval = TimeSpan.FromSeconds(0.15);
            settle.Tick += delegate { settle.Stop(); Read(); };
        }

        public void Dispose()
        {
            Native.RemoveClipboardFormatListener(window.Handle);
            Native.UnregisterHotKey(window.Handle, ToggleKeyId);
            window.Dispose();
        }

        IntPtr WndProc(IntPtr hwnd, int msg, IntPtr w, IntPtr l, ref bool handled)
        {
            if (msg == Native.WM_HOTKEY && w.ToInt32() == ToggleKeyId)
            {
                if (onToggle != null) onToggle();
                handled = true;
            }
            else if (msg == Native.WM_CLIPBOARDUPDATE && DateTime.UtcNow > ignoreUntil && !OwnedByUs())
            {
                settle.Stop();
                settle.Start();
            }
            return IntPtr.Zero;
        }

        static bool OwnedByUs()
        {
            IntPtr owner = Native.GetClipboardOwner();
            if (owner == IntPtr.Zero) return false;
            uint pid;
            Native.GetWindowThreadProcessId(owner, out pid);
            return pid == (uint)Process.GetCurrentProcess().Id;
        }

        static BitmapSource Opaque(BitmapSource image)
        {
            if (image.Format != System.Windows.Media.PixelFormats.Bgra32 && image.Format != System.Windows.Media.PixelFormats.Pbgra32)
                return image;
            int stride = image.PixelWidth * 4;
            var px = new byte[stride * image.PixelHeight];
            image.CopyPixels(px, stride, 0);
            for (int i = 3; i < px.Length; i += 4)
                if (px[i] != 0) return image;
            var opaque = new FormatConvertedBitmap(image, System.Windows.Media.PixelFormats.Bgr32, null, 0);
            opaque.Freeze();
            return opaque;
        }

        static ulong Hash(BitmapSource image)
        {
            var bgr = new FormatConvertedBitmap(image, System.Windows.Media.PixelFormats.Bgr32, null, 0);
            int stride = image.PixelWidth * 4;
            var px = new byte[stride * image.PixelHeight];
            bgr.CopyPixels(px, stride, 0);
            ulong h = 14695981039346656037UL ^ (ulong)(image.PixelWidth * 31 + image.PixelHeight);
            for (int i = 0; i < px.Length; i += 3)
            {
                h ^= px[i];
                h *= 1099511628211UL;
            }
            return h;
        }

        public static byte[] EncodePng(BitmapSource image)
        {
            var enc = new PngBitmapEncoder();
            enc.Frames.Add(BitmapFrame.Create(image));
            using (var ms = new MemoryStream())
            {
                enc.Save(ms);
                return ms.ToArray();
            }
        }

        void Read()
        {
            // Password managers flag their clipboard writes: never touch those.
            if (fmtExclude != 0 && IsClipboardFormatAvailable(fmtExclude)) return;

            BitmapSource image = null;
            string text = null;
            for (int attempt = 0; attempt < 4 && image == null && text == null; attempt++)
            {
                try
                {
                    var data = Clipboard.GetDataObject();
                    if (data == null) return;
                    if (data.GetDataPresent(DataFormats.FileDrop)) return;
                    if (data.GetDataPresent(DataFormats.UnicodeText))
                    {
                        text = Clipboard.GetText();
                        break;
                    }
                    // A bare bitmap only: pictures copied from a browser also carry HTML.
                    if (data.GetDataPresent(DataFormats.Html) || data.GetDataPresent(DataFormats.Rtf)) return;
                    if (data.GetDataPresent("PNG"))
                    {
                        var stream = data.GetData("PNG") as MemoryStream;
                        if (stream != null)
                        {
                            var dec = BitmapDecoder.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                            image = dec.Frames[0];
                        }
                    }
                    if (image == null && data.GetDataPresent(DataFormats.Bitmap)) image = Clipboard.GetImage();
                    if (image == null) return;
                }
                catch (System.Runtime.InteropServices.COMException)
                {
                    System.Threading.Thread.Sleep(40);   // someone else holds the clipboard
                }
                catch (Exception) { return; }
            }

            if (text != null)
            {
                if (text.Trim().Length > 0 && OnText != null) OnText(text);
                return;
            }
            if (image == null) return;
            image = Opaque(image);
            ulong hash = Hash(image);
            if (hash == lastImageHash && (DateTime.UtcNow - lastImageAt).TotalSeconds < 10) return;
            lastImageHash = hash;
            lastImageAt = DateTime.UtcNow;
            try
            {
                byte[] png = EncodePng(image);
                if (OnImage != null) OnImage(png);
            }
            catch (Exception) { }
        }
    }
}
