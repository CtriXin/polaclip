using System;

/// Standalone Gate 1 console (real Windows .NET Framework 4.8 csc.exe):
///   csc /langversion:5 /out:v3check.exe src\V3Crypto.cs tests\V3VectorsTests.cs tests\V3VectorCheckMain.cs /r:System.Numerics.dll
///   v3check.exe path\to\vectors.json
static class V3VectorCheckMain
{
    static int Main(string[] args)
    {
        string path = args.Length > 0 ? args[0] : V3VectorsTests.FindVectors();
        if (path == null) { Console.WriteLine("FAIL  vectors.json not found"); return 2; }
        int f = V3VectorsTests.Run(path);
        Console.WriteLine(f == 0 ? "ALL PASS" : f + " FAILURE(S)");
        return f == 0 ? 0 : 1;
    }
}
