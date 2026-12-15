package ai.virtus.hushrelay.meeting

import android.content.Context
import ai.virtus.hushrelay.speech.LocalSpeech
import ai.virtus.hushrelay.speech.SpeechOptions
import ai.virtus.hushrelay.speech.SpeechPreferences
import ai.virtus.hushrelay.speech.SpokenCleanup
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicLong

/** Turns a meeting's audio chunks into transcript lines with the speech models Hushrelay already has (Whisper, or Parakeet for
 * English with Faster English dictation on), then cleans each line with [SpokenCleanup] and keeps both: the line as heard
 * (`text`) and the cleaned one (`cleaned`). A chunk's audio sits in the cache only until its text is on disk; Hushrelay keeps
 * no meeting audio. Never translates, and never sends anything anywhere. */
internal class MeetingTranscriber(private val context: Context, private val store: MeetingStore, private val chunks: File) {
    private val recognizer by lazy { LocalSpeech(context.applicationContext) }
    private val speech by lazy { SpeechPreferences(context.applicationContext) }

    /** Dictation's options for a meeting: the person's language and models, the transcript as the model heard it. */
    fun options(): SpeechOptions = speech.options(null).copy(translate = false, clean = false)

    /** The language a meeting starts in: the dictation language (what Automatic follows, when it is chosen). */
    fun language(): String = speech.spoken.code

    fun folder(id: String) = File(chunks, id)

    /** Saves a chunk's audio where a stopped process can still find it, ahead of its transcription. */
    fun keep(id: String, startMs: Long, pcm: ShortArray, count: Int): File {
        val file = File(folder(id).apply { mkdirs() }, "$startMs.pcm")
        val bytes = ByteBuffer.allocate(count * 2).order(ByteOrder.LITTLE_ENDIAN)
        bytes.asShortBuffer().put(pcm, 0, count)
        file.outputStream().use { it.write(bytes.array()) }
        return file
    }

    /** Transcribes one chunk's file and, when words were heard, appends the line to the meeting before the audio goes. A chunk
     * the model failed on is kept when [keepOnFailure], for one retry later; every other chunk's audio is deleted. */
    fun process(id: String, file: File, keepOnFailure: Boolean): ChunkOutcome {
        val startMs = file.nameWithoutExtension.toLongOrNull() ?: return ChunkOutcome.Failed.also { file.delete() }
        val raw = file.readBytes()
        val samples = ShortArray(raw.size / 2)
        ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(samples)
        val outcome = process(id, startMs, samples, samples.size)
        if (outcome !is ChunkOutcome.Failed || !keepOnFailure) file.delete()
        return outcome
    }

    /** Transcribes [count] samples of 16 kHz audio held only in memory (an imported file's chunk) that start [startMs] into the
     * meeting, and appends the line when words were heard. */
    fun process(id: String, startMs: Long, samples: ShortArray, count: Int): ChunkOutcome {
        val options = options()
        var language = store.state(id)?.language ?: options.spoken.code
        val outcome = try {
            transcribeChunk(samples, count, startMs,
                decode = { pcm, n ->
                    val heard = recognizer.decode(pcm, n, options, nextJob())
                    heard.spoken?.let { language = it.code }
                    heard.text
                },
                clean = { SpokenCleanup.clean(it, language) })
        } catch (_: Exception) {
            ChunkOutcome.Failed
        }
        if (outcome is ChunkOutcome.Heard) {
            store.append(id, outcome.segment)
            store.update(id) { it.copy(language = language, lines = it.lines + 1, durationMs = maxOf(it.durationMs, outcome.segment.endMs)) }
        }
        return outcome
    }

    /** A meeting's chunks a stopped process left behind, oldest first. */
    fun leftovers(id: String): List<File> = folder(id).listFiles { f -> f.extension == "pcm" }.orEmpty().sortedBy { it.nameWithoutExtension.toLongOrNull() ?: 0 }

    /** Tries each left-over chunk once, then deletes it whatever came of it. */
    fun retryLeftovers(id: String) {
        for (file in leftovers(id)) process(id, file, keepOnFailure = false)
        folder(id).delete()
    }

    /** A recording Android stopped (the Task Manager ends the whole app): its left-over chunks are tried once more, the meeting
     * file is made from the lines on disk, and no audio is left behind. [live] is the recording in progress now, which is left alone, as is an import
     * under way. */
    fun recover(live: () -> String?) {
        // An imported file being transcribed now is as live as a recording.
        val busy = { id: String -> id == live() || MeetingImports.owns(id) }
        store.list().filter { !it.finished && !busy(it.id) }.forEach { retryLeftovers(it.id) }
        store.recover(busy)
        chunks.listFiles().orEmpty().filter { !busy(it.name) }.forEach { it.deleteRecursively() }
    }

    private companion object {
        // Names a decode to the model so it can be stopped; dictation counts from 1, meetings from far above it.
        val jobs = AtomicLong(1L shl 40)
        fun nextJob() = jobs.incrementAndGet()
    }
}
