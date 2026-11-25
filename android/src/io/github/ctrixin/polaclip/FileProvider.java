package io.github.ctrixin.polaclip;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.pm.PackageManager;
import android.content.pm.ProviderInfo;
import android.content.res.XmlResourceParser;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import android.webkit.MimeTypeMap;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Read-only FileProvider (authority {@code io.github.ctrixin.polaclip.fileprovider}) that shares the bounded
 * cache of lazily fetched remote images with whichever app the user pastes into, via
 * {@code ClipData.newUri(...)}. The build is zero-Gradle (no AndroidX), so this is a small self-contained
 * implementation of the same contract: roots come from {@code res/xml/file_paths.xml}
 * (meta-data {@code android.support.FILE_PROVIDER_PATHS}, {@code <cache-path>} / {@code <files-path>}),
 * the provider must be non-exported with {@code grantUriPermissions}, and every request is canonicalised so it
 * can never escape a declared root.
 */
public final class FileProvider extends ContentProvider {
    public static final String AUTHORITY = "io.github.ctrixin.polaclip.fileprovider";
    private static final String META_PATHS = "android.support.FILE_PROVIDER_PATHS";

    private final Map<String, File> roots = new LinkedHashMap<>();

    @Override
    public void attachInfo(Context context, ProviderInfo info) {
        super.attachInfo(context, info);
        if (info.exported) throw new SecurityException("FileProvider must not be exported");
        if (!info.grantUriPermissions) throw new SecurityException("FileProvider must grant URI permissions");
        loadRoots(context, info);
    }

    private void loadRoots(Context context, ProviderInfo info) {
        ProviderInfo resolved = info;
        if (resolved.metaData == null && resolved.authority != null) {
            ProviderInfo withMeta = context.getPackageManager()
                    .resolveContentProvider(resolved.authority, PackageManager.GET_META_DATA);
            if (withMeta != null) resolved = withMeta;
        }
        try (XmlResourceParser xml = resolved.loadXmlMetaData(context.getPackageManager(), META_PATHS)) {
            if (xml == null) throw new IllegalArgumentException("Missing " + META_PATHS);
            int type;
            while ((type = xml.next()) != XmlResourceParser.END_DOCUMENT) {
                if (type != XmlResourceParser.START_TAG) continue;
                String tag = xml.getName();
                String name = xml.getAttributeValue(null, "name");
                String path = xml.getAttributeValue(null, "path");
                File base = null;
                if ("cache-path".equals(tag)) base = context.getCacheDir();
                else if ("files-path".equals(tag)) base = context.getFilesDir();
                if (base == null || name == null || name.isEmpty()) continue;
                File root = path == null || path.isEmpty() ? base : new File(base, path);
                roots.put(name, root.getCanonicalFile());
            }
        } catch (IOException | org.xmlpull.v1.XmlPullParserException e) {
            throw new IllegalArgumentException("Failed to parse " + META_PATHS, e);
        }
    }

    /** content://authority/&lt;root-name&gt;/&lt;relative path&gt; for a file inside one of the declared roots. */
    public static Uri uriFor(Context context, File file) throws IOException {
        ProviderInfo info = context.getPackageManager().resolveContentProvider(AUTHORITY, PackageManager.GET_META_DATA);
        if (info == null) throw new IOException("provider not registered");
        FileProvider probe = new FileProvider();
        probe.loadRoots(context, info);
        File target = file.getCanonicalFile();
        for (Map.Entry<String, File> e : probe.roots.entrySet()) {
            String rootPath = e.getValue().getPath() + File.separator;
            if (target.getPath().startsWith(rootPath)) {
                String rel = target.getPath().substring(rootPath.length()).replace(File.separatorChar, '/');
                return new Uri.Builder().scheme("content").authority(AUTHORITY)
                        .encodedPath(Uri.encode(e.getKey()) + "/" + Uri.encode(rel, "/")).build();
            }
        }
        throw new IllegalArgumentException("File is outside the shared roots");
    }

    private File fileFor(Uri uri) throws FileNotFoundException {
        String path = uri.getEncodedPath();
        if (path == null) throw new FileNotFoundException();
        if (path.startsWith("/")) path = path.substring(1);
        int slash = path.indexOf('/');
        if (slash <= 0) throw new FileNotFoundException();
        File root = roots.get(Uri.decode(path.substring(0, slash)));
        if (root == null) throw new FileNotFoundException();
        File f = ImageCache.resolveInside(root, Uri.decode(path.substring(slash + 1)));
        if (f == null || !f.isFile()) throw new FileNotFoundException();
        return f;
    }

    @Override public boolean onCreate() { return true; }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        File f;
        try { f = fileFor(uri); } catch (FileNotFoundException e) { return null; }
        String[] cols = projection != null ? projection : new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};
        MatrixCursor c = new MatrixCursor(cols, 1);
        Object[] row = new Object[cols.length];
        for (int i = 0; i < cols.length; i++) {
            if (OpenableColumns.DISPLAY_NAME.equals(cols[i])) row[i] = f.getName();
            else if (OpenableColumns.SIZE.equals(cols[i])) row[i] = f.length();
        }
        c.addRow(row);
        return c;
    }

    @Override
    public String getType(Uri uri) {
        try {
            String name = fileFor(uri).getName();
            int dot = name.lastIndexOf('.');
            if (dot >= 0) {
                String mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substring(dot + 1).toLowerCase(java.util.Locale.ROOT));
                if (mime != null) return mime;
            }
        } catch (FileNotFoundException ignored) {}
        return "application/octet-stream";
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) throw new SecurityException("read-only provider");
        return ParcelFileDescriptor.open(fileFor(uri), ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override public Uri insert(Uri uri, ContentValues values) { throw new UnsupportedOperationException("read-only"); }
    @Override public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) { throw new UnsupportedOperationException("read-only"); }
    @Override public int delete(Uri uri, String selection, String[] selectionArgs) { throw new UnsupportedOperationException("read-only"); }
}
