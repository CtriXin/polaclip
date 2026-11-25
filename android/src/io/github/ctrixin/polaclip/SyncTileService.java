package io.github.ctrixin.polaclip;

import android.app.PendingIntent;
import android.content.Intent;
import android.os.Build;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;
import android.widget.Toast;

/** Quick Settings tile: tap -> the floating quick-history sheet over whatever app is in front. */
public final class SyncTileService extends TileService {
    @Override
    public void onStartListening() {
        super.onStartListening();
        Tile t = getQsTile();
        if (t != null) {
            t.setState(SyncPrefs.isEnabled(this) ? Tile.STATE_ACTIVE : Tile.STATE_INACTIVE);
            t.setLabel("剪贴历史");
            t.updateTile();
        }
    }

    @Override
    public void onClick() {
        super.onClick();
        Intent quick = new Intent(this, QuickHistoryActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startActivityAndCollapse(PendingIntent.getActivity(this, 3, quick,
                        PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
            } else {
                startActivityAndCollapse(quick);
            }
        } catch (Exception e) {
            Toast.makeText(this, "无法打开剪贴历史", Toast.LENGTH_SHORT).show();
        }
    }
}
