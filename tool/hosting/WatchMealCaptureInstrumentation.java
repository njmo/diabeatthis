package pl.diabeatthis.wear;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.os.Bundle;
import android.os.Handler;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Chronometer;
import android.widget.TextView;
import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import org.json.JSONArray;
import org.json.JSONObject;

/** Captures the native meal UI with fictional data on a local Wear OS emulator. */
public final class WatchMealCaptureInstrumentation extends Instrumentation {
    private String captureStage;

    @Override
    public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        captureStage = arguments.getString("capture");
        start();
    }

    @Override
    public void onStart() {
        Bundle result = new Bundle();
        MealDecisionWatchActivity activity = null;
        int exitCode;
        try {
            Context target = getTargetContext();
            var intent = new Intent(target, MealDecisionWatchActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            activity = (MealDecisionWatchActivity) startActivitySync(intent);
            List<String> stages = captureStage == null
                    ? List.of("ready", "waiting", "eating")
                    : List.of(captureStage);
            for (String language : List.of("pl", "en")) {
                for (String stage : stages) {
                    render(activity, language, stage);
                    waitForIdleSync();
                    capture(target, "watch-meal-" + stage + "-" + language + ".png");
                }
            }
            result.putString("stream", "\nCaptured " + (2 * stages.size()) + " native meal screens\n");
            exitCode = Activity.RESULT_OK;
        } catch (Throwable error) {
            result.putString("stream", "\n" + android.util.Log.getStackTraceString(error) + "\n");
            exitCode = Activity.RESULT_CANCELED;
        } finally {
            if (activity != null) {
                var running = activity;
                runOnMainSync(running::finish);
            }
        }
        finish(exitCode, result);
    }

    private void render(MealDecisionWatchActivity activity, String language, String stage)
            throws Exception {
        var failure = new AtomicReference<Throwable>();
        runOnMainSync(() -> {
            try {
                Context labels = WatchLanguage.update(activity, language);
                field("localizedContext").set(activity, labels);
                Field generation = field("requestGeneration");
                int stamp = generation.getInt(activity) + 1;
                generation.setInt(activity, stamp);
                Handler handler = (Handler) field("handler").get(activity);
                handler.removeCallbacksAndMessages(null);
                ((Handler) field("inboxHandler").get(activity)).removeCallbacksAndMessages(null);
                JSONObject meal = new JSONObject()
                        .put("mealId", 1)
                        .put("mealName", language.equals("pl") ? "Kanapki do szkoły" : "School lunchbox");
                if (stage.equals("answer")) {
                    renderAnswer(activity, labels, meal, language);
                    handler.removeCallbacksAndMessages(null);
                    return;
                }
                if (stage.equals("request")) {
                    var request = new JSONObject()
                            .put("requestId", "a".repeat(32))
                            .put("status", "waiting")
                            .put("deadlineMs", System.currentTimeMillis() + 240_000);
                    renderRequest(activity, meal, request, labels.getString(R.string.child_parent_waiting));
                    handler.removeCallbacksAndMessages(null);
                    return;
                }
                if (stage.equals("ready")) {
                    meal.put("acceptedDecision", "bolusWaitThenEat");
                } else {
                    boolean waiting = stage.equals("waiting");
                    JSONObject progress = new JSONObject()
                            .put("stage", stage)
                            .put("count", 3)
                            .put("index", waiting ? 1 : 2)
                            .put("completed", waiting
                                    ? new JSONArray().put(0)
                                    : new JSONArray().put(0).put(1));
                    if (waiting) {
                        progress.put("waitUntilMs", System.currentTimeMillis() + 192_000)
                                .put("canStartEating", true);
                    }
                    meal.put("activeStatus", stage)
                            .put("canComplete", !waiting)
                            .put("progress", progress);
                }
                Method render = MealDecisionWatchActivity.class.getDeclaredMethod(
                        "renderActiveMeal", String.class, JSONObject.class, boolean.class, int.class);
                render.setAccessible(true);
                render.invoke(activity, null, meal, true, stamp);
                handler.removeCallbacksAndMessages(null);
                View root = (View) field("root").get(activity);
                int label = switch (stage) {
                    case "ready" -> R.string.meal_ready_heading;
                    case "waiting" -> R.string.active_meal_waiting;
                    case "eating" -> R.string.active_meal_eating;
                    default -> throw new AssertionError(stage);
                };
                if (!includesLabel(root, labels.getString(label))) {
                    throw new AssertionError("Wrong screen for " + language + " " + stage);
                }
                if (stage.equals("waiting") && !(field("leaseTimer").get(activity) instanceof Chronometer)) {
                    throw new AssertionError("Waiting screen must show the native countdown");
                }
            } catch (Throwable error) {
                failure.set(error);
            }
        });
        if (failure.get() != null) throw new AssertionError(stage, failure.get());
    }

    private void renderAnswer(MealDecisionWatchActivity activity, Context labels, JSONObject meal,
                              String language) throws Exception {
        boolean polish = language.equals("pl");
        var decision = new JSONObject()
                .put("type", "insulinThenWait")
                .put("minutes", 15)
                .put("caregiverName", polish ? "Opiekun 1" : "Caregiver 1")
                .put("note", polish ? "Daj znać, kiedy zaczniesz jeść."
                        : "Let me know when you start eating.");
        var request = new JSONObject()
                .put("requestId", "a".repeat(32))
                .put("status", "answered")
                .put("deadlineMs", System.currentTimeMillis() + 240_000)
                .put("decision", decision);
        renderRequest(activity, meal, request, labels.getString(R.string.child_decision_wait, 15));
    }

    private void renderRequest(MealDecisionWatchActivity activity, JSONObject meal,
                               JSONObject request, String expectedLabel) throws Exception {
        var render = MealDecisionWatchActivity.class.getDeclaredMethod(
                "renderChildRequest", String.class, JSONObject.class, JSONObject.class);
        render.setAccessible(true);
        render.invoke(activity, null, meal, request);
        View root = (View) field("root").get(activity);
        if (!includesLabel(root, expectedLabel)) {
            throw new AssertionError("Expected " + expectedLabel);
        }
    }

    private static boolean includesLabel(View view, String label) {
        if (view instanceof TextView text && text.getText().toString().equalsIgnoreCase(label)) {
            return true;
        }
        if (view instanceof ViewGroup group) {
            for (int i = 0; i < group.getChildCount(); i++) {
                if (includesLabel(group.getChildAt(i), label)) return true;
            }
        }
        return false;
    }

    private static Field field(String name) throws ReflectiveOperationException {
        Field field = MealDecisionWatchActivity.class.getDeclaredField(name);
        field.setAccessible(true);
        return field;
    }

    private void capture(Context target, String name) throws Exception {
        Bitmap bitmap = getUiAutomation().takeScreenshot();
        if (bitmap == null) throw new AssertionError("No emulator screenshot for " + name);
        try (var stream = new FileOutputStream(new File(target.getCacheDir(), name))) {
            if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)) {
                throw new AssertionError("Could not save " + name);
            }
        } finally {
            bitmap.recycle();
        }
    }
}
