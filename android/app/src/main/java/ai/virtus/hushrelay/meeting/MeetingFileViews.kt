package ai.virtus.hushrelay.meeting

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import ai.virtus.hushrelay.Action
import ai.virtus.hushrelay.Card
import ai.virtus.hushrelay.Entry
import ai.virtus.hushrelay.Label
import ai.virtus.hushrelay.R
import ai.virtus.hushrelay.Rule
import ai.virtus.hushrelay.inter
import java.io.File
import java.io.InputStream

/** What Meetings' Labs add to the list: whether each lab is on, the import queue, and a meeting file under review. */
internal class MeetingLabState(val imports: Boolean, val exportSearch: Boolean, val importing: MeetingImports.State,
                               val review: MeetingReview?, val note: String?, val undo: MeetingUndo? = null)

internal class MeetingFileActions(val openFile: () -> Unit, val importAudio: () -> Unit, val add: (replace: Boolean) -> Unit,
                                  val keepMine: () -> Unit, val close: () -> Unit, val undo: () -> Unit, val hideUndo: () -> Unit)

/** A meeting file opened for review: read (with whether its id is already here), or refused with the spec's reason name. */
internal sealed interface MeetingReview {
    data class Ready(val read: MeetingRead.Read, val here: MeetingAdded?) : MeetingReview
    data class Refused(val reason: String) : MeetingReview
}

/** A meeting file's bytes, read no further than the format allows (one byte over lets the reader refuse it as too large). */
internal object MeetingFileBytes {
    fun read(input: InputStream, limit: Int = MeetingFormat.MAX_BYTES + 1): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (out.size() < limit) {
            val n = input.read(buffer, 0, minOf(buffer.size, limit - out.size()))
            if (n < 0) break
            out.write(buffer, 0, n)
        }
        return out.toByteArray()
    }
}

/** Labs › Open and import in Meetings: the two ways in, the import under way, and a meeting file's review. */
@Composable
internal fun MeetingFilesCard(labs: MeetingLabState, actions: MeetingFileActions) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Card {
            Row {
                Action(stringResource(R.string.meetings_open_file), actions.openFile)
                Action(stringResource(R.string.meetings_import_audio), actions.importAudio)
            }
        }
        val importing = labs.importing
        if (importing.id != null && importing.name != null) {
            Label(stringResource(if (importing.resumed) R.string.meetings_import_resumed else R.string.meetings_importing,
                importing.name, importing.index, importing.total), size = 14, muted = true, lines = Int.MAX_VALUE)
        }
        if (importing.failed.isNotEmpty()) {
            Label(stringResource(R.string.meetings_import_failed, importing.failed.joinToString(", ")), size = 14, lines = Int.MAX_VALUE)
        }
        Label(stringResource(R.string.meetings_import_note), size = 14, muted = true, lines = Int.MAX_VALUE)
        labs.note?.let { Label(it, size = 14, lines = Int.MAX_VALUE) }
        labs.undo?.let { undo ->
            Card {
                Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) { Label(addedLine(undo), size = 14, lines = Int.MAX_VALUE) }
                Rule()
                Row {
                    Action(stringResource(R.string.meeting_undo), actions.undo)
                    Action(stringResource(R.string.meeting_hide), actions.hideUndo)
                }
            }
        }
        labs.review?.let { ReviewCard(it, actions) }
    }
}

/** The review card (docs/specs/hushrelay-meeting.md, "Arrival"): what the file holds; nothing changes until Add. */
@Composable
private fun ReviewCard(review: MeetingReview, actions: MeetingFileActions) {
    Card {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            when (review) {
                is MeetingReview.Refused -> Label(stringResource(R.string.meeting_review_refused, review.reason), lines = Int.MAX_VALUE)
                is MeetingReview.Ready -> ReviewLines(review)
            }
        }
        Rule()
        Row {
            when {
                review !is MeetingReview.Ready || review.here == MeetingAdded.KeptRecorded -> Action(stringResource(R.string.meeting_cancel), actions.close)
                // Keep mine comes first and is the default; Replace is its own choice, with what it loses said above it.
                review.here == MeetingAdded.KeptMine -> {
                    Action(stringResource(R.string.meeting_keep_mine), actions.keepMine)
                    Action(stringResource(R.string.meeting_replace)) { actions.add(true) }
                }
                else -> {
                    Action(stringResource(R.string.meeting_review_add)) { actions.add(false) }
                    Action(stringResource(R.string.meeting_cancel), actions.close)
                }
            }
        }
    }
}

@Composable
private fun ReviewLines(review: MeetingReview.Ready) {
    val meeting = review.read.meeting
    Label(meeting.title ?: stringResource(R.string.meetings_imported_title), weight = FontWeight.SemiBold, lines = 3)
    Label(stringResource(R.string.meeting_row_detail, MeetingFormatting.start(meeting.start), MeetingFormatting.duration(meeting.durationMs),
        pluralStringResource(R.plurals.meeting_lines, meeting.segments.size, meeting.segments.size)), size = 14, muted = true, lines = 2)
    val madeBy = listOfNotNull(meeting.device.model, meeting.device.os, review.read.madeByApp, review.read.madeByVersion).joinToString(" · ")
    if (madeBy.isNotEmpty()) Label(stringResource(R.string.meeting_review_made_by, madeBy), size = 14, muted = true, lines = 2)
    meeting.summary?.let { summary ->
        Label(summary.text, size = 14, lines = 6)
        if (summary.decisions.isNotEmpty()) {
            Label(stringResource(R.string.meeting_decisions), size = 14, weight = FontWeight.Medium)
            summary.decisions.take(5).forEach { Label("• $it", size = 14, lines = 3) }
        }
        if (summary.nextSteps.isNotEmpty()) {
            Label(stringResource(R.string.meeting_next_steps), size = 14, weight = FontWeight.Medium)
            summary.nextSteps.take(5).forEach { Label("• " + it.text + (it.owner?.let { owner -> " ($owner)" } ?: ""), size = 14, lines = 3) }
        }
    }
    if (meeting.chapters.isNotEmpty()) Label(meeting.chapters.joinToString(" · ") { it.title }, size = 14, muted = true, lines = 3)
    if (review.read.skipped.isNotEmpty()) {
        Label(pluralStringResource(R.plurals.meeting_review_skipped, review.read.skipped.size, review.read.skipped.size), size = 13,
            muted = true, lines = 2)
    }
    when (review.here) {
        MeetingAdded.KeptMine -> Label(stringResource(R.string.meeting_review_replace_note), size = 14, lines = Int.MAX_VALUE)
        MeetingAdded.KeptRecorded -> Label(stringResource(R.string.meeting_review_kept_recorded), size = 14, lines = Int.MAX_VALUE)
        else -> Label(stringResource(R.string.meeting_review_note), size = 13, muted = true, lines = Int.MAX_VALUE)
    }
}

/** Labs › Export formats and search in Meetings: the search field above the list. */
@Composable
internal fun MeetingSearchField(query: String, change: (String) -> Unit) {
    val ink = colorResource(R.color.ink)
    val hint = stringResource(R.string.meetings_search)
    Card {
        BasicTextField(value = query, onValueChange = change, singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(16.dp).semantics { contentDescription = hint },
            textStyle = TextStyle(color = ink, fontFamily = inter, fontSize = 16.sp), cursorBrush = SolidColor(ink),
            decorationBox = { field -> Box { if (query.isEmpty()) Label(hint, muted = true); field() } })
    }
}

/** Labs › Export formats and search in Meetings: Share as, one row per format, through the share sheet. The bytes are the
 * spec's export formats ([MeetingExport]), the same on the Mac and the iPhone, from the transcript as it is shown: cleaned,
 * or as heard. */
@Composable
internal fun ShareAsCard(meeting: MeetingFile?, cleaned: Boolean, done: (String?) -> Unit) {
    val context = LocalContext.current
    val export = meeting?.let { MeetingExport(it, cleaned) }
    Card {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
            Label(stringResource(R.string.meeting_share_as), weight = FontWeight.Medium)
        }
        (export?.shareFormats ?: MeetingExportFormat.entries.filter { it != MeetingExportFormat.TEXT_SPEAKERS }).forEach { format ->
            Rule()
            Entry(stringResource(formatName(format)), action = {
                done(if (export != null && share(context, export, format)) null else context.getString(R.string.meeting_export_failed))
            })
        }
    }
}

private fun formatName(format: MeetingExportFormat) = when (format) {
    MeetingExportFormat.MARKDOWN -> R.string.meeting_format_markdown
    MeetingExportFormat.TEXT -> R.string.meeting_format_text
    MeetingExportFormat.TEXT_TIMESTAMPS -> R.string.meeting_format_timed_text
    MeetingExportFormat.TEXT_SPEAKERS -> R.string.meeting_format_speakers_text
    MeetingExportFormat.SRT -> R.string.meeting_format_srt
    MeetingExportFormat.VTT -> R.string.meeting_format_vtt
}

private fun share(context: Context, export: MeetingExport, format: MeetingExportFormat): Boolean = try {
    val out = File(context.cacheDir, "meetings-out").apply { deleteRecursively(); mkdirs() }
    val file = File(out, export.fileName(format)).apply { writeText(export.render(format), Charsets.UTF_8) }
    val uri = FileProvider.getUriForFile(context, context.packageName + ".words", file)
    val send = Intent(Intent.ACTION_SEND).setType(format.mimeType).putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, null))
    true
} catch (_: Exception) { false }

/** `Added "Roadmap review" · 42 lines · summary by Apple Foundation Models`: the confirmation Undo sits under. */
@Composable
private fun addedLine(undo: MeetingUndo): String {
    val title = undo.title.ifBlank { stringResource(R.string.meetings_imported_title) }
    val added = pluralStringResource(R.plurals.meeting_added, undo.lines, title, undo.lines)
    val engine = when (undo.summarizer) {
        "appleFoundationModels" -> "Apple Foundation Models"
        "geminiNano" -> "Gemini Nano"
        "opencode" -> "OpenCode"
        else -> null
    }
    return if (engine == null) added else added + " · " + stringResource(R.string.meeting_summary_by, engine)
}
