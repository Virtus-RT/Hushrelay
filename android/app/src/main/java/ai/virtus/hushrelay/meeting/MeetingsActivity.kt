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
import ai.virtus.hushrelay.BuildConfig
import ai.virtus.hushrelay.HushrelayTheme
import ai.virtus.hushrelay.R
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
    private var labImports by mutableStateOf(false)
    private var labExportSearch by mutableStateOf(false)
    private var review by mutableStateOf<MeetingReview?>(null)
    private var reviewNote by mutableStateOf<String?>(null)
    private var undoOffer by mutableStateOf<MeetingUndo?>(null)
    private var undoHidden by mutableStateOf(false)

    // Labs › Open and import in Meetings. Both pickers hand back content addresses that are read in place, never copied.
    private val openFile = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let(::readMeetingFile) }
    private val pickAudio = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        reviewNote = null
        MeetingImports.enqueue(this, uris)
    }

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
            // An import Android stopped is picked up first, so the recovery pass leaves it alone.
            MeetingImports.resume(this, store)
            transcriber.recover { MeetingRecording.state.value.id }
            runOnUiThread { refresh() }
        }
        labs()
        if (savedInstanceState == null) opened(intent)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                // Each time the screen is in front and nothing records (at once, and again when a recording ends).
                MeetingRecording.state.map { it.active }.distinctUntilChanged().collect { active ->
                    refresh()
                    if (!active) { runner.runPending(); refresh() }
                }
            }
        }
        lifecycleScope.launch {
            // An import that starts or ends changes the list.
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                MeetingImports.state.map { it.id }.distinctUntilChanged().collect { refresh() }
            }
        }
        setContent {
            HushrelayTheme {
                val recording by MeetingRecording.state.collectAsState()
                val importing by MeetingImports.state.collectAsState()
                var open by rememberSaveable { mutableStateOf<String?>(null) }
                BackHandler(open != null) { open = null }
                MeetingsScreen(meetings, recording, open, micDenied, summarizing, store,
                    MeetingActions(record = ::record, stop = { MeetingRecorderService.stop(this) },
                        openSettings = { startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))) },
                        select = { open = it }, summarize = ::summarize, deleted = ::refresh, back = ::finish),
                    MeetingLabState(labImports, labExportSearch, importing, review, reviewNote, undoOffer.takeIf { !undoHidden }),
                    MeetingFileActions(openFile = { reviewNote = null; openFile.launch(arrayOf("*/*")) },
                        importAudio = { pickAudio.launch(arrayOf("audio/*", "video/*")) }, add = ::add, keepMine = ::keepMine,
                        close = { review = null }, undo = ::undoAdd, hideUndo = { undoHidden = true }))
            }
        }
    }

    override fun onResume() {
        super.onResume()
        labs()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        opened(intent)
    }

    private fun labs() {
        labImports = MeetingLabs.imports(this)
        labExportSearch = MeetingLabs.exportSearch(this)
    }

    /** A meeting file opened with Hushrelay (Open with), only while its lab is on. */
    private fun opened(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW || !MeetingLabs.imports(this)) return
        intent.data?.let(::readMeetingFile)
    }

    /** Reads a meeting file for the review card; nothing is kept until Add. */
    private fun readMeetingFile(uri: Uri) {
        reviewNote = null
        thread(name = "hushrelay-meeting-open") {
            val read = try {
                contentResolver.openInputStream(uri)?.use { MeetingFileBytes.read(it) }?.let(MeetingReader::read)
                    ?: MeetingRead.Refused("unreadable")
            } catch (_: Exception) {
                MeetingRead.Refused("unreadable")
            }
            runOnUiThread {
                review = when (read) {
                    is MeetingRead.Refused -> MeetingReview.Refused(read.reason)
                    is MeetingRead.Read -> MeetingReview.Ready(read, store.state(read.meeting.id)?.let {
                        if (it.imported) MeetingAdded.KeptMine else MeetingAdded.KeptRecorded })
                }
            }
        }
    }

    /** Add, or Replace ([replace]) after the person chose it on the review card. The confirmation offers Undo. */
    private fun add(replace: Boolean) {
        val ready = review as? MeetingReview.Ready ?: return
        review = null
        reviewNote = try {
            when (store.add(ready.read.meeting, getString(R.string.meetings_imported_title), BuildConfig.VERSION_NAME, replace)) {
                MeetingAdded.Added, MeetingAdded.Replaced -> { undoHidden = false; null }
                MeetingAdded.KeptMine, MeetingAdded.KeptRecorded -> getString(R.string.meeting_kept_yours)
            }
        } catch (_: Exception) {
            getString(R.string.meeting_review_failed)
        }
        refresh()
        // A meeting that came without a summary is offered one only where this phone can write it.
        store.state(ready.read.meeting.id)?.let { added -> lifecycleScope.launch { runner.offer(added); refresh() } }
    }

    private fun keepMine() {
        review = null
        reviewNote = getString(R.string.meeting_kept_yours)
    }

    private fun undoAdd() {
        reviewNote = try { if (store.undo() == null) getString(R.string.meeting_undo_gone) else null } catch (_: Exception) {
            getString(R.string.meeting_undo_failed)
        }
        refresh()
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

    private fun refresh() {
        meetings = store.list()
        undoOffer = store.currentUndo()
    }

    private fun summarize(id: String, download: Boolean) {
        if (summarizing != null || MeetingRecording.state.value.active) return
        summarizing = id
        lifecycleScope.launch {
            try { runner.run(id, download) } finally { summarizing = null; refresh() }
        }
    }
}
