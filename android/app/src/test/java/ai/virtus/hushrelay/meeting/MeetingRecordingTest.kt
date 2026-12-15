package ai.virtus.hushrelay.meeting

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** The recorder's pure parts: where a chunk is cut, when the phone has muted the microphone, what one chunk comes to, and what a
 * recording leaves on disk when Android stops it. */
class MeetingRecordingTest {
    @get:Rule val folder = TemporaryFolder()

    private val rate = 16_000
    private fun tone(n: Int, level: Short = 3000) = ShortArray(n) { if (it % 2 == 0) level else (-level).toShort() }
    private fun quiet(n: Int) = ShortArray(n)

    @Test fun aChunkIsCutAtAPauseAfterTheMinimumAndAtTheMaximumWhateverIsSaid() {
        val cutter = ChunkCutter(rate)
        val block = rate / 25
        // Speech all the way: no cut before the maximum.
        var cuts = 0
        var seconds = 0.0
        while (seconds < 39.9) { if (cutter.block(tone(block), block)) cuts++; seconds += .04 }
        assertEquals(0, cuts)
        while (seconds < 40.1) { if (cutter.block(tone(block), block)) cuts++; seconds += .04 }
        assertEquals("cut at 40 s", 1, cuts)

        // A pause before the minimum is not a cut; one after it is, after 400 ms of it.
        val next = ChunkCutter(rate)
        var cutAt = -1.0
        var t = 0.0
        while (t < 30 && cutAt < 0) {
            val silent = t in 10.0..12.0 || t >= 26.0
            if (next.block(if (silent) quiet(block) else tone(block), block)) cutAt = t
            t += .04
        }
        assertTrue("cut after the 400 ms pause that follows 25 s, was $cutAt", cutAt in 26.35..26.5)
    }

    @Test fun theMicrophoneIsMutedAfterASecondOfExactZeros() {
        val watch = MuteWatch(rate)
        assertFalse(watch.block(tone(rate / 2), rate / 2))
        assertFalse(watch.block(quiet(rate / 2), rate / 2))
        assertTrue(watch.block(quiet(rate / 2), rate / 2))
        assertFalse("one live sample ends it", watch.block(tone(10), 10))
    }

    private fun speech(seconds: Int): ShortArray = ShortArray(rate * seconds).also { audio ->
        // One second of quiet, two of speech, then quiet to the end.
        for (i in rate until minOf(audio.size, rate * 3)) audio[i] = if (i % 2 == 0) 4000 else -4000
    }

    @Test fun aChunkKeepsTheLineAsHeardAndCleanedFromWhereTheSpeechIs() {
        val pcm = speech(6)
        var heardSamples = 0
        val outcome = transcribeChunk(pcm, pcm.size, 60_000, rate, decode = { _, n -> heardSamples = n; "So um let's start." }, clean = { it.replace("um ", "") })
        outcome as ChunkOutcome.Heard
        assertEquals("So um let's start.", outcome.segment.text)
        assertEquals("So let's start.", outcome.segment.cleaned)
        assertEquals("room", outcome.segment.source)
        // Speech from 1 s to 3 s, with 0.3 s before it and 0.5 s after it for the model.
        assertEquals(60_700L, outcome.segment.startMs)
        assertEquals(63_500L, outcome.segment.endMs)
        assertEquals(rate * 2800 / 1000, heardSamples)
    }

    @Test fun aChunkOfQuietNeverReachesTheModel() {
        var ran = false
        val outcome = transcribeChunk(quiet(rate * 5), rate * 5, 0, rate, decode = { _, _ -> ran = true; "you" }, clean = { it })
        assertEquals(ChunkOutcome.Silent, outcome)
        assertFalse(ran)
    }

    @Test fun aSoundTagOrNothingIsNoWordsAndAFailedModelIsFailed() {
        val pcm = speech(4)
        assertEquals(ChunkOutcome.NoWords, transcribeChunk(pcm, pcm.size, 0, rate, decode = { _, _ -> "[BLANK_AUDIO]" }, clean = { it }))
        assertEquals(ChunkOutcome.NoWords, transcribeChunk(pcm, pcm.size, 0, rate, decode = { _, _ -> " ... " }, clean = { it }))
        assertEquals(ChunkOutcome.Failed, transcribeChunk(pcm, pcm.size, 0, rate, decode = { _, _ -> null }, clean = { it }))
        assertTrue(nonSpeech("(music)"))
        assertFalse(nonSpeech("(Dana) said hi (twice)"))
    }

    private fun state(id: String = "9b2d7c44-51f0-4a36-b8c1-0e6a3d7f2a90") = MeetingState(id, MeetingStart(1790090000000, 7200, "Europe/Stockholm"),
        "Meeting", "en", MeetingDevice("android", "Pixel 9", "Android 16"), "0.2.3")

    private fun segment(start: Long, text: String, cleaned: String = text) = MeetingSegment(start, start + 900, "room", text, cleaned)

    @Test fun everyLineIsOnDiskAsSoonAsItIsHeardSoAStoppedAppKeepsIt() {
        val store = MeetingStore(folder.newFolder("meetings"))
        val s = state()
        store.create(s)
        store.append(s.id, segment(0, "Eh, vi ses på måndag då.", "Vi ses på måndag då."))
        store.append(s.id, segment(1000, "Det blir bra."))
        // The process is stopped here: a new store over the same folder reads what was written.
        val again = MeetingStore(File(folder.root, "meetings"))
        assertEquals(listOf("Eh, vi ses på måndag då.", "Det blir bra."), again.segments(s.id).map { it.text })
        assertEquals(listOf("Vi ses på måndag då.", "Det blir bra."), again.segments(s.id).map { it.cleaned })
        assertEquals("not finished: the file is not made yet", null, again.load(s.id))

        val recovered = again.recover { false }
        assertEquals(1, recovered.size)
        val done = recovered.single()
        assertTrue(done.finished)
        assertFalse("Android stopped it, the person did not", done.stopped)
        assertEquals(2, done.lines)
        assertEquals(1900L, done.durationMs)
        assertEquals(listOf("Eh, vi ses på måndag då.", "Det blir bra."), again.load(s.id)!!.segments.map { it.text })
        assertFalse("the lines file goes once the meeting file is made", File(folder.root, "meetings/${s.id}/segments.ndjson").exists())
    }

    @Test fun aHalfWrittenLastLineIsDroppedAndTheRestKept() {
        val store = MeetingStore(folder.newFolder("meetings"))
        val s = state()
        store.create(s)
        store.append(s.id, segment(0, "First line."))
        File(folder.root, "meetings/${s.id}/segments.ndjson").appendText("{\"startMs\": 1000, \"endMs\": 19")
        assertEquals(listOf("First line."), store.segments(s.id).map { it.text })
    }

    @Test fun theRecordingInProgressIsLeftAloneByRecovery() {
        val store = MeetingStore(folder.newFolder("meetings"))
        val s = state()
        store.create(s)
        assertEquals(emptyList<MeetingState>(), store.recover { it == s.id })
        assertFalse(store.state(s.id)!!.finished)
    }

    @Test fun aMeetingWithNothingHeardHasNothingToSummarize() {
        val store = MeetingStore(folder.newFolder("meetings"))
        val s = state()
        store.create(s)
        val done = store.finish(s.id, 5000, stopped = true)!!
        assertEquals(SummaryState.Skipped, done.summary)
        assertEquals(SummaryReason.TOO_SHORT, done.summaryReason)
    }

    @Test fun anExportIsTheSharedFileNamedFromTheUtcStartAndHoldsRawAndCleaned() {
        val store = MeetingStore(folder.newFolder("meetings"))
        val s = state()
        store.create(s)
        store.append(s.id, segment(0, "Uh, hello there.", "Hello there."))
        store.finish(s.id, 4000, stopped = true)
        val (file, written) = store.export(s.id, folder.newFolder("out"))!!
        assertEquals("hushrelay-meeting-20260922-1513.hushrelaymeeting", file.name)
        assertEquals(emptyList<MeetingSkip>(), written.notExported)
        val read = MeetingReader.read(file.readBytes()) as MeetingRead.Read
        assertEquals(emptyList<MeetingSkip>(), read.skipped)
        assertEquals("Uh, hello there.", read.meeting.segments.single().text)
        assertEquals("Hello there.", read.meeting.segments.single().cleaned)
        assertEquals("rules", read.meeting.cleanup.method)
        assertEquals("none", read.meeting.summarizer.engine)
        assertNull(read.meeting.summary)
    }

    @Test fun anIdIsNeverAPath() {
        val store = MeetingStore(folder.newFolder("meetings"))
        assertNull("reading one finds nothing", store.state("../etc"))
        val failure = runCatching { store.create(state("../etc")) }.exceptionOrNull()
        assertTrue("making one is refused: $failure", failure is IllegalArgumentException)
        assertFalse(File(folder.root, "etc").exists())
    }
}
