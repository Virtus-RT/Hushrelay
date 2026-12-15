package ai.virtus.hushrelay.meeting

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import ai.virtus.hushrelay.BuildConfig
import ai.virtus.hushrelay.R
import java.io.File
import java.nio.ByteOrder
import java.util.TimeZone
import java.util.UUID
import kotlin.concurrent.thread
import kotlin.math.floor
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update

/** Labs › Open and import in Meetings: audio and video files turned into meetings, one file at a time. Each file is read where
 * it is (never copied), its first audio track decoded and cut into the recorder's chunks in memory, and each chunk transcribed
 * by the same models dictation uses, which take one decode at a time, so dictation waits at most one chunk. No audio is
 * written anywhere.
 *
 * An import keeps read access to its file (a persisted grant) and its place in the meeting's state, and the files still waiting
 * are kept in a list, so when Android stops Hushrelay part way the next Meetings screen picks the import up where it was, and the
 * queue after it. A file that can't be read again is finished from what was read and says so. */
internal object MeetingImports {
    data class State(
        /** The meeting being imported now. */
        val id: String? = null,
        val name: String? = null,
        /** True when this import picks up a file Android stopped part way. */
        val resumed: Boolean = false,
        /** This file's place in the queue, from 1, and how many files the queue has held since it was last empty. */
        val index: Int = 0,
        val total: Int = 0,
        /** The names of files that held no audio Hushrelay could read, since the queue was last empty. */
        val failed: List<String> = emptyList(),
    )

    /** One file to read: a new one, or [resume] the meeting an earlier run left part way. */
    private class Job(val uri: Uri, val resume: String? = null)

    val state = MutableStateFlow(State())
    private val queue = ArrayDeque<Job>()
    private val owned = HashSet<String>()
    private var worker: Thread? = null

    fun enqueue(context: Context, uris: List<Uri>) {
        if (uris.isEmpty()) return
        val app = context.applicationContext
        // Read access that outlives this process, so a stopped import can pick up again; released once the file is read.
        for (uri in uris) runCatching { app.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        start(app, uris.map { Job(it) })
    }

    /** Picks up what an earlier run left (the import Android stopped, then the files after it), before the recovery pass, which
     * leaves alone every meeting this owns. Only while the lab is on; otherwise recovery finishes them from what was read. */
    fun resume(context: Context, store: MeetingStore) {
        val app = context.applicationContext
        val left = store.list().filter { !it.finished && it.source != null }.map { Job(Uri.parse(it.source), it.id) }
        val waiting = runCatching { queueFile(app).readLines() }.getOrDefault(emptyList()).filter(String::isNotBlank).map { Job(Uri.parse(it)) }
        if (!MeetingLabs.imports(app)) {
            // Off: no file waits for a later run or stays readable, so turning the lab on again never starts an old queue.
            synchronized(this) { if (worker == null) forget(app, left + waiting) }
            return
        }
        start(app, left + waiting, fresh = true)
    }

    private fun forget(app: Context, jobs: List<Job>) {
        for (job in jobs) runCatching { app.contentResolver.releasePersistableUriPermission(job.uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        queueFile(app).delete()
    }

    /** Whether a meeting is this queue's: being imported, or waiting to be picked up again. */
    fun owns(id: String) = synchronized(this) { id in owned }

    private fun start(app: Context, jobs: List<Job>, fresh: Boolean = false) {
        if (jobs.isEmpty()) return
        synchronized(this) {
            if (worker != null && fresh) return
            if (worker == null) state.value = State()
            queue.addAll(jobs)
            jobs.mapNotNullTo(owned) { it.resume }
            save(app)
            state.update { it.copy(total = it.total + jobs.size) }
            if (worker != null) return
            worker = thread(name = "hushrelay-meeting-import") { drain(app) }
        }
    }

    private fun queueFile(app: Context) = File(app.filesDir, "meeting-import-queue.txt")

    /** The new files still waiting, one content address a line; a picked-up import is found from its meeting's state instead. */
    private fun save(app: Context) {
        runCatching { queueFile(app).writeText(queue.filter { it.resume == null }.joinToString("") { "${it.uri}\n" }) }
    }

    private fun drain(app: Context) {
        val store = MeetingStore(File(app.filesDir, "meetings"))
        val transcriber = MeetingTranscriber(app, store, File(app.cacheDir, "meeting-chunks"))
        while (true) {
            val job = synchronized(this) {
                queue.removeFirstOrNull()?.also { save(app) } ?: run {
                    worker = null
                    owned.clear()
                    state.update { it.copy(id = null, name = null, resumed = false) }
                    null
                }
            } ?: return
            // One finished since it was listed (its import ended as this pick-up began) has nothing left to read.
            val resumed = job.resume?.let(store::state)?.takeIf { !it.finished }
            val name = resumed?.title ?: displayName(app, job.uri)
            state.update { it.copy(name = name, index = it.index + 1, resumed = resumed != null) }
            val read = if (job.resume != null && resumed == null) true else importOne(app, store, transcriber, job.uri, name, resumed)
            if (!read) state.update { it.copy(failed = it.failed + name) }
            synchronized(this) { job.resume?.let(owned::remove) }
            runCatching { app.contentResolver.releasePersistableUriPermission(job.uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
    }

    private fun importOne(app: Context, store: MeetingStore, transcriber: MeetingTranscriber, uri: Uri, name: String,
                          resumed: MeetingState?): Boolean {
        val id = resumed?.id ?: UUID.randomUUID().toString()
        val fromMs = resumed?.durationMs ?: 0L
        synchronized(this) { owned += id }
        // Announced before its folder exists, so a recovery pass never takes it for a recording Android stopped.
        state.update { it.copy(id = id) }
        if (resumed == null) {
            val now = System.currentTimeMillis()
            val zone = TimeZone.getDefault()
            val title = name.substringBeforeLast('.').trim().ifEmpty { app.getString(R.string.meetings_imported_title) }
            store.create(MeetingState(id, MeetingStart(now, zone.getOffset(now) / 1000, zone.id.takeIf(MeetingFormat::validZone)), title,
                transcriber.language(), MeetingDevice("android", Build.MODEL, "Android ${Build.VERSION.RELEASE}"), BuildConfig.VERSION_NAME,
                source = uri.toString()))
        }
        val chunker = ImportChunker(startMs = fromMs) { pcm, count, startMs ->
            transcriber.process(id, startMs, pcm, count)
            // How far the file is read, kept after each chunk's line so a pick-up starts after it.
            store.update(id) { it.copy(durationMs = maxOf(it.durationMs, startMs + count * 1000L / 16_000)) }
        }
        val read = try {
            MediaAudio.decode(app, uri, fromMs * 1000, chunker::push)
        } catch (_: Exception) {
            null
        }
        chunker.finish()
        val readTo = maxOf(chunker.durationMs, store.state(id)?.durationMs ?: 0)
        if (read != true && store.segments(id).isEmpty() && resumed == null) { store.delete(id); return false }
        store.finish(id, readTo, stopped = read == true, interrupted = read != true)
        return read == true
    }

    private fun displayName(app: Context, uri: Uri): String = runCatching {
        app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
    }.getOrNull()?.takeIf(String::isNotBlank) ?: uri.lastPathSegment ?: "audio"
}

/** Reads a file's first audio track in place with Android's own decoders (MediaExtractor and MediaCodec; a video's sound is its
 * audio track) and hands it on as 16 kHz mono blocks. */
internal object MediaAudio {
    /** False when the file holds no audio track; throws when a decoder fails. From [fromUs] on, when it is above 0: the file is
     * sought to the sync point before it and what decodes ahead of it is dropped. */
    fun decode(context: Context, uri: Uri, fromUs: Long, sink: (ShortArray, Int) -> Unit): Boolean {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(context, uri, null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: return false
            extractor.selectTrack(track)
            if (fromUs > 0) extractor.seekTo(fromUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val format = extractor.getTrackFormat(track)
            val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            try {
                codec.configure(format, null, null, 0)
                codec.start()
                pump(extractor, codec, fromUs, sink)
            } finally {
                runCatching { codec.stop() }
                codec.release()
            }
            return true
        } finally {
            extractor.release()
        }
    }

    private fun pump(extractor: MediaExtractor, codec: MediaCodec, fromUs: Long, sink: (ShortArray, Int) -> Unit) {
        val info = MediaCodec.BufferInfo()
        var skip: StartSkip? = null
        var resampler: MonoResampler? = null
        var floats = false
        var inputDone = false
        while (true) {
            if (!inputDone) {
                val index = codec.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    val size = extractor.readSampleData(codec.getInputBuffer(index)!!, 0)
                    if (size < 0) {
                        codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val index = codec.dequeueOutputBuffer(info, TIMEOUT_US)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) resampler = null
            if (index < 0) continue
            if (resampler == null) {
                val out = codec.outputFormat
                floats = out.containsKey(MediaFormat.KEY_PCM_ENCODING) && out.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                resampler = MonoResampler(out.getInteger(MediaFormat.KEY_SAMPLE_RATE), out.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
            }
            val buffer = codec.getOutputBuffer(index)!!.order(ByteOrder.nativeOrder())
            buffer.position(info.offset).limit(info.offset + info.size)
            val samples = if (floats) {
                FloatArray(info.size / 4).also { buffer.asFloatBuffer().get(it) }
            } else {
                val shorts = ShortArray(info.size / 2).also { buffer.asShortBuffer().get(it) }
                FloatArray(shorts.size) { shorts[it] / 32768f }
            }
            codec.releaseOutputBuffer(index, false)
            val from = skip ?: StartSkip(fromUs, info.presentationTimeUs).also { skip = it }
            val mono = from.take(resampler.push(samples, samples.size / resampler.channels))
            if (mono.isNotEmpty()) sink(mono, mono.size)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    }

    private const val TIMEOUT_US = 10_000L
}

/** Mixes interleaved float frames down to one channel and resamples them to [rate] by linear interpolation, carrying its place
 * from one block to the next. Pure. */
internal class MonoResampler(sourceRate: Int, val channels: Int, rate: Int = 16_000) {
    private val step = sourceRate.toDouble() / rate
    /** The next output's place, in source frames from the next block's first frame; -1..0 reaches back to [last]. */
    private var position = 0.0
    private var last = 0f

    fun push(pcm: FloatArray, frames: Int): ShortArray {
        if (frames <= 0 || channels <= 0) return ShortArray(0)
        val mono = FloatArray(frames) { frame ->
            var sum = 0f
            for (c in 0 until channels) sum += pcm[frame * channels + c]
            sum / channels
        }
        val out = ShortArray(((frames - position) / step).toInt() + 2)
        var n = 0
        while (position <= frames - 1) {
            val i = floor(position).toInt()
            val fraction = (position - i).toFloat()
            val a = if (i < 0) last else mono[i]
            val b = if (i + 1 < frames) mono[i + 1] else a
            val value = (a + (b - a) * fraction).coerceIn(-1f, 1f)
            out[n++] = (value * 32767f).toInt().toShort()
            position += step
        }
        position -= frames
        last = mono[frames - 1]
        return out.copyOf(n)
    }
}

/** Cuts 16 kHz audio into the recorder's chunks ([ChunkCutter]) and hands each to [emit] with where it starts in the meeting. The
 * chunk's buffer is reused, so [emit] reads it before it returns. Pure. */
internal class ImportChunker(private val rate: Int = 16_000, startMs: Long = 0, private val emit: (ShortArray, Int, Long) -> Unit) {
    private val cutter = ChunkCutter(rate)
    private val block = rate / 25
    private val chunk = ShortArray(rate * ChunkCutter.MAX_MS / 1000)
    private val pending = ShortArray(block)
    private var pendingCount = 0
    private var filled = 0
    private val startSamples = startMs * rate / 1000
    private var chunkStart = startSamples
    private var total = 0L

    /** Where the audio handed in so far ends, in the meeting. */
    val durationMs get() = (startSamples + total) * 1000 / rate

    fun push(pcm: ShortArray, count: Int) {
        for (i in 0 until count) {
            pending[pendingCount++] = pcm[i]
            if (pendingCount == block) { take(pending, block, cutter.block(pending, block)); pendingCount = 0 }
        }
    }

    fun finish() {
        if (pendingCount > 0) take(pending, pendingCount, false)
        pendingCount = 0
        flush()
    }

    private fun take(samples: ShortArray, count: Int, ends: Boolean) {
        System.arraycopy(samples, 0, chunk, filled, count)
        filled += count
        total += count
        if (ends || filled == chunk.size) flush()
    }

    private fun flush() {
        if (filled > 0) emit(chunk, filled, chunkStart * 1000 / rate)
        chunkStart += filled
        filled = 0
    }
}

/** Drops the 16 kHz audio a decoder hands back ahead of [fromUs] after a seek to the sync point before it, whose first buffer
 * starts at [firstUs]. Pure. */
internal class StartSkip(fromUs: Long, firstUs: Long, rate: Int = 16_000) {
    private var left = maxOf(0L, fromUs - firstUs) * rate / 1_000_000

    fun take(samples: ShortArray): ShortArray {
        if (left <= 0) return samples
        val dropped = minOf(left, samples.size.toLong()).toInt()
        left -= dropped
        return samples.copyOfRange(dropped, samples.size)
    }
}
