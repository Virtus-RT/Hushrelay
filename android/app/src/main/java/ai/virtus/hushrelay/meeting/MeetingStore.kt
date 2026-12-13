package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.Json
import ai.virtus.hushrelay.words.StrictJson
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** Where a meeting's summary stands. [Pending] is a try still to make (the model only answers while Hushrelay is the app in
 * front), [Done] has one, [Skipped] never will on this phone, for [MeetingState.summaryReason]. */
internal enum class SummaryState { Pending, Done, Skipped }

/** Why a summary is waiting or skipped, for the text beside the meeting. */
internal object SummaryReason {
    const val FOREGROUND = "waitsForForeground"
    const val BUSY = "busy"
    const val QUOTA = "quota"
    const val DEVICE = "unsupportedDevice"
    const val LANGUAGE = "unsupportedLanguage"
    const val DOWNLOAD = "needsModel"
    const val TOO_SHORT = "tooShort"
    const val FAILED = "failed"
}

/** What the store keeps about a meeting beside its text: where it stands, and what the list shows without reading the file. */
internal data class MeetingState(
    val id: String,
    val start: MeetingStart,
    val title: String,
    val language: String,
    val device: MeetingDevice,
    val appVersion: String,
    /** False while it records; true once the meeting file is made. */
    val finished: Boolean = false,
    /** Whether the person pressed Stop (false: the process was stopped, and the meeting was recovered from what was on disk). */
    val stopped: Boolean = false,
    /** The recording's length so far, kept as chunks are cut. */
    val durationMs: Long = 0,
    val lines: Int = 0,
    val summary: SummaryState = SummaryState.Pending,
    /** Why the summary is waiting or skipped: one of [SummaryReason]. */
    val summaryReason: String? = null,
) {
    fun json(): String = buildString {
        append("{\"id\": ").append(jsonQuote(id)).append(", \"startUtcMs\": ").append(start.utcMs)
            .append(", \"offsetSeconds\": ").append(start.offsetSeconds)
        start.timeZone?.let { append(", \"timeZone\": ").append(jsonQuote(it)) }
        append(", \"title\": ").append(jsonQuote(title)).append(", \"language\": ").append(jsonQuote(language))
        device.kind?.let { append(", \"deviceKind\": ").append(jsonQuote(it)) }
        device.model?.let { append(", \"deviceModel\": ").append(jsonQuote(it)) }
        device.os?.let { append(", \"deviceOs\": ").append(jsonQuote(it)) }
        append(", \"appVersion\": ").append(jsonQuote(appVersion)).append(", \"finished\": ").append(finished)
            .append(", \"stopped\": ").append(stopped).append(", \"durationMs\": ").append(durationMs)
            .append(", \"lines\": ").append(lines).append(", \"summary\": ").append(jsonQuote(summary.name))
        summaryReason?.let { append(", \"summaryReason\": ").append(jsonQuote(it)) }
        append("}\n")
    }

    companion object {
        fun parse(text: String): MeetingState? {
            val o = try { (StrictJson.parse(text) as? Json.Obj)?.members } catch (_: Exception) { null } ?: return null
            fun s(key: String) = (o[key] as? Json.Str)?.value
            fun n(key: String) = (o[key] as? Json.Num)?.text?.toDouble()?.toLong()
            fun b(key: String) = (o[key] as? Json.Bool)?.value ?: false
            return MeetingState(s("id") ?: return null, MeetingStart(n("startUtcMs") ?: return null, (n("offsetSeconds") ?: 0).toInt(), s("timeZone")),
                s("title") ?: MeetingWriter.DEFAULT_TITLE, s("language") ?: "en", MeetingDevice(s("deviceKind"), s("deviceModel"), s("deviceOs")),
                s("appVersion") ?: "0", b("finished"), b("stopped"), n("durationMs") ?: 0, (n("lines") ?: 0).toInt(),
                SummaryState.entries.firstOrNull { it.name == s("summary") } ?: SummaryState.Pending, s("summaryReason"))
        }
    }
}

/** The meetings on this phone, one folder each under [root] (Hushrelay's private files, never backed up): `state.json`, the
 * transcript lines in `segments.ndjson` while it records, and `meeting.hushrelaymeeting`, the meeting as the shared file once
 * it ends. A line is appended and synced as soon as its chunk is transcribed, so a recording stopped from Android's Task
 * Manager keeps everything heard up to the last chunk, and [recover] makes the file from it on the next launch. Holds no audio. */
internal class MeetingStore(private val root: File) {
    private fun dir(id: String): File { require(MeetingFormat.validId(id)) { "meeting id" }; return File(root, id) }
    private fun stateFile(id: String) = File(dir(id), "state.json")
    private fun lines(id: String) = File(dir(id), "segments.ndjson")
    private fun meetingFile(id: String) = File(dir(id), "meeting.${MeetingFormat.EXTENSION}")

    fun create(state: MeetingState) {
        dir(state.id).mkdirs()
        write(state)
    }

    fun write(state: MeetingState) = atomic(stateFile(state.id), state.json().toByteArray(Charsets.UTF_8))

    fun state(id: String): MeetingState? = runCatching { MeetingState.parse(stateFile(id).readText(Charsets.UTF_8)) }.getOrNull()

    fun update(id: String, change: (MeetingState) -> MeetingState): MeetingState? =
        synchronized(this) { state(id)?.let(change)?.also(::write) }

    /** Keeps one transcribed line: appended and synced before the chunk's audio is deleted. */
    fun append(id: String, segment: MeetingSegment) {
        val line = "{\"startMs\": ${segment.startMs}, \"endMs\": ${segment.endMs}, \"source\": ${jsonQuote(segment.source)}, " +
            "\"text\": ${jsonQuote(segment.text)}, \"cleaned\": ${jsonQuote(segment.cleaned)}}\n"
        FileOutputStream(lines(id), true).use { it.write(line.toByteArray(Charsets.UTF_8)); it.fd.sync() }
    }

    /** The lines on disk, in order. A last line a stopped process left half written is dropped. */
    fun segments(id: String): List<MeetingSegment> {
        val file = lines(id)
        if (!file.isFile) return emptyList()
        return file.readText(Charsets.UTF_8).lineSequence().mapNotNull { line ->
            try {
                val o = (StrictJson.parse(line) as Json.Obj).members
                MeetingSegment((o["startMs"] as Json.Num).text.toLong(), (o["endMs"] as Json.Num).text.toLong(), (o["source"] as Json.Str).value,
                    (o["text"] as Json.Str).value, (o["cleaned"] as Json.Str).value)
            } catch (_: Exception) { null }
        }.toList()
    }

    /** Ends a recording: writes the meeting file from the lines on disk, then drops the lines. */
    fun finish(id: String, durationMs: Long, stopped: Boolean): MeetingState? = synchronized(this) {
        val state = state(id) ?: return null
        val meeting = MeetingFile(id = id, start = state.start, durationMs = durationMs, title = state.title, device = state.device,
            cleanup = MeetingCleanup("rules"), segments = segments(id))
        val written = MeetingWriter.write(meeting, state.appVersion)
        atomic(meetingFile(id), written.bytes)
        lines(id).delete()
        val read = (MeetingReader.read(written.bytes) as? MeetingRead.Read)?.meeting
        val empty = read?.segments.isNullOrEmpty()
        val next = state.copy(finished = true, stopped = stopped, durationMs = read?.durationMs ?: durationMs, lines = read?.segments?.size ?: 0,
            summary = if (empty) SummaryState.Skipped else state.summary, summaryReason = if (empty) SummaryReason.TOO_SHORT else state.summaryReason)
        write(next)
        next
    }

    /** A finished meeting read back through the strict reader, or null when the file is gone or unreadable. */
    fun load(id: String): MeetingFile? = runCatching {
        (MeetingReader.read(meetingFile(id).readBytes()) as? MeetingRead.Read)?.meeting
    }.getOrNull()

    /** Keeps a summary (and the engine that wrote it) in the meeting's file, or only where the summary stands when [summary] is null. */
    fun saveSummary(id: String, summary: MeetingSummary?, summarizer: MeetingSummarizer, summaryState: SummaryState, reason: String?): MeetingState? =
        synchronized(this) {
            val current = state(id) ?: return null
            if (summary != null) {
                val meeting = load(id) ?: return null
                atomic(meetingFile(id), MeetingWriter.write(meeting.copy(summary = summary, summarizer = summarizer), current.appVersion).bytes)
            }
            write(current.copy(summary = summaryState, summaryReason = reason))
            state(id)
        }

    fun list(): List<MeetingState> = root.listFiles().orEmpty().mapNotNull { state(it.name) }.sortedByDescending { it.start.utcMs }

    /** Recordings no recorder owns any more (the process was stopped): finished from the lines on disk. [live] names the one in
     * progress now, if any, which is left alone; it is asked for each meeting, after the list is read. */
    fun recover(live: () -> String?): List<MeetingState> = list().filter { !it.finished && it.id != live() }.mapNotNull {
        finish(it.id, maxOf(it.durationMs, segments(it.id).maxOfOrNull { s -> s.endMs } ?: 0), stopped = false)
    }

    fun delete(id: String) { dir(id).deleteRecursively() }

    /** The meeting as a shareable file in [out], named from its UTC start; null when it can't be read. */
    fun export(id: String, out: File): Pair<File, MeetingWritten>? {
        val state = state(id) ?: return null
        val meeting = load(id) ?: return null
        val written = MeetingWriter.write(meeting, state.appVersion)
        out.mkdirs()
        val file = File(out, written.fileName)
        atomic(file, written.bytes)
        return file to written
    }

    private fun atomic(file: File, bytes: ByteArray) {
        file.parentFile?.mkdirs()
        val part = File(file.parentFile, file.name + ".part")
        FileOutputStream(part).use { it.write(bytes); it.fd.sync() }
        Files.move(part.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    }
}
