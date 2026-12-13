package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.speech.SpeechEdges
import ai.virtus.hushrelay.speech.speechSpan
import ai.virtus.hushrelay.words.WordsText
import kotlin.math.sqrt

/** Cuts a meeting's audio into chunks for the speech model: after [MIN_MS] at the first pause of [PAUSE_MS], and at [MAX_MS]
 * whatever is being said. A chunk is a few dozen seconds, so a person who walks out of the app, or whose phone is stopped
 * from Android's Task Manager, loses at most the chunk in progress. Pure: fed samples in order, it only says when. */
internal class ChunkCutter(private val rate: Int = 16_000) {
    private var samples = 0L
    private var quiet = 0L

    /** Takes the next [n] samples of [pcm] (from index 0) and says whether the chunk ends after them. */
    fun block(pcm: ShortArray, n: Int): Boolean {
        samples += n
        quiet = if (voiced(pcm, n)) 0 else quiet + n
        val done = samples >= rate * MAX_MS / 1000 ||
            (samples >= rate * MIN_MS / 1000 && quiet >= rate * PAUSE_MS / 1000)
        if (done) { samples = 0; quiet = 0 }
        return done
    }

    companion object {
        const val MIN_MS = 25_000
        const val MAX_MS = 40_000
        const val PAUSE_MS = 400

        /** The same test dictation uses for a voiced block: its level above 0.4% of full scale. */
        fun voiced(pcm: ShortArray, n: Int): Boolean {
            if (n <= 0) return false
            var energy = 0.0
            for (i in 0 until n) energy += pcm[i].toDouble() * pcm[i]
            return sqrt(energy / n) / 32768.0 > .004
        }
    }
}

/** Whether the microphone has read only exact zeros for a second: a microphone's own noise never reads exactly 0, so this means the
 * phone muted the capture (a call took the microphone, Android's microphone switch) while the recorder carries on. */
internal class MuteWatch(private val rate: Int = 16_000) {
    private var zeros = 0L

    /** Takes the next [n] samples of [pcm] (from index 0) and says whether the capture has been silenced for a second. */
    fun block(pcm: ShortArray, n: Int): Boolean {
        var live = false
        for (i in 0 until n) if (pcm[i].toInt() != 0) { live = true; break }
        zeros = if (live) 0 else zeros + n
        return zeros >= rate
    }
}

/** What one chunk of audio came to. */
internal sealed interface ChunkOutcome {
    /** Nothing was said in it: no model ran. */
    data object Silent : ChunkOutcome
    /** The model ran and heard no words (or only a bracketed sound tag such as "[BLANK_AUDIO]"). */
    data object NoWords : ChunkOutcome
    /** The model failed: the chunk's audio is kept for one retry on the next launch. */
    data object Failed : ChunkOutcome
    data class Heard(val segment: MeetingSegment) : ChunkOutcome
}

/** Transcribes one chunk of 16 kHz audio: finds the speech in it as dictation does, runs [decode] on that span, and keeps both
 * the line as heard (`text`) and the same line cleaned (`cleaned`), never one instead of the other. [startMs] is where the chunk
 * begins in the meeting. Pure apart from the two functions it is given. */
internal fun transcribeChunk(pcm: ShortArray, count: Int, startMs: Long, rate: Int = 16_000,
                             decode: (ShortArray, Int) -> String?, clean: (String) -> String): ChunkOutcome {
    val edges = SpeechEdges(rate)
    val block = rate / 25
    var at = 0
    val scratch = ShortArray(block)
    while (at < count) {
        val n = minOf(block, count - at)
        System.arraycopy(pcm, at, scratch, 0, n)
        edges.block(at, n, ChunkCutter.voiced(scratch, n))
        at += n
    }
    if (edges.first < 0) return ChunkOutcome.Silent
    val span = speechSpan(edges.first, edges.last, count, rate)
    val length = span.last + 1 - span.first
    val heard = decode(pcm.copyOfRange(span.first, span.last + 1), length) ?: return ChunkOutcome.Failed
    val raw = WordsText.output(heard).trim()
    if (!WordsText.hasLetterOrDigit(raw) || nonSpeech(raw)) return ChunkOutcome.NoWords
    val endMs = startMs + (span.last + 1) * 1000L / rate
    return ChunkOutcome.Heard(MeetingSegment(startMs + span.first * 1000L / rate, endMs, "room", raw, WordsText.output(clean(raw)).trim()))
}

/** A whole line that is one bracketed sound tag, which the speech model writes for noise: "[BLANK_AUDIO]", "(music)". */
internal fun nonSpeech(text: String): Boolean {
    val t = text.trim()
    return t.length >= 2 && ((t.first() == '[' && t.last() == ']') || (t.first() == '(' && t.last() == ')')) &&
        t.count { it == '[' || it == '(' } == 1
}
