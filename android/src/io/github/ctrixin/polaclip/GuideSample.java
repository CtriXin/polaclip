package io.github.ctrixin.polaclip;

import java.util.ArrayList;
import java.util.List;

/** Offline guide fixture. It is display-only and never enters clip history. */
public final class GuideSample {
    public static final String OCR_TEXT = "PolaClip 同步已就绪\nVerification code: 849201\nDate: 2026-11-30\nhttps://polaclip.local/demo";
    public static final String OCR_REGION_TEXT = "Verification code: 849201";
    public static final String OTP = "849201";
    public static final String CAST_SENTENCE = "你好，PolaClip 已准备好把这张卡片读给你听。";

    private GuideSample() {}

    public static List<String> tokensForOcrRegion() {
        return new ArrayList<>(TextTokenizer.tokenize(OCR_REGION_TEXT, false));
    }

    public static String selectedTokenText(List<String> tokens) {
        return TextTokenizer.join(tokens == null ? new ArrayList<String>() : tokens);
    }
}
