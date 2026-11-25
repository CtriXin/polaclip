using System;
using System.IO;
using PolaClip;

/// Runs all 29 canonical cross-platform pairing vectors from android/tests/pairing_vectors.tsv.
static class PairingVectorsTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    static string FindVectorsFile()
    {
        string env = Environment.GetEnvironmentVariable("PAIRING_VECTORS_TSV");
        if (!string.IsNullOrEmpty(env) && File.Exists(env)) return env;
        string[] candidates = new[]
        {
            Path.Combine("..", "android", "tests", "pairing_vectors.tsv"),
            Path.Combine("..", "..", "android", "tests", "pairing_vectors.tsv"),
            Path.Combine("android", "tests", "pairing_vectors.tsv"),
            "pairing_vectors.tsv"
        };
        for (int i = 0; i < candidates.Length; i++)
            if (File.Exists(candidates[i])) return candidates[i];
        return null;
    }

    public static int Run()
    {
        failures = 0;
        string path = FindVectorsFile();
        if (path == null)
        {
            Check(false, "pairing_vectors.tsv found");
            return failures;
        }

        int count = 0;
        string[] lines = File.ReadAllLines(path);
        for (int i = 0; i < lines.Length; i++)
        {
            string line = lines[i];
            if (string.IsNullOrWhiteSpace(line) || line.StartsWith("#", StringComparison.Ordinal)) continue;
            string[] cols = line.Split('\t');
            if (cols.Length < 3) continue;
            count++;

            string name = cols[0];
            string input = cols[1].Replace("\\n", "\n");
            string expectedHub = cols[2];
            string expectedTok = cols.Length > 3 ? cols[3] : "";

            var parsed = SyncProtocol.ParsePairing(input);
            if (expectedHub == "NULL")
            {
                Check(parsed == null, "vector[" + count + "] " + name + " -> NULL");
            }
            else if (expectedHub == "E2EE")
            {
                Check(parsed != null && parsed.IsE2ee && parsed.E2eeRoom != null, "vector[" + count + "] " + name + " -> E2EE");
            }
            else
            {
                bool ok = parsed != null && !parsed.IsE2ee && parsed.Hub == expectedHub && parsed.Token == expectedTok;
                Check(ok, "vector[" + count + "] " + name + (ok ? "" : " (got hub=" + (parsed == null ? "null" : parsed.Hub) + ", tok=" + (parsed == null ? "null" : parsed.Token) + ")"));
            }
        }
        Check(count == 29, "pairing_vectors.tsv loaded all 29 canonical vectors (got " + count + ")");
        return failures;
    }
}
