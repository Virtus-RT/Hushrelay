package ai.virtus.hushrelay.meeting

/** What the phone's on-device model can do right now. */
internal enum class ModelStatus { Available, Downloadable, Downloading, Unavailable }

/** Why the model refused a call, as far as the summarizer cares. */
internal enum class ModelProblem { BackgroundBlocked, Busy, Quota, NotAvailable, TooLarge, Other }

internal class ModelException(val problem: ModelProblem, cause: Throwable? = null) : Exception(problem.name, cause, false, false)

/** The on-device model behind the summary: [GeminiNano] on a phone with AICore, a fake in the tests. No call here ever leaves
 * the phone, and there is no other implementation: with none, the meeting keeps its transcript and no summary. */
internal interface SummaryModel {
    suspend fun status(): ModelStatus
    /** Downloads the model through the system (AICore) and returns when it is ready; throws [ModelException] when it can't. */
    suspend fun download()
    /** The most tokens one call may hold, input and output together. */
    suspend fun tokenLimit(): Int
    suspend fun countTokens(prompt: String): Int
    suspend fun generate(prompt: String, maxOutputTokens: Int): String
}

internal sealed interface SummaryOutcome {
    data class Done(val summary: MeetingSummary) : SummaryOutcome
    /** Never on this phone for this meeting: [reason] is a [SummaryReason]. The meeting keeps its transcript. */
    data class Skipped(val reason: String) : SummaryOutcome
    /** Not now: try again when [reason] allows (back in the app in front, after the model's download, later today). */
    data class Later(val reason: String) : SummaryOutcome
}

/** The meeting's summary, decisions and next steps, made on the phone with the model it is given, by map-reduce when the
 * meeting does not fit one call (the Prompt API holds about 4,000 tokens): each part is boiled down to notes, the notes are
 * joined, and joined again while they do not fit, then the last pass writes the answer. The caller runs it only while Hushrelay
 * is the app in front: AICore answers nothing else (`BACKGROUND_USE_BLOCKED`), and a refusal ends the run without a retry. */
internal class OnDeviceSummarizer(private val model: SummaryModel, private val now: () -> Long = System::currentTimeMillis) {
    companion object {
        /** The languages the Prompt API is validated in. A meeting in another language keeps its transcript and no summary. */
        val LANGUAGES = setOf("en", "ko")
        const val MIN_WORDS = 20
        const val NOTES_TOKENS = 350
        const val ANSWER_TOKENS = 600
        const val MAX_DEPTH = 3
    }

    suspend fun summarize(segments: List<MeetingSegment>, language: String, download: Boolean): SummaryOutcome {
        if (language !in LANGUAGES) return SummaryOutcome.Skipped(SummaryReason.LANGUAGE)
        val transcript = SummaryPrompts.transcript(segments)
        if (transcript.split(Regex("\\s+")).count { it.isNotEmpty() } < MIN_WORDS) return SummaryOutcome.Skipped(SummaryReason.TOO_SHORT)
        try {
            when (model.status()) {
                ModelStatus.Unavailable -> return SummaryOutcome.Skipped(SummaryReason.DEVICE)
                ModelStatus.Downloading -> return SummaryOutcome.Later(SummaryReason.DOWNLOAD)
                ModelStatus.Downloadable -> {
                    if (!download) return SummaryOutcome.Later(SummaryReason.DOWNLOAD)
                    model.download()
                }
                ModelStatus.Available -> Unit
            }
            return run(transcript)
        } catch (e: ModelException) {
            return when (e.problem) {
                ModelProblem.BackgroundBlocked -> SummaryOutcome.Later(SummaryReason.FOREGROUND)
                ModelProblem.Busy -> SummaryOutcome.Later(SummaryReason.BUSY)
                ModelProblem.Quota -> SummaryOutcome.Later(SummaryReason.QUOTA)
                ModelProblem.NotAvailable -> SummaryOutcome.Skipped(SummaryReason.DEVICE)
                ModelProblem.TooLarge, ModelProblem.Other -> SummaryOutcome.Later(SummaryReason.FAILED)
            }
        }
    }

    private suspend fun run(transcript: String): SummaryOutcome {
        val limit = model.tokenLimit()
        val fits: suspend (String, Int) -> Boolean = { prompt, output -> model.countTokens(prompt) + output <= limit }
        var text = transcript
        var depth = 0
        var excerpted = false
        while (!fits(SummaryPrompts.summary(text), ANSWER_TOKENS)) {
            if (depth >= MAX_DEPTH) { text = excerpt(text, fits); excerpted = true; break }
            val parts = split(text, limit, fits)
            val notes = ArrayList<String>()
            for ((i, part) in parts.withIndex()) notes += model.generate(SummaryPrompts.notes(i + 1, parts.size, part), NOTES_TOKENS).trim()
            text = notes.joinToString("\n")
            depth++
        }
        val answer = model.generate(SummaryPrompts.summary(text), ANSWER_TOKENS)
        val summary = SummaryPrompts.parse(answer, now(), excerpted) ?: return SummaryOutcome.Later(SummaryReason.FAILED)
        return SummaryOutcome.Done(summary)
    }

    /** [text]'s lines in groups that each fit a notes call, by halving a group the model counts too big. A single line too long
     * for a call is cut. */
    private suspend fun split(text: String, limit: Int, fits: suspend (String, Int) -> Boolean): List<String> {
        val lines = text.lines()
        suspend fun fit(group: List<String>): List<String> {
            val joined = group.joinToString("\n")
            if (fits(SummaryPrompts.notes(99, 99, joined), NOTES_TOKENS)) return listOf(joined)
            if (group.size == 1) return listOf(excerpt(joined, fits))
            val half = group.size / 2
            return fit(group.subList(0, half)) + fit(group.subList(half, group.size))
        }
        // Start from groups of about a call's worth of characters (a token is rarely under 2), so the halving is short.
        val size = maxOf(1, limit * 2)
        val groups = ArrayList<List<String>>()
        var current = ArrayList<String>()
        var chars = 0
        for (line in lines) {
            if (current.isNotEmpty() && chars + line.length > size) { groups += current; current = ArrayList(); chars = 0 }
            current += line; chars += line.length + 1
        }
        if (current.isNotEmpty()) groups += current
        return groups.flatMap { fit(it) }
    }

    /** The start of [text] that fits one summary call: the last resort, which the summary says (`excerpted`). */
    private suspend fun excerpt(text: String, fits: suspend (String, Int) -> Boolean): String {
        var keep = text
        while (keep.length > 200 && !fits(SummaryPrompts.summary(keep), ANSWER_TOKENS)) keep = keep.substring(0, keep.length * 3 / 4)
        return keep
    }
}

/** The language a meeting file's lines read as, for a summary offered on this phone: Korean by its letters, English by its most
 * common words, otherwise `und` (unknown), which no summary is offered for. Pure. */
internal object SummaryLanguage {
    private val english = setOf("the", "and", "to", "of", "a", "is", "that", "we", "you", "it", "for", "in", "i", "this", "on", "so")

    fun guess(segments: List<MeetingSegment>): String {
        val text = segments.joinToString(" ") { it.text }
        val letters = text.count(Char::isLetter)
        if (letters == 0) return "und"
        if (text.count { it in '\uAC00'..'\uD7A3' || it in '\u1100'..'\u11FF' || it in '\u3130'..'\u318F' } * 2 > letters) return "ko"
        val words = text.lowercase().split(Regex("[^\\p{L}']+")).filter(String::isNotEmpty)
        if (words.isEmpty()) return "und"
        return if (words.count { it in english } * 10 >= words.size) "en" else "und"
    }
}
