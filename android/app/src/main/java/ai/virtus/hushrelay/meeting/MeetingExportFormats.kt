package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.WordsText
import java.util.Locale
import kotlin.math.abs

/** Export formats (docs/specs/hushrelay-meeting.md, "Export as text and subtitles"): the desktop's
 * `src/meeting/export_formats.rs` byte for byte, held to tests/fixtures/hushrelay-meeting/export/. */
internal enum class MeetingExportFormat(val key: String, val suffix: String, val mimeType: String) {
    MARKDOWN("markdown", ".md", "text/markdown"),
    TEXT("text", ".txt", "text/plain"),
    TEXT_TIMESTAMPS("textTimestamps", "-timestamps.txt", "text/plain"),
    TEXT_SPEAKERS("textSpeakers", "-speakers.txt", "text/plain"),
    SRT("srt", ".srt", "application/x-subrip"),
    VTT("vtt", ".vtt", "text/vtt"),
}

/** One meeting ready to render: each line with its label (the speaker's name, else You or Them by track, none for a
 * `room` line) and the raw or cleaned text. */
internal class MeetingExport(private val meeting: MeetingFile, cleaned: Boolean, labels: Map<String, String> = emptyMap()) {
    data class Line(val startMs: Long, val endMs: Long, val label: String?, val text: String)

    val lines: List<Line> = meeting.segments.map { segment ->
        val named = segment.speaker?.let { id -> labels[id] ?: meeting.speakers.firstOrNull { it.id == id }?.name }
        val label = named ?: when (segment.source) { "microphone" -> "You"; "system" -> "Them"; else -> null }
        Line(segment.startMs, segment.endMs, label, if (cleaned) segment.cleaned else segment.text)
    }

    val hasLabels get() = lines.any { it.label != null }

    /** The formats Share as offers: text with speakers only when a line has a label to show. */
    val shareFormats get() = MeetingExportFormat.entries.filter { it != MeetingExportFormat.TEXT_SPEAKERS || hasLabels }

    fun render(format: MeetingExportFormat): String = when (format) {
        MeetingExportFormat.MARKDOWN -> markdown()
        MeetingExportFormat.TEXT -> text { "" }
        MeetingExportFormat.TEXT_TIMESTAMPS -> text { "[${clock(it.startMs)}] " }
        MeetingExportFormat.TEXT_SPEAKERS -> text { line -> line.label?.let { "$it: " }.orEmpty() }
        MeetingExportFormat.SRT, MeetingExportFormat.VTT -> subtitles(format)
    }

    /** `hushrelay-meeting-<yyyymmdd>-<hhmm>` from the UTC start, never the title, with the format's suffix. */
    fun fileName(format: MeetingExportFormat): String {
        val utc = recorderClock(meeting.start.utcMs, 0)
        return "hushrelay-meeting-${utc.substring(0, 4)}${utc.substring(5, 7)}${utc.substring(8, 10)}-" +
            "${utc.substring(11, 13)}${utc.substring(14, 16)}${format.suffix}"
    }

    private fun text(prefix: (Line) -> String) = buildString {
        for (line in lines) {
            val text = oneLine(line.text)
            if (text.isNotEmpty()) append(prefix(line)).append(text).append('\n')
        }
    }

    private fun subtitles(format: MeetingExportFormat) = buildString {
        fun escaped(text: String) = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        if (format == MeetingExportFormat.VTT) append("WEBVTT\n\n")
        var number = 0
        for (line in lines) {
            val text = cueText(line.text)
            if (text.isEmpty()) continue
            number += 1
            val start = line.startMs
            val end = maxOf(line.endMs, start)
            if (format == MeetingExportFormat.SRT) {
                append("$number\n${subtitleTime(start, ',')} --> ${subtitleTime(end, ',')}\n")
                append(line.label?.let { "$it: " }.orEmpty()).append(text).append("\n\n")
            } else {
                append("${subtitleTime(start, '.')} --> ${subtitleTime(end, '.')}\n")
                append(line.label?.let { "<v ${escaped(it)}>" }.orEmpty()).append(escaped(text)).append("\n\n")
            }
        }
    }

    private fun markdown(): String {
        val local = recorderClock(meeting.start.utcMs, meeting.start.offsetSeconds.toLong())
        val date = local.substring(0, 10)
        val time = local.substring(11, 16)
        val title = meeting.title ?: "Meeting $date $time"
        val duration = clock(meeting.durationMs)
        val front = StringBuilder("---\ntitle: ${yaml(title)}\ndate: ${yaml(local)}\nduration: ${yaml(duration)}\n")
        meeting.templateName?.let { front.append("template: ${yaml(it)}\n") }
        if (meeting.tags.isNotEmpty()) {
            front.append("tags:\n")
            for (tag in meeting.tags) front.append("  - ${yaml(tag)}\n")
        }
        front.append("---")
        var header = "- Started: $date $time (UTC${local.substring(19)})\n- Duration: $duration"
        meeting.callApp?.let { header += "\n- App: $it" }
        val blocks = mutableListOf(front.toString(), "# $title", header)
        meeting.summary?.let { summary ->
            blocks += "## Summary"
            trimmed(summary.text).takeIf { it.isNotEmpty() }?.let { blocks += it }
            val steps = summary.nextSteps.map { step -> oneLine(step.text) + step.owner?.let { " ($it)" }.orEmpty() }
            for ((heading, items) in listOf("## Decisions" to summary.decisions.map(::oneLine), "## Next steps" to steps)) {
                if (items.isEmpty()) continue
                blocks += heading
                blocks += items.joinToString("\n") { "- $it" }
            }
            blocks += "Written by ${shown(meeting.summarizer.engine)} on the recording device; may be wrong."
        }
        val bookmarks = meeting.moments.filter { it.kind == "bookmark" }
        if (bookmarks.isNotEmpty()) {
            blocks += "## Bookmarks"
            blocks += bookmarks.joinToString("\n") { moment -> "- ${clock(moment.atMs)}" + moment.text?.let { " · $it" }.orEmpty() }
        }
        if (meeting.chapters.isNotEmpty()) {
            blocks += "## Chapters"
            blocks += meeting.chapters.withIndex().joinToString("\n") { (index, chapter) ->
                "${index + 1}. ${clock(chapter.startMs)} · ${chapter.title}" + if (chapter.summary.isEmpty()) "" else " — ${chapter.summary}"
            }
        }
        blocks += "## Transcript"
        val before = blocks.size
        for (line in lines) {
            val text = oneLine(line.text)
            if (text.isEmpty()) continue
            val clock = clock(line.startMs)
            blocks += line.label?.let { "**$it** · $clock\n$text" } ?: "**$clock**\n$text"
        }
        if (blocks.size == before) blocks += "_No speech was transcribed._"
        return blocks.joinToString("\n\n") + "\n"
    }

    companion object {
        fun shown(engine: String) = when (engine) {
            "appleFoundationModels" -> "Apple Foundation Models"
            "geminiNano" -> "Gemini Nano"
            "opencode" -> "OpenCode"
            "none" -> "nothing"
            else -> "an unknown summarizer"
        }

        /** YAML double-quoted, with `\` and `"` escaped. */
        private fun yaml(text: String) = "\"" + text.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

        /** Every run of White_Space as one space, ends trimmed. */
        fun oneLine(text: String): String = WordsText.line(text)

        /** White_Space off both ends; nothing inside changes. */
        fun trimmed(text: String): String {
            var start = 0
            var end = text.length
            while (start < end && WordsText.white(text.codePointAt(start))) start += Character.charCount(text.codePointAt(start))
            while (end > start && WordsText.white(text.codePointBefore(end))) end -= Character.charCount(text.codePointBefore(end))
            return text.substring(start, end)
        }

        /** The line's own lines, trimmed, blank ones dropped, and no `-->` left to end or break a cue. */
        fun cueText(text: String): String {
            var out = text
            while (out.contains("-->")) out = out.replace("-->", "->")
            return out.split('\n').map(::trimmed).filter { it.isNotEmpty() }.joinToString("\n")
        }

        /** Whole seconds as `MM:SS`, minutes growing past 59. */
        fun clock(ms: Long): String {
            val seconds = ms / 1000
            return "%02d:%02d".format(Locale.ROOT, seconds / 60, seconds % 60)
        }

        /** `HH:MM:SS,mmm` (SRT) or `HH:MM:SS.mmm` (VTT); hours grow past 99. */
        fun subtitleTime(ms: Long, separator: Char) =
            "%02d:%02d:%02d%c%03d".format(Locale.ROOT, ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, separator, ms % 1000)

        /** The instant on a clock [offsetSeconds] from UTC, RFC 3339: `2026-09-21T15:21:40+01:00`. */
        fun recorderClock(utcMs: Long, offsetSeconds: Long): String {
            val seconds = Math.floorDiv(utcMs, 1000L) + offsetSeconds
            val days = Math.floorDiv(seconds, 86_400L)
            val ofDay = seconds - days * 86_400
            val date = java.time.LocalDate.ofEpochDay(days)
            val offset = abs(offsetSeconds)
            return "%04d-%02d-%02dT%02d:%02d:%02d%s%02d:%02d".format(
                Locale.ROOT,
                date.year, date.monthValue, date.dayOfMonth, ofDay / 3600, ofDay % 3600 / 60, ofDay % 60,
                if (offsetSeconds < 0) "-" else "+", offset / 3600, offset % 3600 / 60,
            )
        }
    }
}
