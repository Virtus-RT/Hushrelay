package ai.virtus.hushrelay.meeting

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Meeting files' Replace and Undo (docs/specs/hushrelay-meeting.md, "Arrival" and "Undo"), the summary offered for one added
 * without a summary, and an import Android stopped part way. */
class MeetingFileUndoTest {
    @get:Rule val folder = TemporaryFolder()

    private val start = MeetingStart(1_700_000_000_000, 0, "UTC")
    private fun line(at: Long, text: String) = MeetingSegment(at, at + 2_000, "room", text, text)
    private val english = listOf(line(0, "So the plan is that we ship the keyboard first and then the widget."),
        line(3_000, "I think that is fine for the launch, and we can do the rest in the next week."))
    private fun file(id: String = "m-1", title: String = "Roadmap", summary: MeetingSummary? = MeetingSummary("Launch moved.")) =
        MeetingFile(id = id, start = start, durationMs = 60_000, title = title, segments = english,
            summarizer = MeetingSummarizer(if (summary != null) "appleFoundationModels" else "none"), summary = summary)

    private fun store() = MeetingStore(folder.newFolder("meetings"))
    private val held get() = File(folder.root, "meetings-replaced")

    @Test fun undoAfterAddDeletesTheAddedMeeting() {
        val store = store()
        assertEquals(MeetingAdded.Added, store.add(file(), "Imported meeting", "1.0"))
        val undo = store.currentUndo()!!
        assertEquals(MeetingUndo("m-1", false, "Roadmap", 2, "appleFoundationModels", undo.hash), undo)
        // It lasts across a restart: a new store over the same folder still offers it.
        assertEquals(undo, MeetingStore(File(folder.root, "meetings")).currentUndo())
        assertEquals(undo, store.undo())
        assertNull(store.state("m-1"))
        assertNull(store.currentUndo())
        assertNull(store.undo())
    }

    @Test fun replaceIsOnlyByChoiceAndUndoPutsTheEarlierMeetingBack() {
        val store = store()
        store.add(file(title = "First"), "Imported meeting", "1.0")
        // The same file again keeps yours unless the person chooses Replace, and that leaves the first add's undo as it was.
        val firstUndo = store.currentUndo()
        assertEquals(MeetingAdded.KeptMine, store.add(file(title = "Second"), "Imported meeting", "1.0"))
        assertEquals(firstUndo, store.currentUndo())
        assertEquals("First", store.state("m-1")!!.title)

        assertEquals(MeetingAdded.Replaced, store.add(file(title = "Second"), "Imported meeting", "1.0", replace = true))
        assertEquals("Second", store.state("m-1")!!.title)
        assertTrue("the earlier meeting is set aside, not deleted", File(held, "m-1").isDirectory)
        assertTrue(store.currentUndo()!!.previous)

        store.undo()
        assertEquals("First", store.state("m-1")!!.title)
        assertEquals("First", store.load("m-1")!!.title)
        assertFalse(File(held, "m-1").exists())
    }

    @Test fun aRecordedMeetingIsNeverReplaced() {
        val store = store()
        store.create(MeetingState("m-1", start, "Recorded", "en", MeetingDevice(), "1.0", finished = true))
        assertEquals(MeetingAdded.KeptRecorded, store.add(file(), "Imported meeting", "1.0", replace = true))
        assertEquals("Recorded", store.state("m-1")!!.title)
        assertNull(store.currentUndo())
    }

    @Test fun aChangeToTheAddedMeetingOrAnotherFileEndsTheUndo() {
        val store = store()
        store.add(file(title = "First"), "Imported meeting", "1.0")
        store.add(file(title = "Second"), "Imported meeting", "1.0", replace = true)
        // A summary written since changes the meeting: the undo ends, and the meeting a Replace set aside goes with it.
        store.saveSummary("m-1", MeetingSummary("New summary."), MeetingSummarizer("geminiNano"), SummaryState.Done, null)
        assertNull(store.currentUndo())
        assertFalse(File(held, "m-1").exists())
        assertEquals("Second", store.state("m-1")!!.title)

        store.add(file(id = "m-2", title = "Third"), "Imported meeting", "1.0")
        store.add(file(id = "m-2", title = "Fourth"), "Imported meeting", "1.0", replace = true)
        store.add(file(id = "m-3"), "Imported meeting", "1.0")
        assertFalse("adding another file ended the last undo", File(held, "m-2").exists())
        assertEquals("m-3", store.currentUndo()!!.id)
        assertEquals("Fourth", store.state("m-2")!!.title)
    }

    private val record get() = File(folder.root, "meetings-undo.json")
    private fun restarted() = MeetingStore(File(folder.root, "meetings"))

    @Test fun anUndoTheProcessDiedInsideStillPutsTheEarlierMeetingBack() {
        val store = store()
        store.add(file(title = "First"), "Imported meeting", "1.0")
        store.add(file(title = "Second"), "Imported meeting", "1.0", replace = true)
        // Undo wrote its step and deleted the added meeting, then Android stopped Hushrelay before the earlier one was moved back.
        record.writeText(store.currentUndo()!!.copy(step = MeetingUndo.UNDOING).json())
        File(folder.root, "meetings/m-1").deleteRecursively()

        val next = restarted()
        assertNull(next.currentUndo())
        assertEquals("First", next.state("m-1")!!.title)
        assertEquals("First", next.load("m-1")!!.title)
        assertFalse(File(held, "m-1").exists())
        assertFalse(record.exists())
    }

    @Test fun aReplaceTheProcessDiedInsideKeepsTheEarlierMeeting() {
        val store = store()
        store.add(file(title = "First"), "Imported meeting", "1.0")
        // Replace wrote its step and set the earlier meeting aside, then stopped with the new one half written (no state yet).
        record.writeText(store.currentUndo()!!.copy(previous = true, hash = "", step = MeetingUndo.REPLACING).json())
        val listed = File(folder.root, "meetings/m-1")
        held.mkdirs()
        assertTrue(listed.renameTo(File(held, "m-1")))
        listed.mkdirs()
        File(listed, "meeting.hushrelaymeeting").writeText("{")

        val next = restarted()
        assertNull(next.currentUndo())
        assertEquals("First", next.state("m-1")!!.title)
        assertEquals("First", next.load("m-1")!!.title)
        assertFalse(File(held, "m-1").exists())
        // The same Replace then goes through, and its Undo works.
        assertEquals(MeetingAdded.Replaced, next.add(file(title = "Second"), "Imported meeting", "1.0", replace = true))
        next.undo()
        assertEquals("First", next.state("m-1")!!.title)
    }

    @Test fun whatIsSetAsideUnderNoUndoGoesAndAFinishedMeetingIsNotFinishedTwice() {
        val store = store()
        // An undo that ended as the process died: its record is gone, the meeting it set aside is not.
        File(held, "m-9").mkdirs()
        assertNull(store.currentUndo())
        assertFalse(File(held, "m-9").exists())

        store.create(MeetingState("imp-2", start, "call", "en", MeetingDevice(), "1.0", source = "content://files/call.m4a"))
        store.append("imp-2", line(1_000, "First part of the call."))
        val finished = store.finish("imp-2", 41_000, stopped = true)!!
        assertEquals(finished, store.finish("imp-2", 41_000, stopped = false, interrupted = true))
        assertEquals(1, store.load("imp-2")!!.segments.size)
    }

    private class Model(val status: ModelStatus) : SummaryModel {
        override suspend fun status() = status
        override suspend fun download() = Unit
        override suspend fun tokenLimit() = 4000
        override suspend fun countTokens(prompt: String) = prompt.length / 4
        override suspend fun generate(prompt: String, maxOutputTokens: Int) = "SUMMARY: ok."
    }

    @Test fun aFileWithoutASummaryIsOfferedOneOnlyWhereThePhoneCanWriteIt() = runBlocking {
        val store = store()
        store.add(file(summary = null), "Imported meeting", "1.0")
        store.add(file(id = "m-ko", summary = null).copy(segments = listOf(line(0, "안녕하세요 오늘 회의를 시작하겠습니다"))), "Imported meeting", "1.0")
        store.add(file(id = "m-de", summary = null).copy(segments = listOf(line(0, "Wir fangen mit der Tastatur an und dann kommt das Widget"))),
            "Imported meeting", "1.0")
        val offered = store.state("m-1")!!
        assertEquals(SummaryState.Pending, offered.summary)
        assertEquals(SummaryReason.OFFERED, offered.summaryReason)
        assertEquals("en", offered.language)
        assertEquals("ko", store.state("m-ko")!!.language)
        assertEquals("und", store.state("m-de")!!.language)

        // Never summarized by itself: the pass only keeps or withdraws the offer.
        MeetingSummaryRunner(store, Model(ModelStatus.Available)).runPending()
        assertEquals(SummaryReason.OFFERED, store.state("m-1")!!.summaryReason)
        assertNull(store.load("m-1")!!.summary)
        assertEquals(SummaryReason.TRANSCRIPT_ONLY, store.state("m-de")!!.summaryReason)
        assertEquals(SummaryState.Skipped, store.state("m-de")!!.summary)

        // A phone with no on-device model keeps the transcript only.
        MeetingSummaryRunner(store, Model(ModelStatus.Unavailable)).runPending()
        assertEquals(SummaryReason.TRANSCRIPT_ONLY, store.state("m-1")!!.summaryReason)
    }

    @Test fun anAcceptedOfferIsWrittenWhenThePersonAsks() = runBlocking {
        val store = store()
        store.add(file(summary = null), "Imported meeting", "1.0")
        val outcome = MeetingSummaryRunner(store, Model(ModelStatus.Available)).run("m-1", download = false)
        assertTrue(outcome is SummaryOutcome.Done)
        assertEquals(SummaryState.Done, store.state("m-1")!!.summary)
    }

    @Test fun anImportThatCantBePickedUpIsFinishedAndSaysSo() {
        val store = store()
        store.create(MeetingState("imp-1", start, "call", "en", MeetingDevice(), "1.0", source = "content://files/call.m4a", durationMs = 41_000))
        store.append("imp-1", line(1_000, "First part of the call."))
        val recovered = store.recover { false }.single()
        assertTrue(recovered.finished && recovered.interrupted)
        assertNull(recovered.source)
        assertEquals(41_000, recovered.durationMs)
        assertEquals(recovered, MeetingState.parse(recovered.json()))
        // A recording Android stopped is not an import.
        store.create(MeetingState("rec-1", start, "rec", "en", MeetingDevice(), "1.0"))
        assertFalse(store.recover { false }.single().interrupted)
    }

    @Test fun aPickedUpImportSkipsWhatWasReadAndKeepsItsPlace() {
        // Sought to the sync point 250 ms before where it stopped: those 4,000 samples are dropped, in whatever blocks they come.
        val skip = StartSkip(fromUs = 40_000_000, firstUs = 39_750_000)
        assertEquals(0, skip.take(ShortArray(3_000)).size)
        assertArrayEquals(ShortArray(500) { 7 }, skip.take(ShortArray(1_500) { if (it < 1_000) 0 else 7 }))
        assertEquals(800, skip.take(ShortArray(800)).size)
        assertEquals(10, StartSkip(0, 0).take(ShortArray(10)).size)

        val starts = ArrayList<Long>()
        val chunker = ImportChunker(startMs = 40_000) { _, _, at -> starts += at }
        val tone = ShortArray(16_000) { if (it % 2 == 0) 3_000 else -3_000 }
        repeat(45) { chunker.push(tone, tone.size) }
        chunker.finish()
        assertEquals(listOf(40_000L, 80_000L), starts)
        assertEquals(85_000L, chunker.durationMs)
    }
}
