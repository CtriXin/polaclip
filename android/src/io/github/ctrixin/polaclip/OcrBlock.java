package io.github.ctrixin.polaclip;

import android.graphics.RectF;

public final class OcrBlock {
    public final String text;
    public final RectF normalizedBox;
    public OcrBlock(String text, RectF box) { this.text = text; normalizedBox = new RectF(box); }
}
