package ai.virtus.hushrelay.meeting

import android.os.SystemClock
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import ai.virtus.hushrelay.Action
import ai.virtus.hushrelay.Card
import ai.virtus.hushrelay.Entry
import ai.virtus.hushrelay.Label
import ai.virtus.hushrelay.R
import ai.virtus.hushrelay.Rule
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

internal class MeetingActions(
    val record: () -> Unit, val stop: () -> Unit, val openSettings: () -> Unit, val select: (String?) -> Unit,
    val summarize: (id: String, download: Boolean) -> Unit, val deleted: () -> Unit, val back: () -> Unit,
)

/** Meetings' list with Record, or one meeting when [open] names it. */
@Composable
internal fun MeetingsScreen(meetings: List<MeetingState>, recording: MeetingRecording.State, open: String?, micDenied: Boolean,
                            summarizing: String?, store: MeetingStore, actions: MeetingActions, labs: MeetingLabState,
                            files: MeetingFileActions) {
    Box(Modifier.fillMaxSize().background(colorResource(R.color.page)).safeDrawingPadding(), contentAlignment = Alignment.TopCenter) {
        val state = meetings.firstOrNull { it.id == open }
        if (state != null) MeetingDetail(state, store, summarizing == state.id, actions, labs.exportSearch)
        else MeetingList(meetings, recording, micDenied, store, actions, labs, files)
    }
}

@Composable
private fun MeetingList(meetings: List<MeetingState>, recording: MeetingRecording.State, micDenied: Boolean, store: MeetingStore,
                        actions: MeetingActions, labs: MeetingLabState, files: MeetingFileActions) {
    var query by rememberSaveable { mutableStateOf("") }
    // Labs › Export formats and search in Meetings: each meeting's searchable text, read off the main thread when the list changes.
    val index by produceState(emptyMap<String, String>(), meetings, labs.exportSearch) {
        value = if (!labs.exportSearch) emptyMap() else withContext(Dispatchers.IO) {
            meetings.associate { it.id to MeetingSearch.fold(MeetingSearch.text(it.title, store.load(it.id))) }
        }
    }
    LazyColumn(Modifier.widthIn(max = 520.dp).fillMaxWidth().padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            Row(Modifier.heightIn(min = 52.dp).padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Label(stringResource(R.string.meetings_title), size = 26, weight = FontWeight.SemiBold, mod = Modifier.semantics { heading() })
            }
        }
        item { RecordBar(recording, actions) }
        if (labs.imports) item { MeetingFilesCard(labs, files) }
        if (labs.exportSearch) item { MeetingSearchField(query) { query = it } }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                recording.note?.let { Label(stringResource(note(it)), lines = Int.MAX_VALUE) }
                if (micDenied) {
                    Label(stringResource(R.string.meetings_allow_mic), lines = Int.MAX_VALUE)
                    Action(stringResource(R.string.meetings_open_settings), actions.openSettings)
                }
                Label(stringResource(R.string.meetings_mic_note), size = 14, muted = true, lines = Int.MAX_VALUE)
                Label(stringResource(R.string.meetings_private_note), size = 14, muted = true, lines = Int.MAX_VALUE)
                Label(stringResource(R.string.meetings_stay_open), size = 14, muted = true, lines = Int.MAX_VALUE)
            }
        }
        // The one being recorded is the Record bar's; the rest are finished, or being finished from what was on disk.
        val searching = labs.exportSearch && query.isNotBlank()
        val shown = meetings.filter { it.id != recording.id }
            .filter { !searching || MeetingSearch.matchesFolded(query, index[it.id] ?: MeetingSearch.fold(it.title)) }
        if (shown.isEmpty()) item { Label(stringResource(if (searching) R.string.meetings_search_none else R.string.meetings_empty), muted = true) }
        else item {
            Card {
                shown.forEachIndexed { i, meeting ->
                    if (i != 0) Rule()
                    val live = !meeting.finished
                    Entry(meeting.title, if (live) stringResource(R.string.meetings_finishing)
                        else stringResource(R.string.meeting_row_detail, MeetingFormatting.start(meeting.start), MeetingFormatting.duration(meeting.durationMs),
                            pluralStringResource(R.plurals.meeting_lines, meeting.lines, meeting.lines)),
                        action = if (live) null else ({ actions.select(meeting.id) }), titleLines = 2, noteLines = 2)
                }
            }
        }
        item { Spacer(Modifier.height(24.dp)) }
    }
}

@Composable
private fun RecordBar(recording: MeetingRecording.State, actions: MeetingActions) {
    val now by produceState(SystemClock.elapsedRealtime(), recording.active) {
        while (recording.active) { value = SystemClock.elapsedRealtime(); delay(1000) }
    }
    val label = when {
        recording.finishing -> stringResource(R.string.meetings_finishing)
        recording.active -> stringResource(R.string.meetings_recording, MeetingFormatting.duration(now - recording.startedAt)) + "  ·  " + stringResource(R.string.meetings_stop)
        else -> stringResource(R.string.meetings_record)
    }
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(colorResource(R.color.ink)).height(52.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f).fillMaxHeight().clickable(enabled = !recording.finishing, role = Role.Button) {
            if (recording.active) actions.stop() else actions.record()
        }, contentAlignment = Alignment.Center) {
            Label(label, inverted = true, weight = FontWeight.SemiBold)
        }
    }
}

internal fun note(code: String) = when (code) {
    MeetingRecording.Note.MUTED -> R.string.meeting_note_muted
    MeetingRecording.Note.STOPPED_LONG -> R.string.meeting_note_too_long
    MeetingRecording.Note.NO_SPACE -> R.string.meeting_note_no_space
    MeetingRecording.Note.NO_MIC -> R.string.meeting_note_no_mic
    else -> R.string.meeting_note_unavailable
}
