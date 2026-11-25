import io.github.ctrixin.polaclip.PairingParser;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.List;

/**
 * Canonical cross-platform pairing vectors ({@code tests/pairing_vectors.tsv}, shared with iOS): every format a
 * macOS / Windows / Android / iOS / web host can emit must parse to the same {hub, token}; hostile ones are refused.
 */
public class PairingVectorsTest {
    public static void main(String[] a) throws Exception {
        List<String> lines = Files.readAllLines(Paths.get(a.length > 0 ? a[0] : "tests/pairing_vectors.tsv"), StandardCharsets.UTF_8);
        int fail = 0, n = 0;
        for (String line : lines) {
            if (line.isEmpty() || line.startsWith("#")) continue;
            String[] f = line.split("\t", -1);
            String name = f[0], input = f[1].replace("\\n", "\n"), hub = f[2], tok = f[3];
            n++;
            String[] got = PairingParser.parse(input);
            boolean ok;
            if ("NULL".equals(hub)) ok = got == null && !PairingParser.isE2eeInvite(input);
            else if ("E2EE".equals(hub)) ok = got == null && PairingParser.isE2eeInvite(input);
            else ok = got != null && got[0].equals(hub) && got[1].equals(tok) && !PairingParser.isE2eeInvite(input);
            System.out.println((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : "  got=" + (got == null ? "null" : got[0] + " | " + got[1])));
            if (!ok) fail++;
        }
        // round trip: the code Android builds is the macOS canonical form and parses back identically
        String code = PairingParser.buildPairingCode("http://192.168.1.20:8765,https://h.example", "ab+c/d=");
        String[] rt = PairingParser.parse(code);
        boolean rtOk = code.startsWith("polaclip://pair?hub=") && rt != null
                && rt[0].equals("http://192.168.1.20:8765,https://h.example") && rt[1].equals("ab+c/d=");
        System.out.println((rtOk ? "PASS  " : "FAIL  ") + "buildPairingCode round trip");
        if (!rtOk) fail++;
        n++;
        System.out.println(fail == 0 ? "ALL PASS (" + n + ")" : fail + " FAILED of " + n);
        System.exit(fail == 0 ? 0 : 1);
    }
}
