package pl.diabeatthis.wearnotifications

import android.content.Context
import android.content.BroadcastReceiver
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.LocalSize
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.updateAll
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.padding
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import java.text.DateFormat
import java.util.Date

/** Responsive compact widget prepared for the new Android Auto widget host. */
class GlucoseCarWidget : GlanceAppWidget() {
    override val sizeMode = SizeMode.Responsive(setOf(
        DpSize(110.dp, 110.dp), DpSize(180.dp, 110.dp), DpSize(180.dp, 180.dp)
    ))
    override suspend fun provideGlance(context: Context, id: GlanceId) {
        provideContent {
            // updateAll can reuse an active session; observe an explicit revision
            // instead of assuming provideGlance is invoked again.
            val revision by revisions.collectAsState()
            RenderCurrent(context, revision)
        }
    }

    @Composable
    private fun RenderCurrent(context: Context, revision: Long) {
        // The revision parameter forces the state read on a new publication.
        val store = context.getSharedPreferences("glucose_glance_local", Context.MODE_PRIVATE)
        val at = store.getLong("at", 0)
        val age = System.currentTimeMillis() - at
        val fresh = store.getString("scope", null) != null && at > 0 && age in -30000L until 420000L && store.getInt("value", 0) > 0 &&
            store.getLong("expiryElapsed", 0) > android.os.SystemClock.elapsedRealtime()
        val value = if (fresh) "${store.getInt("value", 0)} ${store.getString("trend", "")}".trim() else "—"
        val unit = if (fresh) "mg/dL" else context.getString(R.string.glucose_glance_unavailable)
        val time = if (at > 0) DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(at)) else ""
        val expires = if (fresh) context.getString(R.string.glucose_glance_valid_until,
            DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(at + 420000L))) else ""
        Reading(context.getString(R.string.glucose_glance_title), value, unit, time, expires)
    }

    @Composable
    private fun Reading(title: String, value: String, unit: String, time: String, expires: String) {
        val size = LocalSize.current
        val tiny = size.width < 180.dp
        val tall = size.height >= 160.dp
        Column(
            modifier = GlanceModifier.fillMaxSize().background(Color(0xFF172B30)).padding(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (!tiny || tall) Text(title, maxLines = 1, style = TextStyle(color = ColorProvider(Color(0xFFB9D4D5)), fontSize = 12.sp))
            Text(value, maxLines = 1, style = TextStyle(color = ColorProvider(Color.White), fontSize = if (tiny) 25.sp else 34.sp, fontWeight = FontWeight.Bold))
            Text(unit, maxLines = 1, style = TextStyle(color = ColorProvider(Color.White), fontSize = 12.sp))
            Text(time, maxLines = 1, style = TextStyle(color = ColorProvider(Color(0xFFB9D4D5)), fontSize = 11.sp))
            if (tall && expires.isNotEmpty()) Text(expires, maxLines = 1, style = TextStyle(color = ColorProvider(Color(0xFFB9D4D5)), fontSize = 11.sp))
        }
    }

    companion object {
        private val revisions = MutableStateFlow(0L)
        @JvmStatic
        fun refresh(context: Context, pending: BroadcastReceiver.PendingResult?) {
            revisions.update { it + 1 }
            CoroutineScope(Dispatchers.Default).launch {
                try {
                    withTimeout(8000L) { GlucoseCarWidget().updateAll(context.applicationContext) }
                } catch (_: Exception) {
                    // Widget update is best effort; do not crash the process.
                } finally {
                    pending?.finish()
                }
            }
        }
    }
}

class GlucoseCarWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = GlucoseCarWidget()
}
