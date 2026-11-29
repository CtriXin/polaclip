import io.github.ctrixin.polaclip.OcrModelMetadata;
public class OcrModelMetadataTest {
    public static void main(String[] args) {
        if (!OcrModelMetadata.valid(14395279L, "98d485e31ccfa8b444a5699ab2ca4746e74266809cb5c7be63c48409f70123c3")) throw new AssertionError();
        if (OcrModelMetadata.valid(1, OcrModelMetadata.SHA256)) throw new AssertionError();
        System.out.println("ALL PASS");
    }
}
