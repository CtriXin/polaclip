package io.github.ctrixin.polaclip;

public final class OcrModelMetadata {
    private OcrModelMetadata() {}
    public static final long BYTES = 14395279L;
    public static final String SHA256 = "98d485e31ccfa8b444a5699ab2ca4746e74266809cb5c7be63c48409f70123c3";
    public static boolean valid(long bytes, String sha256) { return bytes == BYTES && SHA256.equalsIgnoreCase(sha256); }
}
