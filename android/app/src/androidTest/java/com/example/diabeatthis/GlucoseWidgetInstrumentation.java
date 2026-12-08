package com.example.diabeatthis;

import android.content.Context;
import java.lang.reflect.Method;
import java.util.Map;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Synthetic local-cache verification; never accesses Firebase or Nightscout. */
@RunWith(AndroidJUnit4.class)
public final class GlucoseWidgetInstrumentation {
    @Test public void syntheticWidgetState() throws Exception {
        var instrumentation = InstrumentationRegistry.getInstrumentation();
        Context context = instrumentation.getTargetContext();
            Class<?> type = Class.forName("pl.diabeatthis.wearnotifications.GlucoseGlanceWidget");
            Method configure = type.getDeclaredMethod("configure", Context.class, String.class);
            Method publish = type.getDeclaredMethod("publish", Context.class, Map.class);
            Method snapshot = type.getDeclaredMethod("watchSnapshot", Context.class);
            snapshot.setAccessible(true);
            Method clear = type.getDeclaredMethod("clear", Context.class, String.class);
            configure.setAccessible(true); publish.setAccessible(true); clear.setAccessible(true);
            var state = context.getSharedPreferences("glucose_glance_local", Context.MODE_PRIVATE);
            long measuredAt = System.currentTimeMillis() - 1000;
            instrumentation.runOnMainSync(() -> {
                try {
                    configure.invoke(null, context, "synthetic-first");
                    publish.invoke(null, context, Map.of("scope", "synthetic-first", "mgDl", 126, "measuredAtMs", measuredAt, "direction", "Flat"));
                    if (state.getInt("value", 0) != 126 || state.getLong("at", 0) != measuredAt) throw new AssertionError("Fresh sample was not stored");
                    String reply = new String((byte[]) snapshot.invoke(null, context), java.nio.charset.StandardCharsets.UTF_8);
                    if (!reply.contains("\"mgDl\":126") || reply.contains("synthetic-first"))
                        throw new AssertionError("Reconnect reply should contain only the fresh sample");

                    publish.invoke(null, context, Map.of("scope", "synthetic-first", "mgDl", 130, "measuredAtMs", measuredAt - 1000));
                    if (state.getInt("value", 0) != 126) throw new AssertionError("Out-of-order sample replaced the latest");
                    // A small source skew is accepted; an arbitrary future value is not.
                    long future = System.currentTimeMillis() + 15000;
                    publish.invoke(null, context, Map.of("scope", "synthetic-first", "mgDl", 127, "measuredAtMs", future));
                    if (state.getInt("value", 0) != 127) throw new AssertionError("Small skew was rejected");
                    publish.invoke(null, context, Map.of("scope", "synthetic-first", "mgDl", 128, "measuredAtMs", future + 60000));
                    if (state.getInt("value", 0) != 127) throw new AssertionError("Excessive skew was accepted");
                    // Inject an expired elapsed deadline without changing the actual device clock.
                    state.edit().putLong("expiryElapsed", 1L).commit();
                    String expiredClock = new String((byte[]) snapshot.invoke(null, context), java.nio.charset.StandardCharsets.UTF_8);
                    if (expiredClock.contains("mgDl")) throw new AssertionError("Expired monotonic cache leaked");
                    // Simulate the receiver's clock-change notification, not an actual clock change.
                    var receiver = (android.content.BroadcastReceiver) type.getDeclaredConstructor().newInstance();
                    receiver.onReceive(context, new android.content.Intent(android.content.Intent.ACTION_TIME_CHANGED));
                    if (state.contains("value") || state.contains("at")) throw new AssertionError("Time change retained stale cache");
                    publish.invoke(null, context, Map.of("scope", "synthetic-first", "mgDl", 126, "measuredAtMs", measuredAt));
                    if (state.getInt("value", 0) != 126) throw new AssertionError("Clock correction prevented a fresh cache rebuild");
                    configure.invoke(null, context, "synthetic-second");
                    publish.invoke(null, context, Map.of("scope", "synthetic-first", "mgDl", 126, "measuredAtMs", measuredAt));
                    if (state.contains("value")) throw new AssertionError("Old generation published after scope changed");
                    clear.invoke(null, context, "synthetic-first");
                    if (!"synthetic-second".equals(state.getString("scope", ""))) throw new AssertionError("Old generation cleared current state");
                    publish.invoke(null, context, Map.of("scope", "synthetic-second", "mgDl", 126, "measuredAtMs", measuredAt - 480000));
                    String expired = new String((byte[]) snapshot.invoke(null, context), java.nio.charset.StandardCharsets.UTF_8);
                    if (expired.contains("mgDl") || expired.contains("measuredAtMs"))
                        throw new AssertionError("Reconnect returned an expired sample");
                    configure.invoke(null, context, null);
                    if (!state.getAll().isEmpty()) throw new AssertionError("Clear did not remove data");
                    String cleared = new String((byte[]) snapshot.invoke(null, context), java.nio.charset.StandardCharsets.UTF_8);
                    if (cleared.contains("mgDl") || cleared.contains("measuredAtMs"))
                        throw new AssertionError("Reconnect returned data after clear");
                } catch (ReflectiveOperationException e) { throw new AssertionError(e); }
            });
    }
}
