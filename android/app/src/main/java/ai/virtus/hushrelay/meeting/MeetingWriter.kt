package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.WordsText
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale

internal class MeetingWritten(val bytes: ByteArray, val fileName: String, val notExported: List<MeetingSkip>)

/** Writes a `.hushrelaymeeting` file (docs/specs/hushrelay-meeting.md, "Writing"): UTF-8 without a byte order mark, text
 * cleaned, non-ASCII as itself, and every entry a reader would skip left out by the reader's own rules, in its order, and
 * counted in [MeetingWritten.notExported]. It never writes audio, a path, the person's name for the device or a link. */
internal object MeetingWriter {
    /** The title a meeting is written with when it has none usable: the schema requires one. */
    const val DEFAULT_TITLE = "Meeting"

    fun write(meeting: MeetingFile, appVersion: String): MeetingWritten {
        require(MeetingFormat.validId(meeting.id)) { "meeting id" }
        require(meeting.start.utcMs in 0..MeetingFormat.MAX_UTC_MS && kotlin.math.abs(meeting.start.offsetSeconds) <= MeetingFormat.MAX_OFFSET) { "meeting start" }
        val skipped = ArrayList<MeetingSkip>()
        val duration = meeting.durationMs.coerceIn(0, MeetingFormat.MAX_MS)

        fun line(path: String, raw: String?, limit: Int, letters: Boolean = false): String? {
            if (raw == null) return null
            val cleaned = WordsText.line(raw)
            val bad = cleaned.isEmpty() || WordsText.lineHidden(cleaned) || WordsText.length(cleaned) > limit ||
                (letters && !WordsText.hasLetterOrDigit(cleaned))
            if (bad) { skipped += MeetingSkip(path, "badField"); return null }
            return cleaned
        }
        // The schema requires madeBy.version and a title, so a file never leaves without them.
        val version = requireNotNull(line("madeBy.version", appVersion, MeetingFormat.MAX_APP_VERSION)) { "app version" }
        val zone = meeting.start.timeZone?.let(WordsText::line)?.takeIf(MeetingFormat::validZone)
        val title = line("title", meeting.title, MeetingFormat.MAX_TITLE, letters = true) ?: DEFAULT_TITLE
        val kind = meeting.device.kind?.takeIf { it in MeetingFormat.KINDS }
        val model = line("device.model", meeting.device.model, MeetingFormat.MAX_SHORT)
        val os = line("device.os", meeting.device.os, MeetingFormat.MAX_SHORT)
        val callApp = line("callApp", meeting.callApp, MeetingFormat.MAX_SHORT)
        val cleanup = if (meeting.cleanup.method == "rules") "rules" else "none"

        val speakers = ArrayList<MeetingSpeaker>()
        for ((index, speaker) in meeting.speakers.withIndex()) {
            val name = WordsText.line(speaker.name)
            val problem = if (speakers.size >= MeetingFormat.MAX_SPEAKERS) "overLimit"
                else if (!MeetingFormat.validSpeaker(speaker.id)) "badEntry"
                else MeetingReader.lineProblem(name, MeetingFormat.MAX_SPEAKER_NAME) ?: if (speakers.any { it.id == speaker.id }) "duplicate" else null
            if (problem != null) { skipped += MeetingSkip("speakers[$index]", problem); continue }
            speakers += MeetingSpeaker(speaker.id, name)
        }

        val segments = ArrayList<MeetingSegment>()
        val spans = HashSet<Triple<String, Long, Long>>()
        var total = 0L
        for ((index, segment) in meeting.segments.withIndex()) {
            val text = WordsText.output(segment.text)
            val cleaned = WordsText.output(segment.cleaned)
            val span = Triple(segment.source, segment.startMs, segment.endMs)
            val size = WordsText.length(text) + WordsText.length(cleaned)
            val problem = when {
                segments.size >= MeetingFormat.MAX_SEGMENTS -> "overLimit"
                segment.source !in MeetingFormat.SOURCES -> "badEntry"
                WordsText.outputHidden(text) || WordsText.outputHidden(cleaned) -> "hiddenCharacters"
                !WordsText.hasLetterOrDigit(text) -> "noLetters"
                WordsText.length(text) > MeetingFormat.MAX_SEGMENT_CHARS || WordsText.length(cleaned) > MeetingFormat.MAX_SEGMENT_CHARS -> "tooLong"
                segment.endMs < segment.startMs || segment.startMs !in 0..MeetingFormat.MAX_MS || segment.endMs !in 0..MeetingFormat.MAX_MS -> "badTiming"
                span in spans -> "duplicate"
                total + size > MeetingFormat.MAX_TOTAL_CHARS -> "overLimit"
                else -> null
            }
            if (problem != null) { skipped += MeetingSkip("segments[$index]", problem); continue }
            total += size
            spans += span
            segments += MeetingSegment(segment.startMs, segment.endMs, segment.source, text, cleaned, segment.speaker?.takeIf { id -> speakers.any { it.id == id } })
        }

        val summary = summary(meeting, skipped)
        val engine = if (summary == null) "none" else meeting.summarizer.engine.takeIf { it in MeetingFormat.ENGINES && it != "none" } ?: "none"
        val effective = if (engine == "none") null else summary
        val summarizerModel = if (effective == null) null else line("summarizer.model", meeting.summarizer.model, MeetingFormat.MAX_MODEL)

        val chapters = ArrayList<MeetingChapter>()
        for ((index, chapter) in meeting.chapters.withIndex()) {
            val chapterTitle = WordsText.line(chapter.title)
            val chapterSummary = WordsText.line(chapter.summary)
            val problem = if (chapters.size >= MeetingFormat.MAX_CHAPTERS) "overLimit"
                else MeetingReader.lineProblem(chapterTitle, MeetingFormat.MAX_CHAPTER_TITLE)
                    ?: if (chapter.startMs !in 0..MeetingFormat.MAX_MS || (chapters.isNotEmpty() && chapter.startMs <= chapters.last().startMs)) "badTiming" else null
            if (problem != null) { skipped += MeetingSkip("chapters[$index]", problem); continue }
            val keepSummary = !WordsText.lineHidden(chapterSummary) && WordsText.length(chapterSummary) <= MeetingFormat.MAX_CHAPTER_SUMMARY
            if (!keepSummary) skipped += MeetingSkip("chapters[$index].summary", "badField")
            chapters += MeetingChapter(chapterTitle, if (keepSummary) chapterSummary else "", chapter.startMs)
        }

        // Version 2's parts, each by the reader's rules; a file with none of them stays version 1.
        val tags = tags(meeting.tags, skipped)
        val moments = moments(meeting.moments, duration, effective?.decisions.orEmpty(), skipped)
        val templateName = line("templateName", meeting.templateName, MeetingFormat.MAX_TEMPLATE_NAME, letters = true)
        val fileVersion = if (tags.isEmpty() && moments.isEmpty() && templateName == null) 1 else 2

        val json = StringBuilder(4096 + total.toInt() * 2)
        json.append("{\n  \"format\": ").append(jsonQuote(MeetingFormat.FORMAT)).append(",\n  \"version\": ").append(fileVersion).append(",\n")
        json.append("  \"madeBy\": {\"app\": ").append(jsonQuote(MeetingFormat.APP))
        json.append(", \"version\": ").append(jsonQuote(version))
        json.append("},\n  \"id\": ").append(jsonQuote(meeting.id)).append(",\n")
        json.append("  \"title\": ").append(jsonQuote(title)).append(",\n")
        json.append("  \"start\": {\"utcMs\": ").append(meeting.start.utcMs).append(", \"offsetSeconds\": ").append(meeting.start.offsetSeconds)
        if (zone != null) json.append(", \"timeZone\": ").append(jsonQuote(zone))
        json.append("},\n  \"durationMs\": ").append(duration).append(",\n")
        val device = listOfNotNull(kind?.let { "\"kind\": ${jsonQuote(it)}" }, model?.let { "\"model\": ${jsonQuote(it)}" }, os?.let { "\"os\": ${jsonQuote(it)}" })
        json.append("  \"device\": {").append(device.joinToString(", ")).append("},\n")
        if (callApp != null) json.append("  \"callApp\": ").append(jsonQuote(callApp)).append(",\n")
        json.append("  \"cleanup\": {\"method\": ").append(jsonQuote(cleanup)).append("},\n")
        if (speakers.isNotEmpty()) {
            json.append("  \"speakers\": [").append(speakers.joinToString(", ") { "{\"id\": ${jsonQuote(it.id)}, \"name\": ${jsonQuote(it.name)}}" }).append("],\n")
        }
        json.append("  \"segments\": [")
        segments.forEachIndexed { i, s ->
            json.append(if (i == 0) "\n" else ",\n").append("    {\"startMs\": ").append(s.startMs).append(", \"endMs\": ").append(s.endMs)
                .append(", \"source\": ").append(jsonQuote(s.source)).append(", \"text\": ").append(jsonQuote(s.text))
                .append(", \"cleaned\": ").append(jsonQuote(s.cleaned))
            if (s.speaker != null) json.append(", \"speaker\": ").append(jsonQuote(s.speaker))
            json.append('}')
        }
        json.append(if (segments.isEmpty()) "],\n" else "\n  ],\n")
        json.append("  \"summarizer\": {\"engine\": ").append(jsonQuote(engine))
        if (summarizerModel != null) json.append(", \"model\": ").append(jsonQuote(summarizerModel))
        json.append("},\n")
        if (effective != null) appendSummary(json, effective)
        json.append("  \"chapters\": [")
        chapters.forEachIndexed { i, c ->
            json.append(if (i == 0) "\n" else ",\n").append("    {\"title\": ").append(jsonQuote(c.title)).append(", \"summary\": ")
                .append(jsonQuote(c.summary)).append(", \"startMs\": ").append(c.startMs).append('}')
        }
        json.append(if (chapters.isEmpty()) "]" else "\n  ]")
        if (meeting.chaptersRefined && chapters.isNotEmpty()) json.append(",\n  \"chaptersRefined\": true")
        if (tags.isNotEmpty()) json.append(",\n  \"tags\": [").append(tags.joinToString(", ") { jsonQuote(it) }).append(']')
        if (moments.isNotEmpty()) {
            json.append(",\n  \"moments\": [")
            moments.forEachIndexed { i, m ->
                json.append(if (i == 0) "\n" else ",\n").append("    {\"atMs\": ").append(m.atMs).append(", \"kind\": ").append(jsonQuote(m.kind))
                if (m.text != null) json.append(", \"text\": ").append(jsonQuote(m.text))
                json.append('}')
            }
            json.append("\n  ]")
        }
        if (templateName != null) json.append(",\n  \"templateName\": ").append(jsonQuote(templateName))
        json.append("\n}\n")
        return MeetingWritten(json.toString().toByteArray(Charsets.UTF_8), fileName(meeting.start.utcMs), skipped)
    }

    /** `hushrelay-meeting-<yyyymmdd>-<hhmm>.hushrelaymeeting` from the UTC start; never the title, which can hold private words. */
    fun fileName(utcMs: Long): String =
        "hushrelay-meeting-" + DateTimeFormatter.ofPattern("yyyyMMdd-HHmm", Locale.ROOT)
            .format(Instant.ofEpochMilli(utcMs).atOffset(ZoneOffset.UTC)) + "." + MeetingFormat.EXTENSION

    /** Version 2's tags as the reader keeps them: something to read, each key once, at most [MeetingFormat.MAX_TAGS]. */
    private fun tags(source: List<String>, skipped: MutableList<MeetingSkip>): List<String> {
        val kept = ArrayList<String>()
        for ((index, raw) in source.withIndex()) {
            val tag = WordsText.line(raw)
            val problem = when {
                kept.size >= MeetingFormat.MAX_TAGS -> "overLimit"
                WordsText.lineHidden(tag) -> "hiddenCharacters"
                tag.isEmpty() -> "noLetters"
                WordsText.length(tag) > MeetingFormat.MAX_TAG -> "tooLong"
                kept.any { WordsText.key(it) == WordsText.key(tag) } -> "duplicate"
                else -> null
            }
            if (problem != null) { skipped += MeetingSkip("tags[$index]", problem); continue }
            kept += tag
        }
        return kept
    }

    /** Version 2's moments as the reader keeps them: in time order within the meeting, a decision only while the summary has it. */
    private fun moments(source: List<MeetingMoment>, durationMs: Long, decisions: List<String>, skipped: MutableList<MeetingSkip>): List<MeetingMoment> {
        val decided = decisions.mapTo(HashSet(), WordsText::key)
        val kept = ArrayList<MeetingMoment>()
        for ((index, moment) in source.withIndex()) {
            val text = moment.text?.let(WordsText::line)
            val problem = when {
                kept.size >= MeetingFormat.MAX_MOMENTS -> "overLimit"
                moment.kind != "bookmark" && moment.kind != "decision" -> "badEntry"
                moment.kind == "decision" && text == null -> "badEntry"
                text != null && MeetingReader.lineProblem(text, MeetingFormat.MAX_MOMENT_TEXT) != null ->
                    MeetingReader.lineProblem(text, MeetingFormat.MAX_MOMENT_TEXT)
                moment.atMs !in 0..durationMs || (kept.isNotEmpty() && moment.atMs < kept.last().atMs) -> "badTiming"
                moment.kind == "decision" && WordsText.key(text.orEmpty()) !in decided -> "badEntry"
                else -> null
            }
            if (problem != null) { skipped += MeetingSkip("moments[$index]", problem); continue }
            kept += MeetingMoment(moment.atMs, moment.kind, text)
        }
        return kept
    }

    private fun summary(meeting: MeetingFile, skipped: MutableList<MeetingSkip>): MeetingSummary? {
        val source = meeting.summary ?: return null
        val text = WordsText.output(source.text)
        MeetingReader.bodyProblem(text, MeetingFormat.MAX_SUMMARY_CHARS)?.let {
            skipped += MeetingSkip("summary.text", it)
            return null
        }
        val decisions = ArrayList<String>()
        for ((index, raw) in source.decisions.withIndex()) {
            val item = WordsText.output(raw)
            val problem = if (decisions.size >= MeetingFormat.MAX_ITEMS) "overLimit"
                else MeetingReader.bodyProblem(item, MeetingFormat.MAX_ITEM_CHARS) ?: if (decisions.any { WordsText.key(it) == WordsText.key(item) }) "duplicate" else null
            if (problem != null) { skipped += MeetingSkip("summary.decisions[$index]", problem); continue }
            decisions += item
        }
        val steps = ArrayList<MeetingNextStep>()
        for ((index, raw) in source.nextSteps.withIndex()) {
            val item = WordsText.output(raw.text)
            val problem = if (steps.size >= MeetingFormat.MAX_ITEMS) "overLimit"
                else MeetingReader.bodyProblem(item, MeetingFormat.MAX_ITEM_CHARS) ?: if (steps.any { WordsText.key(it.text) == WordsText.key(item) }) "duplicate" else null
            if (problem != null) { skipped += MeetingSkip("summary.nextSteps[$index]", problem); continue }
            val owner = raw.owner?.let(WordsText::line)?.takeIf {
                it.isNotEmpty() && !WordsText.lineHidden(it) && WordsText.length(it) <= MeetingFormat.MAX_OWNER
            }
            if (raw.owner != null && owner == null) skipped += MeetingSkip("summary.nextSteps[$index].owner", "badField")
            steps += MeetingNextStep(item, owner)
        }
        val generated = source.generatedAtMs?.takeIf { it in 0..MeetingFormat.MAX_UTC_MS }
        return MeetingSummary(text, decisions, steps, generated, source.excerpted)
    }

    private fun appendSummary(json: StringBuilder, summary: MeetingSummary) {
        json.append("  \"summary\": {\n    \"text\": ").append(jsonQuote(summary.text)).append(",\n    \"decisions\": [")
            .append(summary.decisions.joinToString(", ") { jsonQuote(it) }).append("],\n    \"nextSteps\": [")
            .append(summary.nextSteps.joinToString(", ") { step ->
                "{\"text\": ${jsonQuote(step.text)}" + (step.owner?.let { ", \"owner\": ${jsonQuote(it)}" } ?: "") + "}"
            }).append(']')
        if (summary.generatedAtMs != null) json.append(",\n    \"generatedAtMs\": ").append(summary.generatedAtMs)
        if (summary.excerpted != null) json.append(",\n    \"excerpted\": ").append(summary.excerpted)
        json.append("\n  },\n")
    }
}

/** A JSON string literal: quotes, backslash and control characters escaped, everything else (non-ASCII too) as itself. */
internal fun jsonQuote(text: String): String {
    val out = StringBuilder(text.length + 2).append('"')
    for (c in text) when {
        c == '"' -> out.append("\\\"")
        c == '\\' -> out.append("\\\\")
        c == '\n' -> out.append("\\n")
        c == '\t' -> out.append("\\t")
        c < ' ' -> out.append("\\u").append("%04x".format(Locale.ROOT, c.code))
        else -> out.append(c)
    }
    return out.append('"').toString()
}
