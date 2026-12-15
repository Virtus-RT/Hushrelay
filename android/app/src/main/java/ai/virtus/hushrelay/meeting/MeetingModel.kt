package ai.virtus.hushrelay.meeting

/** The instant Record was pressed: Unix ms, the UTC offset in force then, and the zone's name when the system gave one. */
internal data class MeetingStart(val utcMs: Long, val offsetSeconds: Int, val timeZone: String? = null)

/** The device that recorded. Every field is optional on a read; a writer fills all three. */
internal data class MeetingDevice(val kind: String? = null, val model: String? = null, val os: String? = null)

/** One transcript line: [text] is what the recognizer heard, [cleaned] the same line after cleaning (never instead of it). */
internal data class MeetingSegment(val startMs: Long, val endMs: Long, val source: String, val text: String, val cleaned: String,
                                   val speaker: String? = null)

internal data class MeetingSpeaker(val id: String, val name: String)
internal data class MeetingNextStep(val text: String, val owner: String? = null)
internal data class MeetingSummary(val text: String, val decisions: List<String> = emptyList(),
                                   val nextSteps: List<MeetingNextStep> = emptyList(), val generatedAtMs: Long? = null,
                                   val excerpted: Boolean? = null)
internal data class MeetingChapter(val title: String, val summary: String, val startMs: Long)

/** Version 2: a timed mark. [kind] is `bookmark` ([text] its optional label) or `decision` ([text] a decision). */
internal data class MeetingMoment(val atMs: Long, val kind: String, val text: String? = null)

/** [engine] is one of [MeetingFormat.ENGINES] or `unknown`; [model] only when a writer named one. */
internal data class MeetingSummarizer(val engine: String, val model: String? = null)

/** `rules`, `none`, or `unknown` for a file that says nothing usable. */
internal data class MeetingCleanup(val method: String)

/** A part of a file (or of an export) left out: where it is and one of the spec's reason names. */
internal data class MeetingSkip(val path: String, val reason: String)

/** A meeting as a file carries it (docs/specs/hushrelay-meeting.md). No audio, ever. */
internal data class MeetingFile(
    val id: String,
    val start: MeetingStart,
    val durationMs: Long,
    val title: String? = null,
    val device: MeetingDevice = MeetingDevice(),
    val callApp: String? = null,
    val cleanup: MeetingCleanup = MeetingCleanup("unknown"),
    val speakers: List<MeetingSpeaker> = emptyList(),
    val segments: List<MeetingSegment> = emptyList(),
    val summarizer: MeetingSummarizer = MeetingSummarizer("none"),
    val summary: MeetingSummary? = null,
    val chapters: List<MeetingChapter> = emptyList(),
    val chaptersRefined: Boolean = false,
    val tags: List<String> = emptyList(),
    val moments: List<MeetingMoment> = emptyList(),
    val templateName: String? = null,
)

internal sealed interface MeetingRead {
    /** Nothing of the file is kept or shown. */
    data class Refused(val reason: String) : MeetingRead
    data class Read(val version: Long, val newerVersion: Boolean, val madeByApp: String?, val madeByVersion: String?,
                    val meeting: MeetingFile, val skipped: List<MeetingSkip>) : MeetingRead
}

/** The format's names and limits, in one place for the reader, the writer and the recorder. */
internal object MeetingFormat {
    const val FORMAT = "hushrelay.meeting"
    const val VERSION = 2L
    const val EXTENSION = "hushrelaymeeting"
    const val MIME_TYPE = "application/vnd.anomaly.hushrelay-meeting+json"
    const val APP = "Hushrelay for Android"

    const val MAX_BYTES = 16 * 1024 * 1024
    const val MAX_SEGMENTS = 10_000
    const val MAX_SEGMENT_CHARS = 4_000
    const val MAX_TOTAL_CHARS = 2_000_000
    const val MAX_SPEAKERS = 64
    const val MAX_SPEAKER_NAME = 64
    const val MAX_ITEMS = 50
    const val MAX_ITEM_CHARS = 500
    const val MAX_OWNER = 64
    const val MAX_SUMMARY_CHARS = 4_000
    const val MAX_CHAPTERS = 200
    const val MAX_CHAPTER_TITLE = 120
    const val MAX_CHAPTER_SUMMARY = 500
    const val MAX_TITLE = 200
    const val MAX_SHORT = 64
    const val MAX_APP_VERSION = 32
    const val MAX_MODEL = 128
    const val MAX_ID = 64
    const val MAX_MS = 172_800_000L
    const val MAX_UTC_MS = 4_102_444_800_000L
    const val MAX_OFFSET = 64_800
    const val MAX_TAGS = 20
    const val MAX_TAG = 64
    const val MAX_MOMENTS = 200
    const val MAX_MOMENT_TEXT = 120
    const val MAX_TEMPLATE_NAME = 64

    val SOURCES = setOf("microphone", "system", "room")
    val KINDS = setOf("mac", "windows", "linux", "iphone", "ipad", "android")
    val ENGINES = setOf("appleFoundationModels", "geminiNano", "opencode", "none")

    private val idShape = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
    private val zoneShape = Regex("[A-Za-z0-9_+/-]{1,64}")
    private val speakerShape = Regex("s[1-9][0-9]{0,5}")
    fun validId(id: String) = idShape.matches(id)
    fun validZone(zone: String) = zoneShape.matches(zone)
    fun validSpeaker(id: String) = speakerShape.matches(id)
}
