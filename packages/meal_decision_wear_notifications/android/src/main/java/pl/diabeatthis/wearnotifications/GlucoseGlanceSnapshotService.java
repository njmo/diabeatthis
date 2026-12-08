package pl.diabeatthis.wearnotifications;

import com.google.android.gms.tasks.Task;
import com.google.android.gms.tasks.Tasks;
import com.google.android.gms.wearable.WearableListenerService;

/** The paired watch can rehydrate its ephemeral cache without starting Flutter. */
public final class GlucoseGlanceSnapshotService extends WearableListenerService {
    @Override public Task<byte[]> onRequest(String nodeId, String path, byte[] request) {
        if (!"/diabeatthis/glucose-glance/latest".equals(path) ||
                request == null || request.length != 0) return Tasks.forResult(new byte[0]);
        return Tasks.forResult(GlucoseGlanceWidget.watchSnapshot(this));
    }
}
