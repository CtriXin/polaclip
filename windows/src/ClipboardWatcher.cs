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
    /// the clipboard has settled, and receives global drawer and capture hotkeys.
    sealed class ClipboardWatcher
    {
        static DateTime ignoreUntil = DateTime.MinValue;
        static readonly uint fmtExclude = RegisterClipboardFormatW("ExcludeClipboardContentFromMonitorProcessing");

        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        static extern uint RegisterClipboardFormatW(string lpszFormat);
        [System.Runtime.InteropServices.DllImport("user32.dll")]
        static extern bool IsClipboardFormatAvailable(uint format);

        readonly HwndSource window;
        readonly RegisteredHotkey toggle, capture;
        readonly DispatcherTimer settle = new DispatcherTimer();
        ulong lastImageHash;
        DateTime lastImageAt;

        public Action<string> OnText;
        public Action<byte[]> OnImage;
        public bool HotKeyRegistered { get { return toggle.Registered; } }
        public bool CaptureHotKeyRegistered { get { return capture.Registered; } }

        /// Our own writes (copying a card, an OTP) must not be caught and re-sent.
        public static void IgnoreNext()
        {
            ignoreUntil = DateTime.UtcNow.AddSeconds(1);
        }

        public ClipboardWatcher(Action onToggle, Action onCapture, CustomTriggerSettings triggers)
        {
            var p = new HwndSourceParameters("PolaClipMessages") { ParentWindow = Native.HWND_MESSAGE, Width = 0, Height = 0 };
            window = new HwndSource(p);
            toggle = new RegisteredHotkey(window.Handle, 0x504C, onToggle, triggers.DrawerHotkey);
            capture = new RegisteredHotkey(window.Handle, 0x504E, onCapture, triggers.CaptureHotkey);
            window.AddHook(WndProc);
            Native.AddClipboardFormatListener(window.Handle);
            settle.Interval = TimeSpan.FromSeconds(0.15);
            settle.Tick += delegate { settle.Stop(); Read(); };
        }

        public bool TrySetHotkey(bool forCapture, ShortcutHotkey next)
        {
            return (forCapture ? capture : toggle).TryChange(next);
        }

        public void PauseHotkeys(bool paused)
        {
            toggle.SetPaused(paused);
            capture.SetPaused(paused);
        }

        public void Dispose()
        {
            settle.Stop();
            Native.RemoveClipboardFormatListener(window.Handle);
            PauseHotkeys(true);
            window.Dispose();
        }

        IntPtr WndProc(IntPtr hwnd, int msg, IntPtr w, IntPtr l, ref bool handled)
        {
            if (msg == Native.WM_HOTKEY)
                handled = toggle.Dispatch(w.ToInt32(), l.ToInt32()) || capture.Dispatch(w.ToInt32(), l.ToInt32());
            else if (msg == Native.WM_CLIPBOARDUPDATE && DateTime.UtcNow > ignoreUntil && !OwnedByUs())
            {
                settle.Stop();
                settle.Start();
            }
            return IntPtr.Zero;
        }

        sealed class RegisteredHotkey
        {
            readonly IntPtr hwnd;
            readonly int firstId;
            readonly Action activate;
            ShortcutHotkey hotkey;
            int id;

            public bool Registered { get; private set; }

            public RegisteredHotkey(IntPtr hwnd, int firstId, Action activate, ShortcutHotkey initial)
            {
                this.hwnd = hwnd;
                this.firstId = firstId;
                this.activate = activate;
                hotkey = initial;
                id = firstId;
                SetPaused(false);
            }

            public bool TryChange(ShortcutHotkey next)
            {
                if (hotkey.Equals(next) && (Registered || !next.IsSet)) return true;
                // Keep the old binding until Windows has accepted its replacement.
                int nextId = id == firstId ? firstId + 1 : firstId;
                if (next.IsSet && !Register(nextId, next)) return false;
                SetPaused(true);
                id = nextId;
                hotkey = next;
                Registered = next.IsSet;
                return true;
            }

            public void SetPaused(bool paused)
            {
                if (paused && Registered)
                {
                    Native.UnregisterHotKey(hwnd, id);
                    Registered = false;
                }
                else if (!paused && !Registered && hotkey.IsSet) Registered = Register(id, hotkey);
            }

            bool Register(int keyId, ShortcutHotkey key)
            {
                return key.IsValid && Native.RegisterHotKey(hwnd, keyId, (uint)key.Modifiers | Native.MOD_NOREPEAT, key.VirtualKey);
            }

            public bool Dispatch(int keyId, int combination)
            {
                if (!Registered || keyId != id || (uint)(combination >> 16) != hotkey.VirtualKey
                    || ((uint)combination & 0xF) != (uint)hotkey.Modifiers) return false;
                if (activate != null) activate();
                return true;
            }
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
