package ai.virtus.hushrelay.meeting

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** The summary: how the model's answer is read, how a meeting too long for one call is summarized by map-reduce, what happens
 * when the model refuses (it answers only the app in front), and that no path ends in anything but the phone's own model. */
class OnDeviceSummaryTest {
    @get:Rule val folder = TemporaryFolder()

    /** A model of [limit] tokens that counts a token per four characters and answers from [answers]. */
    private class FakeModel(var status: ModelStatus = ModelStatus.Available, val limit: Int = 4000, val refuse: ModelProblem? = null,
                            val answers: (String) -> String = { _ -> "SUMMARY: ok." }) : SummaryModel {
        val prompts = ArrayList<String>()
        var downloads = 0
        override suspend fun status() = status
        override suspend fun download() { downloads++; status = ModelStatus.Available }
        override suspend fun tokenLimit() = limit
        override suspend fun countTokens(prompt: String): Int { refuse?.let { throw ModelException(it) }; return (prompt.length + 3) / 4 }
        override suspend fun generate(prompt: String, maxOutputTokens: Int): String {
            refuse?.let { throw ModelException(it) }
            prompts += prompt
            return answers(prompt)
        }
    }

    private fun segments(words: Int, per: Int = 20) = (0 until words / per).map {
        MeetingSegment(it * 1000L, it * 1000L + 900, "room", "raw $it", "Line number $it " + (1..per - 4).joinToString(" ") { w -> "word$w" })
    }

    @Test fun theAnswerIsReadIntoASummaryDecisionsAndNextStepsWithOwners() {
        val answer = """
            **SUMMARY:** The team agreed to ship the keyboard first. Maya writes the spec.
            DECISIONS:
            - Ship the keyboard first.
            - ship the keyboard first.
            NEXT STEPS:
            - Write the spec | Maya
            1. Book a design review
            - none
        """.trimIndent()
        val summary = SummaryPrompts.parse(answer, 5, false)!!
        assertEquals("The team agreed to ship the keyboard first. Maya writes the spec.", summary.text)
        assertEquals(listOf("Ship the keyboard first."), summary.decisions)
        assertEquals(listOf(MeetingNextStep("Write the spec", "Maya"), MeetingNextStep("Book a design review")), summary.nextSteps)
        assertEquals(5L, summary.generatedAtMs)
        assertEquals(false, summary.excerpted)
    }

    @Test fun anAnswerWithNothingInItIsNoSummary() {
        assertNull(SummaryPrompts.parse("", 0, false))
        assertNull(SummaryPrompts.parse("SUMMARY: ...\nDECISIONS:\n- none", 0, false))
        val none = SummaryPrompts.parse("SUMMARY: Nothing was decided.\nDECISIONS:\n- None.\nNEXT STEPS:\n- none", 0, false)!!
        assertEquals(emptyList<String>(), none.decisions)
        assertEquals(emptyList<MeetingNextStep>(), none.nextSteps)
    }

    @Test fun aShortMeetingIsSummarizedInOneCallWithTheCleanedText() = runBlocking {
        val model = FakeModel(answers = { "SUMMARY: A short talk.\nDECISIONS:\n- none\nNEXT STEPS:\n- none" })
        val outcome = OnDeviceSummarizer(model).summarize(segments(200), "en", download = false)
        assertTrue("$outcome", outcome is SummaryOutcome.Done)
        assertEquals(1, model.prompts.size)
        assertTrue(model.prompts.single().contains("Line number 0 word1"))
        assertFalse("the raw text is only the fallback", model.prompts.single().contains("raw 0"))
        assertEquals(false, (outcome as SummaryOutcome.Done).summary.excerpted)
    }

    @Test fun aLongMeetingIsSummarizedByMapReduceEachCallWithinTheModelsLimit() = runBlocking {
        val model = FakeModel(answers = { prompt ->
            if (prompt.startsWith("You take notes")) "- A point was made.\n- Something was decided."
            else "SUMMARY: A long meeting.\nDECISIONS:\n- Decided.\nNEXT STEPS:\n- Do it | Eva"
        })
        val outcome = OnDeviceSummarizer(model).summarize(segments(9000), "en", download = false)
        assertTrue("$outcome", outcome is SummaryOutcome.Done)
        val notes = model.prompts.count { it.startsWith("You take notes") }
        assertTrue("an hour of speech needs several parts, not $notes", notes >= 4)
        assertTrue(model.prompts.last().startsWith("You summarize a meeting"))
        assertTrue("every prompt fits the 4,000 tokens with room for its answer", model.prompts.all { (it.length + 3) / 4 + 350 <= 4000 })
        assertEquals(listOf(MeetingNextStep("Do it", "Eva")), (outcome as SummaryOutcome.Done).summary.nextSteps)
        assertEquals(false, outcome.summary.excerpted)
    }

    @Test fun theModelRefusingInTheBackgroundLeavesTheMeetingWaitingNotFailed() = runBlocking {
        val model = FakeModel(refuse = ModelProblem.BackgroundBlocked)
        assertEquals(SummaryOutcome.Later(SummaryReason.FOREGROUND), OnDeviceSummarizer(model).summarize(segments(200), "en", false))
        assertEquals(SummaryOutcome.Later(SummaryReason.BUSY), OnDeviceSummarizer(FakeModel(refuse = ModelProblem.Busy)).summarize(segments(200), "en", false))
        assertEquals(SummaryOutcome.Later(SummaryReason.QUOTA), OnDeviceSummarizer(FakeModel(refuse = ModelProblem.Quota)).summarize(segments(200), "en", false))
    }

    @Test fun aPhoneOrALanguageTheModelCannotServeKeepsTheTranscriptOnly() = runBlocking {
        assertEquals(SummaryOutcome.Skipped(SummaryReason.DEVICE), OnDeviceSummarizer(FakeModel(status = ModelStatus.Unavailable)).summarize(segments(200), "en", false))
        assertEquals(SummaryOutcome.Skipped(SummaryReason.DEVICE), OnDeviceSummarizer(FakeModel(refuse = ModelProblem.NotAvailable)).summarize(segments(200), "en", false))
        val spanish = FakeModel()
        assertEquals(SummaryOutcome.Skipped(SummaryReason.LANGUAGE), OnDeviceSummarizer(spanish).summarize(segments(200), "es", false))
        assertEquals("the model is not even asked", emptyList<String>(), spanish.prompts)
        assertEquals(SummaryOutcome.Skipped(SummaryReason.TOO_SHORT), OnDeviceSummarizer(FakeModel()).summarize(segments(10, 5), "en", false))
    }

    @Test fun theModelIsDownloadedOnlyWhenThePersonAsks() = runBlocking {
        val model = FakeModel(status = ModelStatus.Downloadable)
        assertEquals(SummaryOutcome.Later(SummaryReason.DOWNLOAD), OnDeviceSummarizer(model).summarize(segments(200), "en", download = false))
        assertEquals(0, model.downloads)
        assertTrue(OnDeviceSummarizer(model).summarize(segments(200), "en", download = true) is SummaryOutcome.Done)
        assertEquals(1, model.downloads)
        assertEquals(SummaryOutcome.Later(SummaryReason.DOWNLOAD), OnDeviceSummarizer(FakeModel(status = ModelStatus.Downloading)).summarize(segments(200), "en", true))
    }

    private fun store(vararg lines: String): Pair<MeetingStore, String> {
        val store = MeetingStore(File(folder.root, "meetings"))
        val id = "4f6c1e2a-8d3b-4c55-9a1e-2b7f0c9d1e11"
        store.create(MeetingState(id, MeetingStart(1790090000000, 0), "Meeting", "en", MeetingDevice("android", "Pixel 9", "Android 16"), "0.2.3"))
        lines.forEachIndexed { i, text -> store.append(id, MeetingSegment(i * 1000L, i * 1000L + 900, "room", text, text)) }
        store.finish(id, lines.size * 1000L, stopped = true)
        return store to id
    }

    private val talk = (1..8).map { "Line $it of a talk where Maya says the keyboard ships first and Eva sends the invite on Monday." }.toTypedArray()

    @Test fun aSummaryIsKeptInTheMeetingFileWithTheGeminiNanoEngine() = runBlocking {
        val (store, id) = store(*talk)
        val model = FakeModel(answers = { "SUMMARY: The keyboard ships first.\nDECISIONS:\n- Ship the keyboard first.\nNEXT STEPS:\n- Send the invite | Eva" })
        MeetingSummaryRunner(store, model, now = { 1790090100000 }).runPending()
        val state = store.state(id)!!
        assertEquals(SummaryState.Done, state.summary)
        val meeting = store.load(id)!!
        assertEquals("geminiNano", meeting.summarizer.engine)
        assertEquals("The keyboard ships first.", meeting.summary!!.text)
        assertEquals(listOf(MeetingNextStep("Send the invite", "Eva")), meeting.summary!!.nextSteps)
        assertEquals(1790090100000, meeting.summary!!.generatedAtMs)
        // And it is what an export carries.
        val export = store.export(id, folder.newFolder("out"))!!.second
        assertEquals("geminiNano", ((MeetingReader.read(export.bytes) as MeetingRead.Read).meeting.summarizer.engine))
    }

    @Test fun aRefusalStopsTheRunLeavesTheMeetingWaitingAndRetriesNothing() = runBlocking {
        val (store, id) = store(*talk)
        val model = FakeModel(refuse = ModelProblem.BackgroundBlocked)
        MeetingSummaryRunner(store, model).runPending()
        val state = store.state(id)!!
        assertEquals(SummaryState.Pending, state.summary)
        assertEquals(SummaryReason.FOREGROUND, state.summaryReason)
        assertNull(store.load(id)!!.summary)
        assertEquals("none", store.load(id)!!.summarizer.engine)
        assertEquals("no generate call was made", emptyList<String>(), model.prompts)
    }

    @Test fun aMeetingTheModelCannotServeIsSkippedForGood() = runBlocking {
        val (store, id) = store(*talk)
        val runner = MeetingSummaryRunner(store, FakeModel(status = ModelStatus.Unavailable))
        runner.runPending()
        assertEquals(SummaryState.Skipped, store.state(id)!!.summary)
        assertEquals(SummaryReason.DEVICE, store.state(id)!!.summaryReason)
        assertEquals("a skipped meeting is never tried again", null, runner.run(id, download = true))
    }

    @Test fun theFormattingOfALengthAndTheRecordersOwnTime() {
        assertEquals("0:09", MeetingFormatting.duration(9_400))
        assertEquals("1:05:09", MeetingFormatting.duration(3_909_000))
        assertTrue(MeetingFormatting.start(MeetingStart(1790090000000, 7200), java.util.Locale.US).contains("5:13"))
    }
}
