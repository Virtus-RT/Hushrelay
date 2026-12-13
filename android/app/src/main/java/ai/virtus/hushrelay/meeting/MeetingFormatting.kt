package ai.virtus.hushrelay.meeting

import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/** What the Meetings screens show, from a meeting's data. Pure. */
internal object MeetingFormatting {
    /** `1:05:09` or `5:09`: a meeting's length. */
    fun duration(ms: Long): String {
        val total = ms.coerceAtLeast(0) / 1000
        val h = total / 3600
        val m = total % 3600 / 60
        val s = total % 60
        return if (h > 0) "%d:%02d:%02d".format(Locale.ROOT, h, m, s) else "%d:%02d".format(Locale.ROOT, m, s)
    }

    /** The start in the recorder's own zone (its UTC offset at that moment), as a short date and time in the reader's language. */
    fun start(start: MeetingStart, locale: Locale = Locale.getDefault()): String =
        DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withLocale(locale)
            .format(Instant.ofEpochMilli(start.utcMs).atOffset(ZoneOffset.ofTotalSeconds(start.offsetSeconds)))

    /** A line's place in the meeting. */
    fun at(ms: Long) = duration(ms)
}
