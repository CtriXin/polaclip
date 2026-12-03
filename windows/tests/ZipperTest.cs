using System;
using PolaClip;

/// Exercises the zipper state machine with a simulated 60 Hz pointer. Build/run: tools/run-tests.sh
static class ZipperTest
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    // Simulated pointer: x in the zone (zone = x 0..16), y moves per script; returns the final state.
    sealed class Sim
    {
        public readonly ZipperGesture Z = new ZipperGesture(new ZipperConfig());
        public double T = 1000, X = 8, Y = 500;   // start somewhere with t>0
        public bool Down;
        public bool InZone = true;
        public readonly System.Collections.Generic.List<ZipperState> Seen = new System.Collections.Generic.List<ZipperState>();
        public Sim() { Z.StateChanged += s => Seen.Add(s); }
        public void Step(double dtMs, double dx = 0, double dy = 0)
        {
            T += dtMs; X += dx; Y += dy;
            Z.Update(T, X, Y, InZone && X >= 0 && X <= 16, Down);
        }
        public void Hold(double ms) { for (double t = 0; t < ms; t += 16.7) Step(16.7); }
        public void MoveDown(double px, double ms)
        {
            int n = Math.Max(1, (int)(ms / 16.7));
            for (int i = 0; i < n; i++) Step(16.7, 0, px / n);
        }
        public bool Saw(ZipperState s) { return Seen.Contains(s); }
    }

    static void Main()
    {
        Check(SecretDetector.LooksSecret("AA~rXL.6T50^UGO"), "secret: 8 character strong password");
        Check(SecretDetector.LooksSecret("Ab1!Cd2@"), "secret: 15 character strong password");
        Check(!SecretDetector.LooksSecret(@"C:\Users\Example\File1!.txt"), "secret: Windows path rejected");
        Check(!SecretDetector.LooksSecret("/usr/local/File1!"), "secret: Unix path rejected");
        Check(!SecretDetector.LooksSecret("https://example.com/Abc1!"), "secret: URL rejected");
        Check(!SecretDetector.LooksSecret("Report1!.pdf"), "secret: filename rejected");
        Check(!SecretDetector.LooksSecret("Ab1!Ab1!Ab1!"), "secret: repeated sequence rejected");
        Check(!SecretDetector.LooksSecret("hello123"), "secret: simple string rejected");
#if NET8_0_OR_GREATER
        SecretOverrides.SetTestKey(new byte[32]);
#endif
        string marked = SecretOverrides.Add("", "sample");
        Check(!SecretOverrides.Effective(true, false, marked, "sample"), "secret override unmasks matching text");
        Check(SecretOverrides.Effective(true, true, marked, "sample"), "secret group overrides unmask");
        Check(SecretOverrides.Effective(true, false, marked, "other"), "secret override is hash specific");
        for (int i = 0; i < 205; i++) marked = SecretOverrides.Add(marked, "value" + i);
        Check(marked.Split(',').Length == 200 && !SecretOverrides.Contains(marked, "sample"), "secret override capped at 200");
        string settingsDir = V3TestKit.TempDir("outbound-setting");
        var outbound = V3TestKit.Engine(settingsDir, "test");
        Check(outbound.OutboundSyncEnabled, "outbound sync defaults enabled");
        outbound.OutboundSyncEnabled = false;
        Check(!V3TestKit.Engine(settingsDir, "test").OutboundSyncEnabled, "outbound sync setting persists disabled");
        outbound.OutboundSyncEnabled = true;
        Check(V3TestKit.Engine(settingsDir, "test").OutboundSyncEnabled, "outbound sync setting persists enabled");
        V3TestKit.Cleanup(settingsDir);
        failures += CustomTriggersTests.Run();
        failures += PinSyncVectorsTests.Run(PinSyncVectorsTests.Find());
        { // 1. deliberate pull: dwell, then 70px over 300ms
            var s = new Sim(); s.Step(0); s.Hold(160);
            Check(s.Z.State == ZipperState.Armed, "dwell >=120ms arms");
            s.MoveDown(70, 300);
            Check(s.Saw(ZipperState.Pulling) && s.Z.State == ZipperState.Triggered, "70px/300ms pull triggers (Idle>Armed>Pulling>Triggered)");
        }
        { // 2. no arm before 120ms dwell
            var s = new Sim(); s.Step(0); s.Hold(80);
            Check(s.Z.State == ZipperState.Idle, "80ms dwell does not arm");
        }
        { // 3. fast fling is not a pull
            var s = new Sim(); s.Step(0); s.Hold(160);
            s.MoveDown(120, 50);   // ~2400 px/s
            Check(s.Saw(ZipperState.Cancelled) && !s.Saw(ZipperState.Triggered), "fling >900px/s cancels");
        }
        { // 4. reverse > 20px cancels
            var s = new Sim(); s.Step(0); s.Hold(160);
            s.MoveDown(30, 250);
            Check(s.Z.State == ZipperState.Pulling, "30px pull is Pulling (<56px)");
            s.MoveDown(-26, 250);
            Check(s.Saw(ZipperState.Cancelled) && !s.Saw(ZipperState.Triggered), "reverse >20px cancels");
        }
        { // 5. leaving the zone cancels
            var s = new Sim(); s.Step(0); s.Hold(160);
            s.MoveDown(20, 200);
            s.Step(16.7, 40, 0);
            Check(s.Saw(ZipperState.Cancelled), "moving out of the zone cancels");
        }
        { // 6. mouse button down during the pull cancels
            var s = new Sim(); s.Step(0); s.Hold(160);
            s.MoveDown(30, 200);
            s.Down = true; s.Step(16.7);
            Check(s.Saw(ZipperState.Cancelled) && !s.Saw(ZipperState.Triggered), "mouse-down cancels");
        }
        { // 7. button held on entry never arms (window drag / resize / external drag handled elsewhere)
            var s = new Sim(); s.Down = true; s.Step(0); s.Hold(400);
            Check(s.Z.State == ZipperState.Idle && !s.Saw(ZipperState.Armed), "button down on entry never arms");
        }
        { // 8. needs >=180ms since the pull became visible even if 56px is reached sooner
            var s = new Sim(); s.Step(0); s.Hold(160);
            s.MoveDown(14, 33);                 // becomes Pulling
            s.MoveDown(50, 100);                // ~64px total within ~100ms, 500px/s (<900)
            Check(s.Z.State == ZipperState.Pulling, "56px reached before 180ms hold: still Pulling");
            s.Hold(120);
            Check(s.Z.State == ZipperState.Triggered, "...then Triggered once held >=180ms");
        }
        { // 9. after cancel, a fresh visit is required
            var s = new Sim(); s.Step(0); s.Hold(160);
            s.MoveDown(120, 50);                // fling -> Cancelled
            s.Hold(400);                        // still sitting in zone
            Check(s.Z.State == ZipperState.Idle && !s.Saw(ZipperState.Triggered), "after Cancelled it does not instantly re-arm in place");
            s.Step(16.7, 40, 0); s.Hold(50);    // leave
            s.Step(16.7, -40, 0); s.Hold(200);  // re-enter and dwell
            Check(s.Z.State == ZipperState.Armed, "re-enter + dwell arms again");
        }
        { // 10. damping: linear to 70%, then resisting, never reaching 1 before Triggered
            var z = new ZipperGesture(new ZipperConfig());
            Check(Math.Abs(z.Damped(0.5) - 0.5) < 1e-9, "damping linear below 70%");
            Check(z.Damped(0.9) < 0.9 && z.Damped(0.9) > 0.7, "damping resists past 70%");
            Check(z.Damped(5) < 1.0, "damped progress stays below 100%");
        }
        failures += PrivacyTests.Run();
        failures += FeatureTests.Run();
        failures += SecurityAuditTests.Run();
        failures += TempSessionTests.Run();
        string vectors = V3VectorsTests.FindVectors();
        if (vectors == null) { Console.WriteLine("FAIL  spec/v3/vectors.json not found"); failures++; }
        else
        {
            failures += V3VectorsTests.Run(vectors);
            failures += V3EngineTests.Run(vectors);
        }
        failures += V3RelayInteropTests.Run();
        failures += PinboardVaultTests.Run();
        failures += FableRound2Tests.Run();
        failures += WindowsUxAlignmentTests.Run();
        failures += WindowsBigBangTests.Run();
        failures += GuideStateTests.Run();
        failures += CacheHealthTests.Run();
        failures += AppUpdaterTests.Run();
        Console.WriteLine(failures == 0 ? "ALL PASS" : failures + " FAILED");
        Environment.Exit(failures == 0 ? 0 : 1);
    }
}
