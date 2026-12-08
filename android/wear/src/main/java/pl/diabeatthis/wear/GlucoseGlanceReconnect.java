package pl.diabeatthis.wear;

import android.content.Context;
import android.os.SystemClock;
import com.google.android.gms.wearable.Wearable;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

/** A bounded, best-effort cache request when local data is absent or expired. */
final class GlucoseGlanceReconnect {
    private static long lastAttempt = -60000;
    private static boolean inFlight;

    static synchronized void request(Context context) {
        long now = SystemClock.elapsedRealtime();
        if (inFlight || now - lastAttempt < 60000) return;
        var current = GlucoseGlanceTileService.latest();
        if (current != null && System.currentTimeMillis() + GlucoseGlanceTileService.CLOCK_TOLERANCE >= current.at() &&
                System.currentTimeMillis() - current.at() < GlucoseGlanceTileService.MAX_AGE) return;
        inFlight = true;
        lastAttempt = now;
        var app = context.getApplicationContext();
        Wearable.getNodeClient(app).getConnectedNodes().addOnCompleteListener(nodes -> {
            if (!nodes.isSuccessful() || nodes.getResult().size() != 1) {
                done();
                return;
            }
            var node = nodes.getResult().get(0);
            Wearable.getMessageClient(app).sendRequest(node.getId(), "/diabeatthis/glucose-glance/latest", new byte[0])
                .addOnCompleteListener(result -> {
                    done();
                    if (!result.isSuccessful() || result.getResult().length == 0) return;
                    try {
                        if (GlucoseGlanceTileService.receive(new JSONObject(new String(result.getResult(), StandardCharsets.UTF_8)))) {
                            // Both surfaces share the cache and in-flight request.
                            // A single accepted response must update both.
                            GlucoseGlanceTileService.getUpdater(app).requestUpdate(GlucoseGlanceTileService.class);
                            androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester.create(
                                app, new android.content.ComponentName(app, GlucoseGlanceComplication.class)).requestUpdateAll();
                        }
                    } catch (Exception ignored) {}
                });
        });
    }

    private static synchronized void done() { inFlight = false; }
}
