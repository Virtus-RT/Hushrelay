package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.Json
import ai.virtus.hushrelay.words.StrictJson
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** What adding a meeting file did. */
internal enum class MeetingAdded { Added, Replaced, KeptMine, KeptRecorded }

/** What the last add left to undo: the meeting, whether a Replace set an earlier one aside, the confirmation's parts, and the
 * meeting file's hash as added (a change ends the undo). [step] is set only while a Replace or an Undo moves folders, and is
 * written before the first move: Android has no Trash, so a step the process dies inside must be finished from this record,
 * never read as a meeting the person deleted. */
internal data class MeetingUndo(val id: String, val previous: Boolean, val title: String, val lines: Int, val summarizer: String?,
                                val hash: String, val step: String? = null) {
    fun json(): String = buildString {
        append("{\"id\": ").append(jsonQuote(id)).append(", \"previous\": ").append(previous).append(", \"title\": ")
            .append(jsonQuote(title)).append(", \"lines\": ").append(lines).append(", \"hash\": ").append(jsonQuote(hash))
        summarizer?.let { append(", \"summarizer\": ").append(jsonQuote(it)) }
        step?.let { append(", \"step\": ").append(jsonQuote(it)) }
        append("}\n")
    }

    companion object {
        const val REPLACING = "replacing"
        const val UNDOING = "undoing"

        fun parse(text: String): MeetingUndo? {
            val o = (StrictJson.parse(text) as? Json.Obj)?.members ?: return null
            return MeetingUndo((o["id"] as? Json.Str)?.value?.takeIf(MeetingFormat::validId) ?: return null,
                (o["previous"] as? Json.Bool)?.value ?: false, (o["title"] as? Json.Str)?.value.orEmpty(),
                (o["lines"] as? Json.Num)?.text?.toIntOrNull() ?: 0, (o["summarizer"] as? Json.Str)?.value,
                (o["hash"] as? Json.Str)?.value ?: return null, (o["step"] as? Json.Str)?.value)
        }
    }
}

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
    /** A meeting file added without a summary: Summarize is offered, never run by itself. */
    const val OFFERED = "offered"
    /** A meeting file added without a summary that this phone can't summarize: it keeps its transcript only. */
    const val TRANSCRIPT_ONLY = "transcriptOnly"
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
    /** Added from a `.hushrelaymeeting` file (Labs › Open and import in Meetings), not recorded or transcribed here. */
    val imported: Boolean = false,
    /** An audio or video file being imported (Labs › Open and import in Meetings): its content address, kept until it is read to
     * the end, so an import Android stopped picks up where it was. [durationMs] is how far it was read. */
    val source: String? = null,
    /** An import that ended before the file was read to the end: the transcript has what was read. */
    val interrupted: Boolean = false,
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
        if (imported) append(", \"imported\": true")
        source?.let { append(", \"source\": ").append(jsonQuote(it)) }
        if (interrupted) append(", \"interrupted\": true")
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
                SummaryState.entries.firstOrNull { it.name == s("summary") } ?: SummaryState.Pending, s("summaryReason"), b("imported"),
                s("source"), b("interrupted"))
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
    fun finish(id: String, durationMs: Long, stopped: Boolean, interrupted: Boolean = false): MeetingState? = synchronized(this) {
        val state = state(id) ?: return null
        // Its lines are gone once it is finished: a second finish would write the meeting again with none.
        if (state.finished) return state
        val meeting = MeetingFile(id = id, start = state.start, durationMs = durationMs, title = state.title, device = state.device,
            cleanup = MeetingCleanup("rules"), segments = segments(id))
        val written = MeetingWriter.write(meeting, state.appVersion)
        atomic(meetingFile(id), written.bytes)
        lines(id).delete()
        val read = (MeetingReader.read(written.bytes) as? MeetingRead.Read)?.meeting
        val empty = read?.segments.isNullOrEmpty()
        val next = state.copy(finished = true, stopped = stopped, source = null, interrupted = interrupted, durationMs = read?.durationMs ?: durationMs, lines = read?.segments?.size ?: 0,
            summary = if (empty) SummaryState.Skipped else state.summary, summaryReason = if (empty) SummaryReason.TOO_SHORT else state.summaryReason)
        write(next)
        next
    }

    /** A finished meeting read back through the strict reader, or null when the file is gone or unreadable. */
    fun load(id: String): MeetingFile? = runCatching {
        (MeetingReader.read(meetingFile(id).readBytes()) as? MeetingRead.Read)?.meeting
    }.getOrNull()

    /** Keeps a summary (and the engine that wrote it) in the meeting's file, or only where the summary stands when [summary] is null.
     * A summary written here uses no template, so a template name the file came with goes with the summary it named. */
    fun saveSummary(id: String, summary: MeetingSummary?, summarizer: MeetingSummarizer, summaryState: SummaryState, reason: String?): MeetingState? =
        synchronized(this) {
            val current = state(id) ?: return null
            if (summary != null) {
                val meeting = load(id) ?: return null
                val written = meeting.copy(summary = summary, summarizer = summarizer, templateName = null)
                atomic(meetingFile(id), MeetingWriter.write(written, current.appVersion).bytes)
            }
            write(current.copy(summary = summaryState, summaryReason = reason))
            state(id)
        }

    fun list(): List<MeetingState> = root.listFiles().orEmpty().mapNotNull { state(it.name) }.sortedByDescending { it.start.utcMs }

    /** Recordings no recorder owns any more (the process was stopped): finished from the lines on disk. [busy] says whether a
     * meeting is in progress now (recording or importing), which is left alone; it is asked for each meeting, after the list is read. */
    fun recover(busy: (String) -> Boolean): List<MeetingState> = list().filter { !it.finished && !busy(it.id) }.mapNotNull {
        // An import nobody picks up again (its lab is off) is finished from what was read, and says so.
        finish(it.id, maxOf(it.durationMs, segments(it.id).maxOfOrNull { s -> s.endMs } ?: 0), stopped = false, interrupted = it.source != null)
    }

    /** Adds a meeting read from a `.hushrelaymeeting` file (docs/specs/hushrelay-meeting.md, "Arrival"): a new id becomes a new
     * meeting. An id this phone recorded is always kept. One this phone added from a file before is kept unless [replace]: then the
     * earlier meeting is set aside, not deleted, so [undo] can put it back. A meeting that adds ends the last add's undo. One that
     * came without a summary is offered one ([SummaryReason.OFFERED]), in the language its lines read as. */
    fun add(meeting: MeetingFile, title: String, appVersion: String, replace: Boolean = false): MeetingAdded = synchronized(this) {
        settle()
        val here = state(meeting.id)
        if (here != null && !here.imported) return MeetingAdded.KeptRecorded
        if (here != null && !replace) return MeetingAdded.KeptMine
        val written = MeetingWriter.write(meeting, appVersion)
        val kept = (MeetingReader.read(written.bytes) as? MeetingRead.Read)?.meeting ?: meeting
        if (readUndo()?.step != null) throw java.io.IOException("an earlier Replace or Undo is not finished")
        finishUndo()
        val previous = File(held, kept.id)
        val undo = MeetingUndo(kept.id, here != null, kept.title ?: title, kept.segments.size, kept.summary?.let { kept.summarizer.engine }, "")
        if (here != null) {
            // Nothing may sit where the earlier meeting goes: [settle] puts back whatever it finds there.
            if (!previous.deleteRecursively() || previous.exists()) throw java.io.IOException("could not set the earlier meeting aside")
            held.mkdirs()
            writeUndo(undo.copy(step = MeetingUndo.REPLACING))
            if (!dir(kept.id).renameTo(previous)) {
                undoFile.delete()
                throw java.io.IOException("could not set the earlier meeting aside")
            }
        }
        try {
            val state = MeetingState(kept.id, kept.start, kept.title ?: title, SummaryLanguage.guess(kept.segments), kept.device,
                appVersion, finished = true, stopped = true, durationMs = kept.durationMs, lines = kept.segments.size,
                summary = when {
                    kept.summary != null -> SummaryState.Done
                    kept.segments.isEmpty() -> SummaryState.Skipped
                    else -> SummaryState.Pending
                },
                summaryReason = when {
                    kept.summary != null -> null
                    kept.segments.isEmpty() -> SummaryReason.TOO_SHORT
                    else -> SummaryReason.OFFERED
                }, imported = true)
            dir(kept.id).mkdirs()
            atomic(meetingFile(kept.id), written.bytes)
            write(state)
            writeUndo(undo.copy(hash = hash(kept.id)))
        } catch (e: Exception) {
            dir(kept.id).deleteRecursively()
            if (here == null || previous.renameTo(dir(kept.id))) undoFile.delete()
            throw e
        }
        if (here != null) MeetingAdded.Replaced else MeetingAdded.Added
    }

    // What an add left to undo, and the earlier meeting a Replace set aside, beside the meetings folder (never listed in it).
    private val undoFile get() = File(root.absoluteFile.parentFile, "meetings-undo.json")
    private val held get() = File(root.absoluteFile.parentFile, "meetings-replaced")

    private fun readUndo(): MeetingUndo? = runCatching { MeetingUndo.parse(undoFile.readText(Charsets.UTF_8)) }.getOrNull()

    private fun writeUndo(undo: MeetingUndo) = atomic(undoFile, undo.json().toByteArray(Charsets.UTF_8))

    /** Finishes a Replace or an Undo the process died inside, from the step its record names: a Replace is taken back and an Undo
     * is completed, so either way the earlier meeting is in the list again. What is then set aside under no undo's name was
     * replaced for good, and goes. A move that fails leaves the record and the earlier meeting for the next try. */
    private fun settle() {
        val undo = readUndo()
        if (undo?.step != null) {
            val earlier = File(held, undo.id)
            when {
                earlier.isDirectory -> {
                    dir(undo.id).deleteRecursively()
                    if (!earlier.renameTo(dir(undo.id))) return
                }
                undo.step == MeetingUndo.UNDOING && !undo.previous -> dir(undo.id).deleteRecursively()
            }
            undoFile.delete()
        }
        val named = readUndo()?.takeIf { it.previous }?.id
        held.listFiles().orEmpty().filter { it.name != named }.forEach { it.deleteRecursively() }
    }

    private fun hash(id: String): String = runCatching {
        java.security.MessageDigest.getInstance("SHA-256").digest(meetingFile(id).readBytes()).joinToString("") { "%02x".format(it) }
    }.getOrDefault("")

    /** The last add's undo while it lasts: until the meeting is changed (a summary written, deleted) or another file is added. One
     * that no longer holds ends here, and the earlier meeting a Replace set aside goes with it. */
    fun currentUndo(): MeetingUndo? = synchronized(this) {
        settle()
        val undo = readUndo() ?: return null
        // A step that could not be finished is tried again next time; until then the earlier meeting stays set aside.
        if (undo.step != null) return null
        if (state(undo.id) != null && hash(undo.id) == undo.hash) return undo
        finishUndo()
        null
    }

    /** Undo: the added meeting is deleted and, after a Replace, the earlier one put back. Null when there is nothing to undo. */
    fun undo(): MeetingUndo? = synchronized(this) {
        val undo = currentUndo() ?: return null
        writeUndo(undo.copy(step = MeetingUndo.UNDOING))
        settle()
        if (readUndo() != null) throw java.io.IOException("could not put the earlier meeting back")
        undo
    }

    /** Ends the undo. The record goes first, so what a Replace set aside is no undo's from then on and [settle] clears it even
     * when the process dies here. */
    private fun finishUndo() {
        val undo = readUndo() ?: return
        undoFile.delete()
        if (undo.previous) File(held, undo.id).deleteRecursively()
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
