package ai.virtus.hushrelay.meeting

import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import ai.virtus.hushrelay.Action
import ai.virtus.hushrelay.Card
import ai.virtus.hushrelay.Label
import ai.virtus.hushrelay.R
import ai.virtus.hushrelay.Rule
import java.io.File
import java.io.IOException

/** One meeting: its summary (or why it has none), the transcript as cleaned or as heard, and Export. */
@Composable
internal fun MeetingDetail(state: MeetingState, store: MeetingStore, summarizing: Boolean, actions: MeetingActions, exportSearch: Boolean) {
    val context = LocalContext.current
    val meeting = remember(state) { store.load(state.id) }
    var heard by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }
    var confirming by remember { mutableStateOf(false) }
    val res = context.resources

    fun leftOut(written: MeetingWritten) =
        if (written.notExported.isEmpty()) null else res.getString(R.string.meeting_left_out, written.notExported.size)
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(MeetingFormat.MIME_TYPE)) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        status = try {
            val (file, written) = store.export(state.id, File(context.cacheDir, "meetings-out")) ?: throw IOException()
            context.contentResolver.openOutputStream(uri, "wt")?.use { it.write(file.readBytes()) } ?: throw IOException()
            file.delete()
            listOfNotNull(res.getString(R.string.meeting_exported), leftOut(written)).joinToString(" ")
        } catch (_: Exception) { res.getString(R.string.meeting_export_failed) }
    }

    LazyColumn(Modifier.widthIn(max = 520.dp).fillMaxWidth().padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            Column(Modifier.padding(top = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(Modifier.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                    Action(stringResource(R.string.meeting_back)) { actions.select(null) }
                }
                Label(state.title, size = 26, weight = FontWeight.SemiBold, lines = 3, mod = Modifier.semantics { heading() })
                Label(stringResource(R.string.meeting_row_detail, MeetingFormatting.start(state.start), MeetingFormatting.duration(state.durationMs),
                    context.resources.getQuantityString(R.plurals.meeting_lines, state.lines, state.lines)), size = 14, muted = true, lines = 2)
                if (state.interrupted) Label(stringResource(R.string.meeting_import_interrupted), size = 14, muted = true, lines = Int.MAX_VALUE)
                else if (!state.stopped) Label(stringResource(R.string.meeting_stopped_early), size = 14, muted = true, lines = Int.MAX_VALUE)
            }
        }
        item { SummaryCard(state, meeting, summarizing, actions) }
        item {
            Card {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp).heightIn(min = 52.dp), verticalAlignment = Alignment.CenterVertically) {
                    Label(stringResource(R.string.meeting_transcript), weight = FontWeight.Medium, mod = Modifier.weight(1f))
                    Action(stringResource(if (heard) R.string.meeting_cleaned else R.string.meeting_as_heard)) { heard = !heard }
                }
            }
        }
        val segments = meeting?.segments.orEmpty()
        if (segments.isEmpty()) item { Label(stringResource(R.string.meeting_no_lines), muted = true, lines = 2) }
        itemsIndexed(segments) { _, segment ->
            Column {
                Label(MeetingFormatting.at(segment.startMs), size = 12, muted = true)
                // The cleaned line can be empty when a line was only fillers; the raw one is then all there is.
                Label(if (heard) segment.text else segment.cleaned.ifBlank { segment.text }, lines = Int.MAX_VALUE)
            }
        }
        item {
            Card {
                Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Label(stringResource(R.string.meeting_export_title), weight = FontWeight.Medium)
                    Label(stringResource(R.string.meeting_export_note), size = 13, muted = true, lines = Int.MAX_VALUE)
                }
                Rule()
                Row {
                    Action(stringResource(R.string.meeting_share)) {
                        status = try {
                            val (file, written) = store.export(state.id, File(context.cacheDir, "meetings-out").apply { deleteRecursively() }) ?: throw IOException()
                            val uri = FileProvider.getUriForFile(context, context.packageName + ".words", file)
                            val send = Intent(Intent.ACTION_SEND).setType(MeetingFormat.MIME_TYPE).putExtra(Intent.EXTRA_STREAM, uri)
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            context.startActivity(Intent.createChooser(send, null))
                            leftOut(written)
                        } catch (_: Exception) { res.getString(R.string.meeting_export_failed) }
                    }
                    Action(stringResource(R.string.meeting_save)) { save.launch(MeetingWriter.fileName(state.start.utcMs)) }
                }
            }
        }
        if (exportSearch) item { ShareAsCard(meeting, cleaned = !heard) { status = it } }
        status?.let { item { Label(it, size = 14, muted = true, lines = Int.MAX_VALUE) } }
        item {
            Card {
                if (!confirming) Row { Action(stringResource(R.string.meeting_delete)) { confirming = true } }
                else Row {
                    Action(stringResource(R.string.meeting_delete_confirm)) { store.delete(state.id); actions.select(null); actions.deleted() }
                    Action(stringResource(R.string.meeting_cancel)) { confirming = false }
                }
            }
        }
        item { Spacer(Modifier.height(24.dp)) }
    }
}

@Composable
private fun SummaryCard(state: MeetingState, meeting: MeetingFile?, summarizing: Boolean, actions: MeetingActions) {
    val summary = meeting?.summary
    Card {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Label(stringResource(R.string.meeting_summary), weight = FontWeight.Medium)
            when {
                summary != null -> {
                    Label(summary.text, lines = Int.MAX_VALUE)
                    if (summary.decisions.isNotEmpty()) {
                        Label(stringResource(R.string.meeting_decisions), size = 14, weight = FontWeight.Medium)
                        summary.decisions.forEach { Label("• $it", lines = Int.MAX_VALUE) }
                    }
                    if (summary.nextSteps.isNotEmpty()) {
                        Label(stringResource(R.string.meeting_next_steps), size = 14, weight = FontWeight.Medium)
                        summary.nextSteps.forEach { Label("• " + it.text + (it.owner?.let { owner -> " ($owner)" } ?: ""), lines = Int.MAX_VALUE) }
                    }
                    if (summary.excerpted == true) Label(stringResource(R.string.meeting_excerpted), size = 13, muted = true, lines = Int.MAX_VALUE)
                    Label(stringResource(R.string.meeting_by_nano), size = 13, muted = true, lines = Int.MAX_VALUE)
                }
                summarizing -> Label(stringResource(R.string.meeting_summarizing), muted = true, lines = 2)
                state.summary == SummaryState.Skipped -> Label(stringResource(reason(state.summaryReason)), muted = true, lines = Int.MAX_VALUE)
                else -> {
                    state.summaryReason?.let { Label(stringResource(reason(it)), muted = true, lines = Int.MAX_VALUE) }
                    val download = state.summaryReason == SummaryReason.DOWNLOAD
                    Action(stringResource(if (download) R.string.meeting_download_summarize else R.string.meeting_summarize)) { actions.summarize(state.id, download) }
                }
            }
        }
    }
}

internal fun reason(code: String?) = when (code) {
    SummaryReason.FOREGROUND -> R.string.meeting_summary_foreground
    SummaryReason.BUSY -> R.string.meeting_summary_busy
    SummaryReason.QUOTA -> R.string.meeting_summary_quota
    SummaryReason.DOWNLOAD -> R.string.meeting_summary_needs_model
    SummaryReason.DEVICE -> R.string.meeting_summary_device
    SummaryReason.LANGUAGE -> R.string.meeting_summary_language
    SummaryReason.TOO_SHORT -> R.string.meeting_summary_short
    SummaryReason.OFFERED -> R.string.meeting_summary_offered
    SummaryReason.TRANSCRIPT_ONLY -> R.string.meeting_summary_transcript_only
    else -> R.string.meeting_summary_failed
}
