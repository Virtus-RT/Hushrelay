package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.WordsText

/** The prompts the on-device model is given, and the reading of what it answers. The instructions are in English whatever the
 * language of the meeting; each asks for the answer in the meeting's own language. Nothing here leaves the phone. */
internal object SummaryPrompts {
    private const val RULES = "Use only what the text says. Do not invent names, decisions, dates or owners. " +
        "Write in the same language as the text. Plain text only, no Markdown."

    /** The answer for a whole meeting, or for the notes of its parts. */
    fun summary(transcript: String) =
        "You summarize a meeting. $RULES\n" +
            "Reply in exactly this form:\n" +
            "SUMMARY: one to three sentences.\n" +
            "DECISIONS:\n- one decision per line, or - none\n" +
            "NEXT STEPS:\n- what is to be done | who, only when the text names them (leave out the | when it does not), or - none\n\n" +
            "Meeting text:\n<<<\n$transcript\n>>>"

    /** Short notes on one part of a long meeting, to be combined afterwards. */
    fun notes(part: Int, parts: Int, transcript: String) =
        "You take notes on part $part of $parts of a meeting. $RULES\n" +
            "Write short bullet lines starting with -: the points made, the decisions, and what someone agreed to do and who.\n\n" +
            "Meeting text:\n<<<\n$transcript\n>>>"

    /** What [summary] adds around the text, so a planner can count it once. */
    val summaryOverhead get() = summary("")
    val notesOverhead get() = notes(99, 99, "")

    /** The lines of a meeting as the model reads them: the cleaned text, or the raw text when cleaning left nothing. */
    fun transcript(segments: List<MeetingSegment>) =
        segments.joinToString("\n") { it.cleaned.ifBlank { it.text } }

    private val none = Regex("(?i)^(none|nothing|n/a|no decisions?|no next steps?)\\.?$")
    private val bullet = Regex("^\\s*(?:[-*•–]|\\d+[.)])\\s*")

    /** Reads the model's answer: the summary and its bullet lists. Lenient about case, bullets and bold, strict about what it
     * keeps: a summary without a letter or digit is no summary (null). The answer is data, never a command. */
    fun parse(answer: String, generatedAtMs: Long, excerpted: Boolean): MeetingSummary? {
        val plain = answer.replace("**", "").replace("__", "").trim()
        var section = "summary"
        val summary = StringBuilder()
        val decisions = ArrayList<String>()
        val steps = ArrayList<MeetingNextStep>()
        var labelled = false
        for (raw in plain.lines()) {
            val line = raw.trim()
            val head = Regex("(?i)^(summary|decisions?|next steps?|action items?)\\s*:\\s*(.*)$").find(line)
            if (head != null) {
                labelled = true
                section = when (head.groupValues[1].lowercase()) {
                    "summary" -> "summary"
                    "decision", "decisions" -> "decisions"
                    else -> "steps"
                }
                val rest = head.groupValues[2].trim()
                if (rest.isEmpty()) continue
                add(section, rest, summary, decisions, steps)
                continue
            }
            if (line.isNotEmpty()) add(section, line, summary, decisions, steps)
        }
        val text = summary.toString().trim()
        if (!WordsText.hasLetterOrDigit(text)) return null
        if (!labelled && text.length > MeetingFormat.MAX_SUMMARY_CHARS) return null
        return MeetingSummary(text.take(MeetingFormat.MAX_SUMMARY_CHARS), decisions.distinctBy(WordsText::key), steps.distinctBy { WordsText.key(it.text) },
            generatedAtMs, excerpted)
    }

    private fun add(section: String, line: String, summary: StringBuilder, decisions: MutableList<String>, steps: MutableList<MeetingNextStep>) {
        val item = line.replaceFirst(bullet, "").trim()
        when (section) {
            "summary" -> if (item.isNotEmpty()) { if (summary.isNotEmpty()) summary.append(' '); summary.append(item) }
            "decisions" -> if (item.isNotEmpty() && !none.matches(item)) decisions += item
            else -> if (item.isNotEmpty() && !none.matches(item)) {
                val cut = item.lastIndexOf('|')
                val owner = if (cut > 0) item.substring(cut + 1).trim().takeIf { it.isNotEmpty() && !none.matches(it) } else null
                steps += MeetingNextStep(if (cut > 0) item.substring(0, cut).trim() else item, owner)
            }
        }
    }
}
