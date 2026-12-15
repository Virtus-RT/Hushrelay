package ai.virtus.hushrelay.meeting

import java.util.Locale

/** Labs › Export formats and search in Meetings: whether a meeting holds every word of [query] (case and accents aside) in its
 * title, summary, decisions, next steps or transcript. Pure. */
internal object MeetingSearch {
    fun matches(query: String, title: String, meeting: MeetingFile?): Boolean = matchesFolded(query, fold(text(title, meeting)))

    /** [matches] over text already [fold]ed, as the list keeps it. */
    fun matchesFolded(query: String, folded: String): Boolean = fold(query).split(' ').filter(String::isNotEmpty).all(folded::contains)

    /** Everything a search reads, as one string. */
    fun text(title: String, meeting: MeetingFile?): String = buildString {
        append(title)
        meeting?.summary?.let { summary ->
            append(' ').append(summary.text)
            summary.decisions.forEach { append(' ').append(it) }
            summary.nextSteps.forEach { append(' ').append(it.text).append(' ').append(it.owner.orEmpty()) }
        }
        meeting?.chapters?.forEach { append(' ').append(it.title) }
        meeting?.segments?.forEach { append(' ').append(it.cleaned).append(' ').append(it.text) }
    }

    fun fold(text: String): String = java.text.Normalizer.normalize(text.lowercase(Locale.ROOT), java.text.Normalizer.Form.NFD)
        .replace(Regex("\\p{Mn}+"), "").replace(Regex("\\s+"), " ")
}
