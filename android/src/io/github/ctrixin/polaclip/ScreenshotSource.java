package io.github.ctrixin.polaclip;

import java.util.Locale;

/** MediaStore directory / album classification, independent of the image filename. */
final class ScreenshotSource {
    private ScreenshotSource() {}

    static boolean matches(String path, boolean relative, String album) {
        if (screenshotDirectory(album)) return true;
        if (path == null) return false;
        if (!relative) {
            int end = path.lastIndexOf('/');
            if (end < 0) return false;
            path = path.substring(0, end);
        }
        for (String directory : path.split("/")) {
            if (screenshotDirectory(directory)) return true;
        }
        return false;
    }

    private static boolean screenshotDirectory(String directory) {
        if (directory == null) return false;
        String name = directory.trim().toLowerCase(Locale.ROOT);
        return name.equals("screenshots") || name.equals("screenshot") || name.equals("截屏")
                || name.equals("截图") || name.equals("屏幕截屏") || name.equals("屏幕截图");
    }
}
