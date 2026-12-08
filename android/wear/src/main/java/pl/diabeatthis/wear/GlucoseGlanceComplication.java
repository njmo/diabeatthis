package pl.diabeatthis.wear;

import androidx.annotation.NonNull;
import androidx.wear.watchface.complications.data.ComplicationData;
import androidx.wear.watchface.complications.data.ComplicationType;
import androidx.wear.watchface.complications.data.PlainComplicationText;
import androidx.wear.watchface.complications.data.ShortTextComplicationData;
import androidx.wear.watchface.complications.data.TimeRange;
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceService;
import androidx.wear.watchface.complications.datasource.ComplicationRequest;
import java.time.Instant;
import java.text.DateFormat;
import java.util.Date;

public final class GlucoseGlanceComplication extends ComplicationDataSourceService {
    @Override public void onComplicationRequest(@NonNull ComplicationRequest request,
            @NonNull ComplicationRequestListener listener) {
        GlucoseGlanceReconnect.request(this);
        var sample = GlucoseGlanceTileService.latest();
        long now = System.currentTimeMillis();
        try {
        if (sample == null || sample.at() > now + GlucoseGlanceTileService.CLOCK_TOLERANCE || now - sample.at() >= GlucoseGlanceTileService.MAX_AGE) {
            listener.onComplicationData(data("—", "", null));
        } else {
            listener.onComplicationData(data(sample.value() + sample.trend(),
                new java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(new Date(sample.at())),
                TimeRange.between(Instant.ofEpochMilli(Math.min(now, sample.at())),
                    Instant.ofEpochMilli(sample.at() + GlucoseGlanceTileService.MAX_AGE - 1))));
        }
        } catch (android.os.RemoteException ignored) {
            // The watch face disconnected while requesting data.
        }
    }

    @Override public ComplicationData getPreviewData(@NonNull ComplicationType type) {
        return data("—", "", null);
    }

    private ShortTextComplicationData data(String value, String time, TimeRange validity) {
        var builder = new ShortTextComplicationData.Builder(
            new PlainComplicationText.Builder(value).build(),
            new PlainComplicationText.Builder(getString(R.string.glucose_glance_title) + " " + value + " " + time).build());
        if (!time.isEmpty()) builder.setTitle(new PlainComplicationText.Builder(time).build());
        if (validity != null) builder.setValidTimeRange(validity);
        return builder.build();
    }
}
