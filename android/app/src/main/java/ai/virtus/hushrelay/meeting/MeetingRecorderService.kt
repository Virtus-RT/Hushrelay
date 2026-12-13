package ai.virtus.hushrelay.meeting

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import android.util.Log
import ai.virtus.hushrelay.BuildConfig
import ai.virtus.hushrelay.R
import java.io.File
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlinx.coroutines.flow.update

/** Records a meeting with the phone's microphone, as a `microphone` foreground service the person started from the Meetings
 * screen with Record, in front of them. Android hears only this phone's microphone: the room, a speakerphone, never the other
 * side of a call by itself. It cuts the audio into chunks, writes each chunk's text to disk as soon as it is transcribed (so
 * a stop from Android's Task Manager, which ends the whole app, keeps everything up to the last chunk), and keeps no audio.
 *
 * The model that summarizes a meeting is **not** run here: AICore answers only the app in front, and this service is in
 * the background by design. The summary is made when the person opens Hushrelay again ([MeetingSummaryRunner]). */
class MeetingRecorderService : Service() {
    private val recording get() = MeetingRecording.state
    @Volatile private var stopRequested = false
    @Volatile private var noteOnStop: String? = null
    private var worker: Thread? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> begin()
            ACTION_STOP -> { stopRequested = true; if (worker == null) stopSelf(startId) }
            // A restart by the system, or no action: a recording never starts by itself.
            else -> stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopRequested = true
        super.onDestroy()
    }

    private fun begin() {
        // One recording at a time: a second Record only shows the one running again.
        if (worker != null || recording.value.active) return startInForeground(recording.value.startedAt)
        // The microphone type needs the permission before startForeground (Android 14), so it is checked first. The Meetings
        // screen asks for it before it starts this service, so this is only a guard.
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) return refuse(MeetingRecording.Note.NO_MIC)
        // The system gives a service started this way a few seconds to call startForeground.
        startInForeground(0L)
        if (filesDir.usableSpace < MIN_FREE_BYTES) return refuse(MeetingRecording.Note.NO_SPACE)
        stopRequested = false; noteOnStop = null; durationMs = 0
        val store = MeetingStore(File(filesDir, "meetings"))
        val transcriber = MeetingTranscriber(this, store, File(cacheDir, "meeting-chunks"))
        val now = System.currentTimeMillis()
        val zone = TimeZone.getDefault()
        val id = UUID.randomUUID().toString()
        val state = MeetingState(id, MeetingStart(now, zone.getOffset(now) / 1000, zone.id.takeIf(MeetingFormat::validZone)),
            getString(R.string.meeting_default_title, java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.MEDIUM, java.text.DateFormat.SHORT).format(now)),
            transcriber.language(), MeetingDevice("android", Build.MODEL, "Android ${Build.VERSION.RELEASE}"), BuildConfig.VERSION_NAME)
        // The recording is announced before its folder exists, so a recovery pass never takes it for one Android stopped.
        val startedAt = SystemClock.elapsedRealtime()
        recording.value = MeetingRecording.State(id = id, startedAt = startedAt)
        store.create(state)
        startInForeground(startedAt)
        worker = thread(name = "hushrelay-meeting", isDaemon = false) {
            try {
                record(store, transcriber, id)
            } catch (e: Exception) {
                if (Log.isLoggable(TAG, Log.DEBUG)) Log.d(TAG, "recording ended: ${e.javaClass.simpleName}")
                if (noteOnStop == null) noteOnStop = MeetingRecording.Note.UNAVAILABLE
            } finally {
                recording.update { it.copy(finishing = true) }
                finish(store, transcriber, id)
                recording.value = MeetingRecording.State(note = noteOnStop)
                worker = null
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
    }

    private fun refuse(note: String) {
        recording.value = MeetingRecording.State(note = note)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    @SuppressLint("MissingPermission")
    private fun record(store: MeetingStore, transcriber: MeetingTranscriber, id: String) {
        val rate = RATE
        val block = rate / 25
        val minBuffer = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        check(minBuffer > 0)
        val audio = AudioRecord.Builder()
            .setAudioSource(MediaRecorder.AudioSource.MIC)
            .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            // Ten seconds, so a model busy on an earlier chunk never makes the reader drop audio.
            .setBufferSizeInBytes(maxOf(minBuffer, rate * 2 * 10)).build()
        val transcribing = Executors.newSingleThreadExecutor { Thread(it, "hushrelay-meeting-transcribe") }
        executor = transcribing
        try {
            check(audio.state == AudioRecord.STATE_INITIALIZED)
            audio.startRecording()
            check(audio.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            val chunk = ShortArray(rate * ChunkCutter.MAX_MS / 1000)
            val one = ShortArray(block)
            val cutter = ChunkCutter(rate)
            val mute = MuteWatch(rate)
            var inChunk = 0
            var total = 0L
            var chunkStartMs = 0L
            var muted = false
            fun flush() {
                if (inChunk < rate / 4) { inChunk = 0; return }
                val startMs = chunkStartMs
                val file = transcriber.keep(id, startMs, chunk, inChunk)
                chunkStartMs = total * 1000 / rate
                val lengthMs = inChunk * 1000L / rate
                inChunk = 0
                store.update(id) { it.copy(durationMs = maxOf(it.durationMs, startMs + lengthMs)) }
                transcribing.execute {
                    transcriber.process(id, file, keepOnFailure = true)
                    recording.update { it.copy(lines = store.state(id)?.lines ?: 0) }
                }
            }
            while (!stopRequested) {
                val n = audio.read(one, 0, block, AudioRecord.READ_BLOCKING)
                if (n < 0) error("AudioRecord read error: $n")
                if (n == 0) continue
                System.arraycopy(one, 0, chunk, inChunk, n)
                inChunk += n
                total += n
                // The phone muting the microphone (a call, Android's microphone switch) reads as exact zeros.
                val zero = mute.block(one, n)
                if (zero != muted) {
                    muted = zero
                    recording.update { it.copy(note = if (muted) MeetingRecording.Note.MUTED else null) }
                }
                if (cutter.block(one, n) || inChunk + block > chunk.size) flush()
                if (total * 1000 / rate >= MAX_RECORDING_MS) { noteOnStop = MeetingRecording.Note.STOPPED_LONG; break }
            }
            flush()
            durationMs = total * 1000 / rate
        } finally {
            runCatching { audio.stop() }
            audio.release()
        }
    }

    @Volatile private var executor: java.util.concurrent.ExecutorService? = null
    @Volatile private var durationMs = 0L

    /** Waits for the chunks being transcribed, tries any that failed once more, and writes the meeting file. */
    private fun finish(store: MeetingStore, transcriber: MeetingTranscriber, id: String) {
        executor?.shutdown()
        executor?.awaitTermination(FINISH_WAIT_MINUTES, TimeUnit.MINUTES)
        transcriber.retryLeftovers(id)
        store.finish(id, maxOf(durationMs, store.state(id)?.durationMs ?: 0), stopped = true)
    }

    private fun startInForeground(startedAt: Long) {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, getString(R.string.meeting_channel), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MeetingsActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(this, 1, Intent(this, MeetingRecorderService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.hushrelay_mark)
            .setContentTitle(getString(R.string.meeting_notification_title))
            .setContentText(getString(R.string.meeting_notification_text))
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true).setCategory(Notification.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .apply {
                if (startedAt != 0L) setUsesChronometer(true).setWhen(System.currentTimeMillis() - (SystemClock.elapsedRealtime() - startedAt))
            }
            .addAction(Notification.Action.Builder(null, getString(R.string.meeting_stop), stop).build())
            .build()
        startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
    }

    companion object {
        const val ACTION_START = "ai.virtus.hushrelay.meeting.START"
        const val ACTION_STOP = "ai.virtus.hushrelay.meeting.STOP"
        private const val CHANNEL = "meeting-recording"
        private const val NOTIFICATION = 7
        private const val TAG = "HushrelayMeeting"
        private const val RATE = 16_000
        private const val MIN_FREE_BYTES = 100L * 1024 * 1024
        /** A recording ends here on its own, well inside the file's 48 hours and 10,000 lines. */
        private const val MAX_RECORDING_MS = 12L * 60 * 60 * 1000
        private const val FINISH_WAIT_MINUTES = 10L

        /** Starts a recording. Only from a visible Hushrelay screen: Android refuses a microphone service started from the background. */
        fun start(context: Context) {
            context.startForegroundService(Intent(context, MeetingRecorderService::class.java).setAction(ACTION_START))
        }

        fun stop(context: Context) {
            context.startService(Intent(context, MeetingRecorderService::class.java).setAction(ACTION_STOP))
        }
    }
}
