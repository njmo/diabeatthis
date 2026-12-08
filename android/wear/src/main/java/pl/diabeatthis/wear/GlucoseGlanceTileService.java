package pl.diabeatthis.wear;

import androidx.concurrent.futures.CallbackToFutureAdapter;
import androidx.wear.protolayout.ColorBuilders;
import androidx.wear.protolayout.DimensionBuilders;
import androidx.wear.protolayout.LayoutElementBuilders;
import androidx.wear.protolayout.ResourceBuilders;
import androidx.wear.protolayout.TimelineBuilders;
import androidx.wear.tiles.RequestBuilders;
import androidx.wear.tiles.TileBuilders;
import androidx.wear.tiles.TileService;
import com.google.common.util.concurrent.ListenableFuture;
import java.text.DateFormat;
import java.util.Date;
import org.json.JSONObject;

/** Short-lived in-memory glance from the paired phone. */
public final class GlucoseGlanceTileService extends TileService {
    record Sample(int value, long at, String trend) {}
    static final long MAX_AGE = 420000L;
    static final long CLOCK_TOLERANCE = 30000L;
    private static Sample sample;
    private static long lastEvent;
    private static long expiryElapsed;

    static synchronized boolean receive(JSONObject event) {
        long sentAt = event.optLong("sentAtMs");
        if (sentAt <= lastEvent) return false;
        long at = event.optLong("measuredAtMs");
        int value = event.optInt("mgDl");
        long age = System.currentTimeMillis() - at;
        boolean clear = !event.has("mgDl") && !event.has("measuredAtMs");
        if (!clear && (at <= 0 || value <= 0 || value > 2000 || age < -CLOCK_TOLERANCE || age >= MAX_AGE)) return false;
        if (clear) {
            lastEvent = sentAt;
            boolean changed = sample != null;
            sample = null;
            expiryElapsed = 0;
            return changed;
        }
        lastEvent = sentAt;
        if (sample != null && at <= sample.at()) return false;
        String trend = event.optString("trend");
        if (!java.util.Set.of("↑↑", "↑", "↗", "→", "↘", "↓", "↓↓").contains(trend)) trend = "";
        sample = new Sample(value, at, trend);
        expiryElapsed = android.os.SystemClock.elapsedRealtime() + MAX_AGE - Math.max(0, age);
        return true;
    }

    static synchronized Sample latest() {
        if (sample != null && android.os.SystemClock.elapsedRealtime() >= expiryElapsed) sample = null;
        return sample;
    }

    @Override protected ListenableFuture<TileBuilders.Tile> onTileRequest(RequestBuilders.TileRequest request) {
        // Null requests occur only in the isolated native instrumentation test.
        if (request != null) GlucoseGlanceReconnect.request(this);
        return CallbackToFutureAdapter.getFuture(completer -> {
            long now = System.currentTimeMillis();
            Sample current = latest();
            boolean fresh = current != null && now + CLOCK_TOLERANCE >= current.at() && now - current.at() < MAX_AGE;
            // Default entry is safe even if no further callback is granted.
            var timeline = new TimelineBuilders.Timeline.Builder()
                .addTimelineEntry(new TimelineBuilders.TimelineEntry.Builder()
                    .setLayout(layout(current, false)).build());
            if (fresh) {
                timeline.addTimelineEntry(new TimelineBuilders.TimelineEntry.Builder()
                    .setValidity(new TimelineBuilders.TimeInterval.Builder()
                        .setStartMillis(Math.min(now, current.at())).setEndMillis(current.at() + MAX_AGE).build())
                    .setLayout(layout(current, true)).build());
            }
            completer.set(new TileBuilders.Tile.Builder()
                .setResourcesVersion("glucose-1")
                .setFreshnessIntervalMillis(fresh ? Math.max(1000, current.at() + MAX_AGE - now) : 60000)
                .setTileTimeline(timeline.build())
                .build());
            return "Glucose tile";
        });
    }

    private LayoutElementBuilders.Layout layout(Sample current, boolean fresh) {
        var column = new LayoutElementBuilders.Column.Builder()
            .setWidth(DimensionBuilders.expand())
            .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
            .addContent(text(getString(R.string.glucose_glance_title), 13, 0xFFB9D4D5))
            .addContent(text(fresh ? (current.value() + " " + current.trend()).trim() : "—", 32, 0xFFFFFFFF))
            .addContent(text(fresh ? "mg/dL" : getString(R.string.glucose_glance_unavailable), 14, 0xFFE1E9E9));
        if (current != null) column.addContent(text(DateFormat.getTimeInstance(DateFormat.SHORT).format(new Date(current.at())), 13, 0xFFB9D4D5));
        var root = new LayoutElementBuilders.Box.Builder()
            .setWidth(DimensionBuilders.expand())
            .setHeight(DimensionBuilders.expand())
            .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
            .setVerticalAlignment(LayoutElementBuilders.VERTICAL_ALIGN_CENTER)
            .addContent(column.build()).build();
        return new LayoutElementBuilders.Layout.Builder().setRoot(root).build();
    }

    private LayoutElementBuilders.Text text(String value, int size, int color) {
        return new LayoutElementBuilders.Text.Builder().setText(value)
            .setFontStyle(new LayoutElementBuilders.FontStyle.Builder()
                .setSize(DimensionBuilders.sp(size))
                .setColor(ColorBuilders.argb(color)).build()).build();
    }

    @Override protected ListenableFuture<ResourceBuilders.Resources> onTileResourcesRequest(RequestBuilders.ResourcesRequest request) {
        return CallbackToFutureAdapter.getFuture(completer -> {
            completer.set(new ResourceBuilders.Resources.Builder().setVersion("glucose-1").build());
            return "Glucose tile resources";
        });
    }
}
