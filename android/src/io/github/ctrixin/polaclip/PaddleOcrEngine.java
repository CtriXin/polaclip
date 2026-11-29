package io.github.ctrixin.polaclip;

import ai.onnxruntime.OnnxTensor;
import ai.onnxruntime.OrtEnvironment;
import ai.onnxruntime.OrtSession;
import android.graphics.Bitmap;
import android.graphics.RectF;
import java.io.File;
import java.nio.FloatBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** PP-OCRv4 mobile: RGB NCHW detection, height-48 recognition, CTC blank=0. */
public final class PaddleOcrEngine implements AutoCloseable {
    private final OrtEnvironment environment = OrtEnvironment.getEnvironment();
    private final OrtSession detector, recognizer;
    private final List<String> dictionary;
    public PaddleOcrEngine(File models) throws Exception {
        dictionary = Files.readAllLines(new File(models, "ppocr_keys_v1.txt").toPath(), StandardCharsets.UTF_8);
        try (OrtSession.SessionOptions options = new OrtSession.SessionOptions()) {
            options.setIntraOpNumThreads(2);
            detector = environment.createSession(new File(models, "ch_PP-OCRv4_det_infer.onnx").getPath(), options);
            OrtSession rec;
            try { rec = environment.createSession(new File(models, "ch_PP-OCRv4_rec_infer.onnx").getPath(), options); }
            catch (Exception e) { detector.close(); throw e; }
            recognizer = rec;
        }
    }
    public List<OcrBlock> recognize(Bitmap image) throws Exception {
        float ratio = Math.min(1f, 960f / Math.max(image.getWidth(), image.getHeight()));
        int w = Math.max(32, Math.round(image.getWidth() * ratio / 32) * 32);
        int h = Math.max(32, Math.round(image.getHeight() * ratio / 32) * 32);
        Bitmap scaled = Bitmap.createScaledBitmap(image, w, h, true);
        List<OcrPostProcess.Box> boxes;
        try (OnnxTensor input = tensor(scaled, w, h, true);
             OrtSession.Result result = detector.run(Collections.singletonMap(detector.getInputNames().iterator().next(), input))) {
            float[][][][] map = (float[][][][]) result.get(0).getValue();
            boxes = OcrPostProcess.boxes(map[0][0]);
        } finally { if (scaled != image) scaled.recycle(); }
        List<OcrBlock> blocks = new ArrayList<>();
        for (OcrPostProcess.Box box : boxes) {
            if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
            int left = Math.max(0, (int) (box.left * image.getWidth()));
            int top = Math.max(0, (int) (box.top * image.getHeight()));
            int right = Math.min(image.getWidth(), (int) Math.ceil(box.right * image.getWidth()));
            int bottom = Math.min(image.getHeight(), (int) Math.ceil(box.bottom * image.getHeight()));
            if (right <= left || bottom <= top) continue;
            Bitmap crop = Bitmap.createBitmap(image, left, top, right - left, bottom - top);
            int width = Math.min(2048, Math.max(8, (int) Math.ceil(crop.getWidth() * 48f / crop.getHeight())));
            int padded = Math.max(320, (width + 7) / 8 * 8);
            Bitmap line = Bitmap.createScaledBitmap(crop, width, 48, true);
            try (OnnxTensor input = tensor(line, padded, 48, false);
                 OrtSession.Result result = recognizer.run(Collections.singletonMap(recognizer.getInputNames().iterator().next(), input))) {
                String text = OcrPostProcess.decode(((float[][][]) result.get(0).getValue())[0], dictionary);
                if (!text.isEmpty()) blocks.add(new OcrBlock(text, new RectF(box.left, box.top, box.right, box.bottom)));
            } finally { if (line != crop && line != image) line.recycle(); if (crop != image) crop.recycle(); }
        }
        return blocks;
    }
    private OnnxTensor tensor(Bitmap bitmap, int w, int h, boolean detection) throws Exception {
        int bw = bitmap.getWidth();
        int[] pixels = new int[bw * h]; bitmap.getPixels(pixels, 0, bw, 0, 0, bw, h);
        float[] data = new float[3 * w * h];
        float[] mean = {.485f, .456f, .406f}, std = {.229f, .224f, .225f};
        for (int c = 0; c < 3; c++) for (int y = 0; y < h; y++) for (int x = 0; x < bw; x++) {
            float value = ((pixels[y * bw + x] >> (16 - 8 * c)) & 255) / 255f;
            data[c * w * h + y * w + x] = detection ? (value - mean[c]) / std[c] : (value - .5f) / .5f;
        }
        return OnnxTensor.createTensor(environment, FloatBuffer.wrap(data), new long[]{1, 3, h, w});
    }
    @Override public void close() throws Exception { try { detector.close(); } finally { recognizer.close(); } }
}
