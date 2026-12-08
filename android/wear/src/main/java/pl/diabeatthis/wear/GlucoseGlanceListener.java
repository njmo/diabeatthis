package pl.diabeatthis.wear;

import com.google.android.gms.wearable.MessageEvent;
import com.google.android.gms.wearable.WearableListenerService;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

public final class GlucoseGlanceListener extends WearableListenerService {
    @Override public void onMessageReceived(MessageEvent event) {
        if (!"/diabeatthis/glucose-glance".equals(event.getPath())) return;
        try {
            if (!GlucoseGlanceTileService.receive(new JSONObject(new String(event.getData(), StandardCharsets.UTF_8)))) return;
            GlucoseGlanceTileService.getUpdater(this).requestUpdate(GlucoseGlanceTileService.class);
            androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester.create(
                this, new android.content.ComponentName(this, GlucoseGlanceComplication.class)).requestUpdateAll();
        } catch (Exception ignored) {}
    }
}
