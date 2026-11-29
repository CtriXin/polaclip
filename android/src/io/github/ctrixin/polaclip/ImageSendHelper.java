package io.github.ctrixin.polaclip;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.net.Uri;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;

/**
 * Reads a `content://` image URI (from in-app gallery picker, Android Share sheet, or Samsung Gallery
 * clipboard copy) and ensures it fits cleanly within {@link V3Crypto#MAX_RAW_BYTES}, gently scaling /
 * re-encoding oversized camera photos to JPEG so phone photos never fail to sync.
 */
public final class ImageSendHelper {
    public static final class EncodedImage {
        public final byte[] bytes;
        public final String mime;

        public EncodedImage(byte[] bytes, String mime) {
            this.bytes = bytes;
            this.mime = mime;
        }
    }

    private ImageSendHelper() {}

    public static boolean isOwnFileProviderUri(Uri uri) {
        return uri != null && FileProvider.AUTHORITY.equals(uri.getAuthority());
    }

    public static EncodedImage readAndFit(Context ctx, Uri uri, String hintedMime) {
        if (ctx == null || uri == null || !ShareIntake.acceptsUriScheme(uri.getScheme())) return null;
        String mime = hintedMime;
        if (mime == null || !mime.startsWith("image/")) {
            try { mime = ctx.getContentResolver().getType(uri); } catch (Exception ignored) {}
        }
        if (mime == null || !mime.startsWith("image/")) mime = "image/jpeg";

        // Fast path: read raw bytes directly if within the E2EE payload cap.
        boolean oversize = false;
        byte[] raw = null;
        try (InputStream is = ctx.getContentResolver().openInputStream(uri)) {
            if (is == null) return null;
            ByteArrayOutputStream baos = new ByteArrayOutputStream();
            byte[] buf = new byte[16 * 1024];
            int n;
            while ((n = is.read(buf)) > 0) {
                if (baos.size() + n > V3Crypto.MAX_RAW_BYTES) {
                    oversize = true;
                    break;
                }
                baos.write(buf, 0, n);
            }
            if (!oversize) raw = baos.toByteArray();
        } catch (Exception e) {
            return null;
        }

        if (raw != null && ShareIntake.acceptsRawSize(raw.length)) {
            String cleanMime = mime.contains("png") ? "image/png" : "image/jpeg";
            if (!mime.contains("png") && !mime.contains("jpeg") && !mime.contains("jpg")) {
                // Convert HEIC / WebP / BMP into standard JPEG so desktop/iOS receivers decode reliably.
                EncodedImage converted = decodeAndCompressJpeg(ctx, uri, 2400);
                if (converted != null) return converted;
            }
            return new EncodedImage(raw, cleanMime);
        }

        if (oversize) {
            return decodeAndCompressJpeg(ctx, uri, 2048);
        }
        return null;
    }

    private static EncodedImage decodeAndCompressJpeg(Context ctx, Uri uri, int maxEdge) {
        Bitmap bmp = null;
        try {
            BitmapFactory.Options bounds = new BitmapFactory.Options();
            bounds.inJustDecodeBounds = true;
            try (InputStream is = ctx.getContentResolver().openInputStream(uri)) {
                if (is == null) return null;
                BitmapFactory.decodeStream(is, null, bounds);
            }
            int big = Math.max(bounds.outWidth, bounds.outHeight);
            if (big <= 0) return null;
            int sample = 1;
            while (big / (sample * 2) >= maxEdge) sample *= 2;

            BitmapFactory.Options opts = new BitmapFactory.Options();
            opts.inSampleSize = sample;
            try (InputStream is = ctx.getContentResolver().openInputStream(uri)) {
                if (is == null) return null;
                bmp = BitmapFactory.decodeStream(is, null, opts);
            }
            if (bmp == null) return null;

            int[] qualities = {88, 78, 68, 56};
            for (int q : qualities) {
                ByteArrayOutputStream out = new ByteArrayOutputStream();
                bmp.compress(Bitmap.CompressFormat.JPEG, q, out);
                byte[] data = out.toByteArray();
                if (ShareIntake.acceptsRawSize(data.length)) {
                    return new EncodedImage(data, "image/jpeg");
                }
            }
            return null;
        } catch (Throwable t) {
            return null;
        } finally {
            if (bmp != null) bmp.recycle();
        }
    }
}
