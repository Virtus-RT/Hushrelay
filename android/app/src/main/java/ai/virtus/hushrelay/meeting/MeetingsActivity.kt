package ai.virtus.hushrelay.meeting

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import ai.virtus.hushrelay.HushrelayTheme
import java.io.File
import kotlin.concurrent.thread
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** Meetings: Record, the list of meetings on this phone, and each one's transcript, summary and export. Record starts the
 * microphone foreground service from here, in front of the person; nothing records until it is pressed.
 *
 * It is also where a summary is written: the on-device model answers only the app in front, so the summaries that wait are
 * made whenever this screen is resumed and nothing is recording, never from the service. */
class MeetingsActivity : ComponentActivity() {
    private val store by lazy { MeetingStore(File(filesDir, "meetings")) }
    private val transcriber by lazy { MeetingTranscriber(this, store, File(cacheDir, "meeting-chunks")) }
    private val runner by lazy {
        MeetingSummaryRunner(store, GeminiNano { lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) })
    }
    private var meetings by mutableStateOf(emptyList<MeetingState>())
    private var summarizing by mutableStateOf<String?>(null)
    private var micDenied by mutableStateOf(false)

    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        // The notification is only the person's view of the recording: without it the service still runs.
        micDenied = granted[Manifest.permission.RECORD_AUDIO] != true && !hasMic()
        if (!micDenied) MeetingRecorderService.start(this)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // A recording Android stopped (the Task Manager ends the whole app) is finished from the lines already on disk.
        thread(name = "hushrelay-meeting-recover") {
            transcriber.recover { MeetingRecording.state.value.id }
            runOnUiThread { refresh() }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                // Each time the screen is in front and nothing records (at once, and again when a recording ends).
                MeetingRecording.state.map { it.active }.distinctUntilChanged().collect { active ->
                    refresh()
                    if (!active) { runner.runPending(); refresh() }
                }
            }
        }
        setContent {
            HushrelayTheme {
                val recording by MeetingRecording.state.collectAsState()
                var open by rememberSaveable { mutableStateOf<String?>(null) }
                BackHandler(open != null) { open = null }
                MeetingsScreen(meetings, recording, open, micDenied, summarizing, store,
                    MeetingActions(record = ::record, stop = { MeetingRecorderService.stop(this) },
                        openSettings = { startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))) },
                        select = { open = it }, summarize = ::summarize, deleted = ::refresh, back = ::finish))
            }
        }
    }

    private fun hasMic() = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun record() {
        if (MeetingRecording.state.value.active) return
        if (hasMic()) {
            micDenied = false
            MeetingRecorderService.start(this)
        } else {
            permissions.launch(if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
                arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)
            else arrayOf(Manifest.permission.RECORD_AUDIO))
        }
    }

    private fun refresh() { meetings = store.list() }

    private fun summarize(id: String, download: Boolean) {
        if (summarizing != null || MeetingRecording.state.value.active) return
        summarizing = id
        lifecycleScope.launch {
            try { runner.run(id, download) } finally { summarizing = null; refresh() }
        }
    }
}
