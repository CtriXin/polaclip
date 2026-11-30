using System;
using System.Net;
using PolaClip;

/// Real Windows (.NET Framework 4.8, built-in csc.exe) console for Gate 1 + Gate 2:
/// vectors on CNG, LAN hub / pairing / LAN group, and the engine against an external
/// Go polaclip-relay (POLACLIP_RELAY_PRIVATE="url|admin", POLACLIP_RELAY_PUBLIC="url").
static class V3WindowsCheckMain
{
    static int Main(string[] args)
    {
        LocalWindowsHub.BindAddress = IPAddress.Loopback;   // no firewall prompt for a temp test exe
        string path = args.Length > 0 ? args[0] : V3VectorsTests.FindVectors();
        int f = CustomTriggersTests.Run();
        f += V3VectorsTests.Run(path);
        f += V3EngineTests.Run(path);
        f += V3RelayInteropTests.Run();
        f += TempSessionTests.Run();
        f += GuideStateTests.Run();
        f += CacheHealthTests.Run();
        Console.WriteLine(f == 0 ? "ALL PASS" : f + " FAILURE(S)");
        return f == 0 ? 0 : 1;
    }
}
