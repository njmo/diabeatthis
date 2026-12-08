package pl.diabeatthis.wearnotifications;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.SystemClock;
import android.view.View;
import android.widget.RemoteViews;
import com.google.android.gms.wearable.Wearable;
import java.nio.charset.StandardCharsets;
import java.text.DateFormat;
import java.util.Date;
import java.util.Map;
import org.json.JSONObject;

/** Read-only presentation of a timestamped sample, never a glucose alarm. */
public final class GlucoseGlanceWidget extends AppWidgetProvider {
    private static final String PREFS = "glucose_glance_local";
    private static final String STALE = "pl.diabeatthis.glucose.STALE";
    private static final String WATCH_PATH = "/diabeatthis/glucose-glance";
    private static final long MAX_AGE = 420000L;
    private static final long CLOCK_TOLERANCE = 30000L;

    private static SharedPreferences prefs(Context context) {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    static synchronized void configure(Context context, String scope) {
        var data = prefs(context);
        if (scope != null && scope.equals(data.getString("scope", null))) return;
        var editor = data.edit().clear();
        if (scope != null) editor.putString("scope", scope);
        editor.commit();
        cancelStale(context);
        update(context);
        sendWatch(context, "{}");
    }

    static synchronized void clear(Context context, String scope) {
        if (scope != null && scope.equals(prefs(context).getString("scope", null))) {
            configure(context, null);
        }
    }

    static synchronized boolean publish(Context context, Map<?, ?> data) {
        var store = prefs(context);
        if (!(data.get("scope") instanceof String scope) || !scope.equals(store.getString("scope", null))) return false;
        if (!(data.get("mgDl") instanceof Number value) || !(data.get("measuredAtMs") instanceof Number at)) return false;
        long time = at.longValue(), now = System.currentTimeMillis();
        if (value.longValue() <= 0 || value.longValue() > 2000 || time <= 0 ||
            time > now + CLOCK_TOLERANCE || time <= store.getLong("at", 0) || now - time >= MAX_AGE) return false;
        String trend = data.get("direction") instanceof String s ? arrow(s) : "";
        long expiry = SystemClock.elapsedRealtime() + MAX_AGE - Math.max(0, now - time);
        if (!store.edit().putInt("value", value.intValue()).putLong("at", time)
            .putLong("expiryElapsed", expiry).putString("trend", trend).commit()) return false;
        update(context);
        scheduleStale(context, expiry);
        try {
            JSONObject payload = new JSONObject();
            payload.put("mgDl", value.intValue());
            payload.put("measuredAtMs", time);
            payload.put("trend", trend);
            sendWatch(context, payload.toString());
        } catch (Exception ignored) {}
        return true;
    }

    private static String arrow(String direction) {
        return switch (direction) {
            case "DoubleUp" -> "↑↑";
            case "SingleUp" -> "↑";
            case "FortyFiveUp" -> "↗";
            case "Flat" -> "→";
            case "FortyFiveDown" -> "↘";
            case "SingleDown" -> "↓";
            case "DoubleDown" -> "↓↓";
            default -> "";
        };
    }

    private static void cancelStale(Context context) {
        var alarm = (AlarmManager) context.getSystemService(Context.ALARM_SERVICE);
        var intent = new Intent(context, GlucoseGlanceWidget.class).setAction(STALE);
        var pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_NO_CREATE | PendingIntent.FLAG_IMMUTABLE);
        if (pending != null) { alarm.cancel(pending); pending.cancel(); }
    }

    private static void scheduleStale(Context context, long at) {
        var alarm = (AlarmManager) context.getSystemService(Context.ALARM_SERVICE);
        var intent = new Intent(context, GlucoseGlanceWidget.class).setAction(STALE);
        var pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        // Inexact: the widget always displays the source timestamp even if deferred.
        if (android.os.Build.VERSION.SDK_INT >= 23) {
            alarm.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME, at, pending);
        } else {
            alarm.set(AlarmManager.ELAPSED_REALTIME, at, pending);
        }
    }

    private static long lastWatchEvent;

    private static long nextWatchEvent(Context context) {
        var sequence = context.getSharedPreferences("glucose_glance_transport", Context.MODE_PRIVATE);
        lastWatchEvent = Math.max(Math.max(lastWatchEvent, sequence.getLong("sequence", 0)) + 1, System.currentTimeMillis());
        return sequence.edit().putLong("sequence", lastWatchEvent).commit() ? lastWatchEvent : 0;
    }

    // Native cache only: a watch reconnect cannot start a network or treatment task.
    static synchronized byte[] watchSnapshot(Context context) {
        try {
            var data = prefs(context);
            long at = data.getLong("at", 0);
            long age = System.currentTimeMillis() - at;
            JSONObject envelope = new JSONObject();
            if (data.getString("scope", null) != null && at > 0 && age >= -CLOCK_TOLERANCE && age < MAX_AGE && data.getInt("value", 0) > 0 && data.getLong("expiryElapsed", 0) > SystemClock.elapsedRealtime()) {
                envelope.put("mgDl", data.getInt("value", 0));
                envelope.put("measuredAtMs", at);
                envelope.put("trend", data.getString("trend", ""));
            }
            // Reuse the current sequence. A pending publication must not be
            // cancelled merely because one watch asks for its snapshot.
            var sequence = context.getSharedPreferences("glucose_glance_transport", Context.MODE_PRIVATE);
            long event = Math.max(lastWatchEvent, sequence.getLong("sequence", 0));
            if (event == 0) event = nextWatchEvent(context);
            if (event == 0) return new byte[0];
            envelope.put("sentAtMs", event);
            return envelope.toString().getBytes(StandardCharsets.UTF_8);
        } catch (Exception ignored) { return new byte[0]; }
    }

    private static synchronized void sendWatch(Context context, String payload) {
        final byte[] bytes;
        final long eventId;
        try {
            JSONObject envelope = new JSONObject(payload);
            eventId = nextWatchEvent(context);
            if (eventId == 0) return;
            envelope.put("sentAtMs", eventId);
            bytes = envelope.toString().getBytes(StandardCharsets.UTF_8);
        } catch (Exception ignored) { return; }
        // Connected, paired app only; don't retain readings in replicated DataItems.
        Wearable.getNodeClient(context).getConnectedNodes().addOnSuccessListener(nodes -> {
            synchronized (GlucoseGlanceWidget.class) {
                if (eventId != lastWatchEvent) return;
                for (var node : nodes) {
                    Wearable.getMessageClient(context).sendMessage(node.getId(), WATCH_PATH, bytes);
                }
            }
        });
    }

    private static synchronized void update(Context context) { update(context, null); }

    private static synchronized void update(Context context, android.content.BroadcastReceiver.PendingResult pending) {
        var manager = AppWidgetManager.getInstance(context);
        var ids = manager.getAppWidgetIds(new ComponentName(context, GlucoseGlanceWidget.class));
        var data = prefs(context);
        long at = data.getLong("at", 0), age = System.currentTimeMillis() - at;
        boolean fresh = data.getString("scope", null) != null && at > 0 && age >= -CLOCK_TOLERANCE && age < MAX_AGE && data.getInt("value", 0) > 0 && data.getLong("expiryElapsed", 0) > SystemClock.elapsedRealtime();
        if (!fresh && data.contains("value")) {
            data.edit().remove("value").remove("trend").remove("expiryElapsed").commit();
            cancelStale(context);
            sendWatch(context, "{}");
        }
        var views = new RemoteViews(context.getPackageName(), R.layout.glucose_glance_widget);
        views.setTextViewText(R.id.glucose_value, fresh ? (data.getInt("value", 0) + " " + data.getString("trend", "")).trim() : "—");
        views.setTextViewText(R.id.glucose_status, fresh ? "mg/dL" : context.getString(R.string.glucose_glance_unavailable));
        views.setTextViewText(R.id.glucose_time, at > 0 ? DateFormat.getTimeInstance(DateFormat.SHORT).format(new Date(at)) : "");
        views.setViewVisibility(R.id.glucose_age, fresh && Math.max(0, age) <= SystemClock.elapsedRealtime() ? View.VISIBLE : View.GONE);
        views.setChronometer(R.id.glucose_age, Math.max(0, SystemClock.elapsedRealtime() - Math.max(0, age)), null, true);
        if (ids.length > 0) manager.updateAppWidget(ids, views);
        GlucoseCarWidget.refresh(context, pending);
    }

    @Override public void onUpdate(Context context, AppWidgetManager manager, int[] ids) {
        refreshFromBroadcast(context, false);
    }

    private synchronized void refreshFromBroadcast(Context context, boolean invalidate) {
        var pending = goAsync();
        try {
            synchronized (GlucoseGlanceWidget.class) {
                var data = prefs(context);
                if (invalidate) {
                    data.edit().remove("expiryElapsed").remove("at").commit();
                    cancelStale(context);
                } else {
                    long expiry = data.getLong("expiryElapsed", 0);
                    if (data.contains("value") && expiry > SystemClock.elapsedRealtime())
                        scheduleStale(context, expiry);
                }
                update(context, pending);
            }
        } catch (RuntimeException ignored) {
            if (pending != null) pending.finish();
        }
    }
    @Override public void onReceive(Context context, Intent intent) {
        super.onReceive(context, intent);
        if (STALE.equals(intent.getAction())) {
            refreshFromBroadcast(context, false);
        } else if (Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction()) ||
                   Intent.ACTION_TIME_CHANGED.equals(intent.getAction())) {
            // After reboot or manual clock changes, never trust an old cache.
            refreshFromBroadcast(context, true);
        }
    }
}
