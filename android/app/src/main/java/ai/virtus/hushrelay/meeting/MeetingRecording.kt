package ai.virtus.hushrelay.meeting

import kotlinx.coroutines.flow.MutableStateFlow

/** What the recorder is doing, shared by the foreground service and the Meetings screen (one process). */
internal object MeetingRecording {
    data class State(
        /** The meeting being recorded, or null when nothing is. */
        val id: String? = null,
        /** SystemClock.elapsedRealtime when Record was pressed, for the timer. */
        val startedAt: Long = 0,
        /** Stopped listening; the last chunks are still being transcribed and the file written. */
        val finishing: Boolean = false,
        val lines: Int = 0,
        /** A note to show: one of [Note]. */
        val note: String? = null,
    ) {
        val active get() = id != null
    }

    object Note {
        const val MUTED = "muted"
        const val STOPPED_LONG = "tooLong"
        const val NO_SPACE = "noSpace"
        const val NO_MIC = "noMicrophone"
        const val UNAVAILABLE = "unavailable"
    }

    val state = MutableStateFlow(State())
}
