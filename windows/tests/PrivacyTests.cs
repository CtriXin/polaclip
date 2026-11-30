using System;
using System.IO;
using System.Linq;
using System.Threading;
using PolaClip;

/// Logic tests for the discreet-feedback rules, the bounded SyncTemp LRU and the hub's per-subscriber outbox.
/// Run from ZipperTest.Main (tools/run-tests.sh).
static class PrivacyTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    public static int Run()
    {
        failures = 0;
        Feedbacks();
        Temp();
        Queue();
        return failures;
    }

    static void Feedbacks()
    {
        Check(Feedback.ParseMode(null) == SyncFeedbackMode.BreathOnly, "default feedback mode is BreathOnly (restrained top glow)");
        Check(Feedback.ParseMode("capsule") == SyncFeedbackMode.Capsule && Feedback.ParseMode("silent") == SyncFeedbackMode.Silent, "mode keys parse");
        foreach (SyncFeedbackMode m in Enum.GetValues(typeof(SyncFeedbackMode)))
            Check(Feedback.ParseMode(Feedback.ModeKey(m)) == m, "mode round-trips: " + m);

        Check(Feedback.LocalCapsule == "已收入拍立贴", "local capsule text");
        Check(Feedback.RemoteCapsule("Xin-Mac", true) == "来自 Xin-Mac · 收到新照片", "remote photo capsule text");
        Check(Feedback.RemoteCapsule("Xin-Mac", false) == "来自 Xin-Mac · 收到 1 项新内容", "remote content capsule text");
        string nasty = Feedback.RemoteCapsule("Pixel\r\n 9\tPro with a very long device name", false);
        Check(nasty.IndexOfAny(new[] { '\r', '\n', '\t' }) < 0 && nasty.Length < 40, "device name is sanitized + truncated");
        Check(Feedback.SafeDevice("   ") == "其他设备", "blank device name falls back");

        Check(Feedback.OtpTitle("123456", false, 60) == "验证码已就绪 · 60秒后自动清除", "OTP title default text");
        Check(!Feedback.OtpTitle("123456", false, 33).Contains("123456") && !Feedback.OtpSub("Pixel", false, true, 33).Contains("123456"), "OTP digits hidden by default");
        Check(Feedback.OtpSub("Pixel", false, true, 60) == "来自 Pixel · 按 Ctrl+V 直接粘贴", "OTP sub default text");
        Check(Feedback.OtpTitle("123456", true, 60) == "123456", "OTP digits shown only when opted in");
        Check(Feedback.OtpSeconds(0) == 60 && Feedback.OtpSeconds(600) == 60 && Feedback.OtpSeconds(20) == 20, "OTP lifetime capped at 60s");
    }

    static void Temp()
    {
        // The system temp path can have a symlink ancestor on macOS.
        string dir = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "polaclip-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            DateTime now = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            var store = new TempStore(dir, 3, 1000);
            store.Now = () => now;
            byte[] b = new byte[100];
            string p1 = store.Put("a.png", b);
            store.Put("b.png", b); store.Put("c.png", b);
            Check(File.Exists(p1) && store.FileCount == 3, "files are written under the store");
            store.Put("d.png", b);
            Check(store.FileCount == 3 && !store.Exists("a.png") && store.Exists("d.png"), "LRU evicts the oldest over the file budget");

            store.PinFor("b.png", TimeSpan.FromMinutes(5));      // oldest is now b (a gone) but pinned (outbound drag)
            store.Put("e.png", b);
            Check(store.Exists("b.png") && !store.Exists("c.png") && store.FileCount == 3, "a pinned file survives eviction");
            now = now.AddMinutes(6);                              // pin expires
            store.Put("f.png", b); store.Put("g.png", b);
            Check(!store.Exists("b.png") && store.FileCount == 3, "an expired pin no longer protects it");

            var big = new TempStore(dir + "-big", 100, 250);
            big.Put("x", new byte[120]); big.Put("y", new byte[120]); big.Put("z", new byte[120]);
            Check(big.FileCount == 2, "byte budget bounds the folder");
            big.Clean();
            Check(big.FileCount == 0, "Clean() wipes everything");

            Check(!TempStore.SafeName("../../etc/passwd").Contains("/") && !TempStore.SafeName("..\\x").Contains("\\"), "names cannot traverse");
            string evil = store.Put("..\\..\\evil.png", b);
            Check(Path.GetDirectoryName(evil) == dir, "a hostile name stays inside the store");
            try { Directory.Delete(dir + "-big", true); } catch (Exception) { }
        }
        finally { try { Directory.Delete(dir, true); } catch (Exception) { } }
    }

    static void Queue()
    {
        var q = new FrameQueue(3, 1000);
        Check(q.Enqueue(new byte[10]) && q.Enqueue(new byte[10]) && q.Enqueue(new byte[10]), "queue accepts up to its frame limit");
        Check(!q.Enqueue(new byte[10]) && q.IsClosed, "overflow closes the queue (slow subscriber is dropped)");
        Check(q.Dequeue() == null, "a closed queue drains to null");

        var q2 = new FrameQueue(10, 100);
        Check(q2.Enqueue(new byte[60]) && !q2.Enqueue(new byte[60]), "byte budget overflow is detected");

        var q3 = new FrameQueue(10, 1000);
        byte[] got = null;
        var t = new Thread(() => { got = q3.Dequeue(); });
        t.Start();
        Thread.Sleep(50);
        q3.Enqueue(new byte[] { 7 });
        t.Join(2000);
        Check(got != null && got[0] == 7, "writer wakes up when a frame arrives (order preserved)");
        var t2 = new Thread(() => { got = q3.Dequeue(); });
        t2.Start(); Thread.Sleep(50); q3.Close();
        Check(t2.Join(2000) && got == null, "Close() releases a blocked writer");
    }
}
