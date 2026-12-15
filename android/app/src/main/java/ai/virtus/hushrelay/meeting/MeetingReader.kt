package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.Json
import ai.virtus.hushrelay.words.JsonRefusal
import ai.virtus.hushrelay.words.StrictJson
import ai.virtus.hushrelay.words.WordsText
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import kotlin.math.abs

/** Reads a `.hushrelaymeeting` file's bytes exactly as docs/specs/hushrelay-meeting.md's "Reading, step by step" says.
 * Pure: no file, log or network, and nothing in it is ever followed, fetched or run. A refused file keeps nothing; otherwise
 * every entry that breaks a rule is skipped with a reason and the rest is read. */
internal object MeetingReader {
    private val known = setOf("format", "version", "madeBy", "id", "title", "start", "durationMs", "device", "callApp",
        "cleanup", "speakers", "segments", "summarizer", "summary", "chapters", "chaptersRefined", "tags", "moments", "templateName")

    fun read(bytes: ByteArray): MeetingRead {
        if (bytes.size > MeetingFormat.MAX_BYTES) return MeetingRead.Refused("tooLarge")
        val bom = bytes.size >= 3 && bytes[0] == 0xEF.toByte() && bytes[1] == 0xBB.toByte() && bytes[2] == 0xBF.toByte()
        val from = if (bom) 3 else 0
        val text = try {
            StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes, from, bytes.size - from)).toString()
        } catch (_: CharacterCodingException) {
            return MeetingRead.Refused("notUTF8")
        }
        if (text.all { it == ' ' || it == '\t' || it == '\n' || it == '\r' }) return MeetingRead.Refused("empty")
        val root = try { StrictJson.parse(text) } catch (refusal: JsonRefusal) { return MeetingRead.Refused(refusal.reason) }
        if (root !is Json.Obj) return MeetingRead.Refused("notAnObject")
        val top = root.members
        if ((top["format"] as? Json.Str)?.value != MeetingFormat.FORMAT) return MeetingRead.Refused("notHushrelayMeeting")
        val version = whole(top["version"])?.takeIf { it >= 1 } ?: return MeetingRead.Refused("badVersion")

        val id = (top["id"] as? Json.Str)?.value?.takeIf(MeetingFormat::validId) ?: return MeetingRead.Refused("badMeeting")
        val startObject = (top["start"] as? Json.Obj)?.members ?: return MeetingRead.Refused("badMeeting")
        val utcMs = whole(startObject["utcMs"])?.takeIf { it in 0..MeetingFormat.MAX_UTC_MS } ?: return MeetingRead.Refused("badMeeting")
        val offset = whole(startObject["offsetSeconds"])?.takeIf { abs(it) <= MeetingFormat.MAX_OFFSET } ?: return MeetingRead.Refused("badMeeting")
        val durationMs = whole(top["durationMs"])?.takeIf { it in 0..MeetingFormat.MAX_MS } ?: return MeetingRead.Refused("badMeeting")

        val skipped = ArrayList<MeetingSkip>()
        for (key in top.keys) if (key !in known) skipped += MeetingSkip(key, "unknownField")
        for (key in startObject.keys) if (key != "utcMs" && key != "offsetSeconds" && key != "timeZone") skipped += MeetingSkip("start.$key", "unknownField")
        val zone = startObject["timeZone"]?.let { value ->
            (value as? Json.Str)?.value?.let(WordsText::line)?.takeIf(MeetingFormat::validZone) ?: run { skipped += MeetingSkip("start.timeZone", "badField"); null }
        }

        var app: String? = null
        var appVersion: String? = null
        top["madeBy"]?.let { madeBy ->
            if (madeBy !is Json.Obj) { skipped += MeetingSkip("madeBy", "badField"); return@let }
            for ((key, value) in madeBy.members) {
                val limit = when (key) { "app" -> MeetingFormat.MAX_SHORT; "version" -> MeetingFormat.MAX_APP_VERSION; else -> 0 }
                if (limit == 0) { skipped += MeetingSkip("madeBy.$key", "unknownField"); continue }
                val cleaned = lineOf(value, limit)
                if (cleaned == null) { skipped += MeetingSkip("madeBy.$key", "badField"); continue }
                if (key == "app") app = cleaned else appVersion = cleaned
            }
        }

        val title = top["title"]?.let { value ->
            lineOf(value, MeetingFormat.MAX_TITLE)?.takeIf(WordsText::hasLetterOrDigit) ?: run { skipped += MeetingSkip("title", "badField"); null }
        }
        val device = top["device"]?.let { device(it, skipped) } ?: MeetingDevice()
        val callApp = top["callApp"]?.let { value ->
            lineOf(value, MeetingFormat.MAX_SHORT) ?: run { skipped += MeetingSkip("callApp", "badField"); null }
        }
        val cleanup = top["cleanup"]?.let { cleanup(it, skipped) } ?: MeetingCleanup("unknown")
        val speakers = top["speakers"]?.let { speakers(it, skipped) }.orEmpty()
        val segments = top["segments"]?.let { segments(it, speakers.mapTo(HashSet()) { s -> s.id }, skipped) }.orEmpty()
        val summary = top["summary"]?.let { summary(it, skipped) }
        val summarizer = summarizer(top["summarizer"], summary != null, skipped)
        val chapters = top["chapters"]?.let { chapters(it, skipped) }.orEmpty()
        val refined = top["chaptersRefined"]?.let { value ->
            (value as? Json.Bool)?.value ?: run { skipped += MeetingSkip("chaptersRefined", "badField"); null }
        } ?: false

        val tags = top["tags"]?.let { tags(it, skipped) }.orEmpty()
        val moments = top["moments"]?.let { moments(it, durationMs, summary?.decisions.orEmpty(), skipped) }.orEmpty()
        val templateName = top["templateName"]?.let { value ->
            (value as? Json.Str)?.value?.let(WordsText::line)?.takeIf { lineProblem(it, MeetingFormat.MAX_TEMPLATE_NAME) == null }
                ?: run { skipped += MeetingSkip("templateName", "badField"); null }
        }

        val meeting = MeetingFile(id, MeetingStart(utcMs, offset.toInt(), zone), durationMs, title, device, callApp, cleanup, speakers,
            segments, summarizer, summary, chapters, refined, tags, moments, templateName)
        return MeetingRead.Read(version, version > MeetingFormat.VERSION, app, appVersion, meeting, skipped)
    }

    /** A whole number: an integer value, "1.0" included, small enough that a 64-bit float holds it exactly. */
    private fun whole(value: Json?): Long? {
        val number = (value as? Json.Num)?.text?.toDouble() ?: return null
        if (!number.isFinite() || number != Math.floor(number) || abs(number) > 9.0e15) return null
        return number.toLong()
    }

    /** A cleaned line string that is non-empty, at most [limit] characters and holds no hidden character; null otherwise. */
    fun lineOf(value: Json, limit: Int): String? {
        val cleaned = (value as? Json.Str)?.value?.let(WordsText::line) ?: return null
        return cleaned.takeIf { it.isNotEmpty() && !WordsText.lineHidden(it) && WordsText.length(it) <= limit }
    }

    private fun unknown(members: Map<String, Json>, allowed: Set<String>, path: String, skipped: MutableList<MeetingSkip>) {
        for (key in members.keys) if (key !in allowed) skipped += MeetingSkip("$path.$key", "unknownField")
    }

    private fun device(value: Json, skipped: MutableList<MeetingSkip>): MeetingDevice {
        if (value !is Json.Obj) { skipped += MeetingSkip("device", "badField"); return MeetingDevice() }
        unknown(value.members, setOf("kind", "model", "os"), "device", skipped)
        fun field(name: String) = value.members[name]?.let { raw ->
            lineOf(raw, MeetingFormat.MAX_SHORT)?.takeIf { name != "kind" || it in MeetingFormat.KINDS }
                ?: run { skipped += MeetingSkip("device.$name", "badField"); null }
        }
        return MeetingDevice(field("kind"), field("model"), field("os"))
    }

    private fun cleanup(value: Json, skipped: MutableList<MeetingSkip>): MeetingCleanup {
        if (value !is Json.Obj) { skipped += MeetingSkip("cleanup", "badField"); return MeetingCleanup("unknown") }
        unknown(value.members, setOf("method"), "cleanup", skipped)
        val method = (value.members["method"] as? Json.Str)?.value?.takeIf { it == "rules" || it == "none" }
        if (method == null) skipped += MeetingSkip("cleanup.method", "badField")
        return MeetingCleanup(method ?: "unknown")
    }

    private fun summarizer(value: Json?, hasSummary: Boolean, skipped: MutableList<MeetingSkip>): MeetingSummarizer {
        val missing = MeetingSummarizer(if (hasSummary) "unknown" else "none")
        if (value == null) return missing
        if (value !is Json.Obj) { skipped += MeetingSkip("summarizer", "badField"); return missing }
        unknown(value.members, setOf("engine", "model"), "summarizer", skipped)
        val engine = (value.members["engine"] as? Json.Str)?.value?.takeIf { it in MeetingFormat.ENGINES }
        if (engine == null) skipped += MeetingSkip("summarizer.engine", "badField")
        val model = value.members["model"]?.let { raw ->
            lineOf(raw, MeetingFormat.MAX_MODEL) ?: run { skipped += MeetingSkip("summarizer.model", "badField"); null }
        }
        return MeetingSummarizer(engine ?: "unknown", model)
    }

    /** A line string's first problem: hidden characters, no letter or digit, too long. */
    fun lineProblem(line: String, limit: Int): String? = when {
        WordsText.lineHidden(line) -> "hiddenCharacters"
        !WordsText.hasLetterOrDigit(line) -> "noLetters"
        WordsText.length(line) > limit -> "tooLong"
        else -> null
    }

    /** A body string's first problem (it keeps LF and TAB, and is never trimmed). */
    fun bodyProblem(text: String, limit: Int): String? = when {
        WordsText.outputHidden(text) -> "hiddenCharacters"
        !WordsText.hasLetterOrDigit(text) -> "noLetters"
        WordsText.length(text) > limit -> "tooLong"
        else -> null
    }

    private fun speakers(part: Json, skipped: MutableList<MeetingSkip>): List<MeetingSpeaker> {
        if (part !is Json.Arr) { skipped += MeetingSkip("speakers", "badPart"); return emptyList() }
        val read = ArrayList<MeetingSpeaker>()
        val ids = HashSet<String>()
        for ((index, entry) in part.items.withIndex()) {
            val path = "speakers[$index]"
            fun skip(reason: String) { skipped += MeetingSkip(path, reason) }
            if (read.size >= MeetingFormat.MAX_SPEAKERS) { skip("overLimit"); continue }
            val members = (entry as? Json.Obj)?.members
            val id = (members?.get("id") as? Json.Str)?.value?.takeIf(MeetingFormat::validSpeaker)
            val rawName = (members?.get("name") as? Json.Str)?.value
            if (members == null || id == null || rawName == null) { skip("badEntry"); continue }
            val name = WordsText.line(rawName)
            val problem = lineProblem(name, MeetingFormat.MAX_SPEAKER_NAME) ?: if (id in ids) "duplicate" else null
            if (problem != null) { skip(problem); continue }
            unknown(members, setOf("id", "name"), path, skipped)
            ids += id
            read += MeetingSpeaker(id, name)
        }
        return read
    }

    private fun segments(part: Json, speakerIds: Set<String>, skipped: MutableList<MeetingSkip>): List<MeetingSegment> {
        if (part !is Json.Arr) { skipped += MeetingSkip("segments", "badPart"); return emptyList() }
        val read = ArrayList<MeetingSegment>()
        val spans = HashSet<Triple<String, Long, Long>>()
        var total = 0L
        for ((index, entry) in part.items.withIndex()) {
            val path = "segments[$index]"
            fun skip(reason: String) { skipped += MeetingSkip(path, reason) }
            if (read.size >= MeetingFormat.MAX_SEGMENTS) { skip("overLimit"); continue }
            val members = (entry as? Json.Obj)?.members
            val startMs = whole(members?.get("startMs"))
            val endMs = whole(members?.get("endMs"))
            val source = (members?.get("source") as? Json.Str)?.value
            val rawText = (members?.get("text") as? Json.Str)?.value
            if (members == null || startMs == null || endMs == null || source == null || rawText == null) { skip("badEntry"); continue }
            if (source !in MeetingFormat.SOURCES) { skip("badEntry"); continue }
            val text = WordsText.output(rawText)
            val cleaned = (members["cleaned"] as? Json.Str)?.value?.let(WordsText::output)
            if (WordsText.outputHidden(text) || (cleaned != null && WordsText.outputHidden(cleaned))) { skip("hiddenCharacters"); continue }
            if (!WordsText.hasLetterOrDigit(text)) { skip("noLetters"); continue }
            if (WordsText.length(text) > MeetingFormat.MAX_SEGMENT_CHARS ||
                (cleaned != null && WordsText.length(cleaned) > MeetingFormat.MAX_SEGMENT_CHARS)) { skip("tooLong"); continue }
            if (endMs < startMs || startMs !in 0..MeetingFormat.MAX_MS || endMs !in 0..MeetingFormat.MAX_MS) { skip("badTiming"); continue }
            val span = Triple(source, startMs, endMs)
            if (span in spans) { skip("duplicate"); continue }
            val size = WordsText.length(text) + WordsText.length(cleaned ?: text)
            if (total + size > MeetingFormat.MAX_TOTAL_CHARS) { skip("overLimit"); continue }
            total += size
            spans += span
            if (cleaned == null) skipped += MeetingSkip("$path.cleaned", "badField")
            val speaker = members["speaker"]?.let { raw ->
                (raw as? Json.Str)?.value?.takeIf { it in speakerIds } ?: run { skipped += MeetingSkip("$path.speaker", "badField"); null }
            }
            unknown(members, setOf("startMs", "endMs", "source", "text", "cleaned", "speaker"), path, skipped)
            read += MeetingSegment(startMs, endMs, source, text, cleaned ?: text, speaker)
        }
        return read
    }

    private fun summary(part: Json, skipped: MutableList<MeetingSkip>): MeetingSummary? {
        if (part !is Json.Obj) { skipped += MeetingSkip("summary", "badPart"); return null }
        val members = part.members
        unknown(members, setOf("text", "decisions", "nextSteps", "generatedAtMs", "excerpted"), "summary", skipped)
        val text = (members["text"] as? Json.Str)?.value?.let(WordsText::output)
            ?.takeIf { bodyProblem(it, MeetingFormat.MAX_SUMMARY_CHARS) == null } ?: run { skipped += MeetingSkip("summary.text", "badField"); "" }
        val decisions = members["decisions"]?.let { decisions(it, skipped) }.orEmpty()
        val steps = members["nextSteps"]?.let { nextSteps(it, skipped) }.orEmpty()
        val generated = members["generatedAtMs"]?.let { raw ->
            whole(raw)?.takeIf { it in 0..MeetingFormat.MAX_UTC_MS } ?: run { skipped += MeetingSkip("summary.generatedAtMs", "badField"); null }
        }
        val excerpted = members["excerpted"]?.let { raw ->
            (raw as? Json.Bool)?.value ?: run { skipped += MeetingSkip("summary.excerpted", "badField"); null }
        }
        return MeetingSummary(text, decisions, steps, generated, excerpted)
    }

    private fun decisions(part: Json, skipped: MutableList<MeetingSkip>): List<String> {
        if (part !is Json.Arr) { skipped += MeetingSkip("summary.decisions", "badPart"); return emptyList() }
        val read = ArrayList<String>()
        val keys = HashSet<String>()
        for ((index, entry) in part.items.withIndex()) {
            val path = "summary.decisions[$index]"
            if (read.size >= MeetingFormat.MAX_ITEMS) { skipped += MeetingSkip(path, "overLimit"); continue }
            val raw = (entry as? Json.Str)?.value
            if (raw == null) { skipped += MeetingSkip(path, "badEntry"); continue }
            val text = WordsText.output(raw)
            val problem = bodyProblem(text, MeetingFormat.MAX_ITEM_CHARS) ?: if (WordsText.key(text) in keys) "duplicate" else null
            if (problem != null) { skipped += MeetingSkip(path, problem); continue }
            keys += WordsText.key(text)
            read += text
        }
        return read
    }

    private fun nextSteps(part: Json, skipped: MutableList<MeetingSkip>): List<MeetingNextStep> {
        if (part !is Json.Arr) { skipped += MeetingSkip("summary.nextSteps", "badPart"); return emptyList() }
        val read = ArrayList<MeetingNextStep>()
        val keys = HashSet<String>()
        for ((index, entry) in part.items.withIndex()) {
            val path = "summary.nextSteps[$index]"
            if (read.size >= MeetingFormat.MAX_ITEMS) { skipped += MeetingSkip(path, "overLimit"); continue }
            val members = (entry as? Json.Obj)?.members
            val raw = (members?.get("text") as? Json.Str)?.value
            if (members == null || raw == null) { skipped += MeetingSkip(path, "badEntry"); continue }
            val text = WordsText.output(raw)
            val problem = bodyProblem(text, MeetingFormat.MAX_ITEM_CHARS) ?: if (WordsText.key(text) in keys) "duplicate" else null
            if (problem != null) { skipped += MeetingSkip(path, problem); continue }
            keys += WordsText.key(text)
            unknown(members, setOf("text", "owner"), path, skipped)
            val owner = members["owner"]?.let { value ->
                lineOf(value, MeetingFormat.MAX_OWNER) ?: run { skipped += MeetingSkip("$path.owner", "badField"); null }
            }
            read += MeetingNextStep(text, owner)
        }
        return read
    }

    /** Version 2's tags: a tag needs no letter, only something, and each key once. */
    private fun tags(part: Json, skipped: MutableList<MeetingSkip>): List<String> {
        if (part !is Json.Arr) { skipped += MeetingSkip("tags", "badPart"); return emptyList() }
        val read = ArrayList<String>()
        val keys = HashSet<String>()
        for ((index, entry) in part.items.withIndex()) {
            val path = "tags[$index]"
            if (read.size >= MeetingFormat.MAX_TAGS) { skipped += MeetingSkip(path, "overLimit"); continue }
            val raw = (entry as? Json.Str)?.value
            if (raw == null) { skipped += MeetingSkip(path, "badEntry"); continue }
            val tag = WordsText.line(raw)
            val problem = when {
                WordsText.lineHidden(tag) -> "hiddenCharacters"
                tag.isEmpty() -> "noLetters"
                WordsText.length(tag) > MeetingFormat.MAX_TAG -> "tooLong"
                WordsText.key(tag) in keys -> "duplicate"
                else -> null
            }
            if (problem != null) { skipped += MeetingSkip(path, problem); continue }
            keys += WordsText.key(tag)
            read += tag
        }
        return read
    }

    /** Version 2's moments, checked like chapters; a decision's text must be one of the summary's decisions. */
    private fun moments(part: Json, durationMs: Long, decisions: List<String>, skipped: MutableList<MeetingSkip>): List<MeetingMoment> {
        if (part !is Json.Arr) { skipped += MeetingSkip("moments", "badPart"); return emptyList() }
        val decided = decisions.mapTo(HashSet(), WordsText::key)
        val read = ArrayList<MeetingMoment>()
        for ((index, entry) in part.items.withIndex()) {
            val path = "moments[$index]"
            fun skip(reason: String) { skipped += MeetingSkip(path, reason) }
            if (read.size >= MeetingFormat.MAX_MOMENTS) { skip("overLimit"); continue }
            val members = (entry as? Json.Obj)?.members
            val atMs = whole(members?.get("atMs"))?.takeIf { it >= 0 }
            val kind = (members?.get("kind") as? Json.Str)?.value?.takeIf { it == "bookmark" || it == "decision" }
            val rawText = members?.get("text")
            if (members == null || atMs == null || kind == null || (rawText != null && rawText !is Json.Str) ||
                (kind == "decision" && rawText == null)) { skip("badEntry"); continue }
            val text = (rawText as? Json.Str)?.value?.let(WordsText::line)
            val problem = text?.let { lineProblem(it, MeetingFormat.MAX_MOMENT_TEXT) }
                ?: if (atMs > durationMs || (read.isNotEmpty() && atMs < read.last().atMs)) "badTiming"
                else if (kind == "decision" && WordsText.key(text.orEmpty()) !in decided) "badEntry" else null
            if (problem != null) { skip(problem); continue }
            unknown(members, setOf("atMs", "kind", "text"), path, skipped)
            read += MeetingMoment(atMs, kind, text)
        }
        return read
    }

    private fun chapters(part: Json, skipped: MutableList<MeetingSkip>): List<MeetingChapter> {
        if (part !is Json.Arr) { skipped += MeetingSkip("chapters", "badPart"); return emptyList() }
        val read = ArrayList<MeetingChapter>()
        for ((index, entry) in part.items.withIndex()) {
            val path = "chapters[$index]"
            fun skip(reason: String) { skipped += MeetingSkip(path, reason) }
            if (read.size >= MeetingFormat.MAX_CHAPTERS) { skip("overLimit"); continue }
            val members = (entry as? Json.Obj)?.members
            val rawTitle = (members?.get("title") as? Json.Str)?.value
            val startMs = whole(members?.get("startMs"))
            if (members == null || rawTitle == null || startMs == null) { skip("badEntry"); continue }
            val title = WordsText.line(rawTitle)
            val problem = lineProblem(title, MeetingFormat.MAX_CHAPTER_TITLE)
                ?: if (startMs !in 0..MeetingFormat.MAX_MS || (read.isNotEmpty() && startMs <= read.last().startMs)) "badTiming" else null
            if (problem != null) { skip(problem); continue }
            unknown(members, setOf("title", "summary", "startMs"), path, skipped)
            val summary = members["summary"]?.let { value ->
                val cleaned = (value as? Json.Str)?.value?.let(WordsText::line)
                cleaned?.takeIf { !WordsText.lineHidden(it) && WordsText.length(it) <= MeetingFormat.MAX_CHAPTER_SUMMARY }
                    ?: run { skipped += MeetingSkip("$path.summary", "badField"); null }
            }.orEmpty()
            read += MeetingChapter(title, summary, startMs)
        }
        return read
    }
}
