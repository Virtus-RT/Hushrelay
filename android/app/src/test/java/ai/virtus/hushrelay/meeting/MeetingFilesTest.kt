package ai.virtus.hushrelay.meeting

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin

/** Meetings' Labs: export formats, search, the audio import's pure parts, and adding a meeting file. */
class MeetingFilesTest {
    @get:Rule val folder = TemporaryFolder()

    private val meeting = MeetingFile(
        id = "m-1", start = MeetingStart(1_700_000_000_000, 0, "UTC"), durationMs = 3_723_000, title = "Roadmap",
        speakers = listOf(MeetingSpeaker("s1", "Ana")),
        segments = listOf(
            MeetingSegment(1_500, 4_250, "room", "um so the launch --> is friday", "So the launch --> is Friday.", "s1"),
            MeetingSegment(3_661_000, 3_662_345, "room", "ok <great> & done", ""),
            MeetingSegment(3_700_000, 3_701_000, "room", "   ", "   "),
        ),
        summarizer = MeetingSummarizer("geminiNano"),
        summary = MeetingSummary("Launch moved.", listOf("Ship Friday"), listOf(MeetingNextStep("Write notes", "Ana"))),
    )

    // Share as renders through MeetingExport, whose bytes the shared fixtures hold (MeetingExportCasesTest).
    @Test fun shareAsOffersTextWithSpeakersOnlyWhenALineHasALabel() {
        assertEquals(MeetingExportFormat.entries, MeetingExport(meeting, cleaned = true).shareFormats)
        val unnamed = meeting.copy(speakers = emptyList(), segments = meeting.segments.map { it.copy(speaker = null) })
        assertFalse(MeetingExportFormat.TEXT_SPEAKERS in MeetingExport(unnamed, cleaned = true).shareFormats)
    }

    @Test fun shareAsUsesTheTranscriptAsShown() {
        assertEquals("So the launch --> is Friday.\n", MeetingExport(meeting, cleaned = true).render(MeetingExportFormat.TEXT))
        assertEquals("um so the launch --> is friday\nok <great> & done\n",
            MeetingExport(meeting, cleaned = false).render(MeetingExportFormat.TEXT))
        assertEquals("WEBVTT\n\n00:00:01.500 --> 00:00:04.250\n<v Ana>So the launch -&gt; is Friday.\n\n",
            MeetingExport(meeting, cleaned = true).render(MeetingExportFormat.VTT))
    }

    @Test fun searchNeedsEveryWordAnywhereIgnoringCaseAndAccents() {
        assertTrue(MeetingSearch.matches("", "Roadmap", null))
        assertTrue(MeetingSearch.matches("LAUNCH friday", "Roadmap", meeting))
        assertTrue(MeetingSearch.matches("notes ana", "Roadmap", meeting))
        assertTrue(MeetingSearch.matches("cafe", "Café chat", null))
        assertFalse(MeetingSearch.matches("launch budget", "Roadmap", meeting))
        assertFalse(MeetingSearch.matches("friday", "Roadmap", null))
    }

    @Test fun theResamplerMixesDownAndKeepsTheLength() {
        // One second of 48 kHz stereo: a tone on the left, silence on the right.
        val frames = 48_000
        val stereo = FloatArray(frames * 2) { if (it % 2 == 0) sin(2 * PI * 440 * (it / 2) / 48_000.0).toFloat() * .5f else 0f }
        val resampler = MonoResampler(48_000, 2)
        var out = 0
        var peak = 0
        // In uneven blocks, as a decoder hands them over.
        var at = 0
        for (block in generateSequence(1_000) { it + 337 }) {
            val n = minOf(block, frames - at)
            if (n <= 0) break
            val mono = resampler.push(stereo.copyOfRange(at * 2, (at + n) * 2), n)
            out += mono.size
            mono.forEach { peak = maxOf(peak, abs(it.toInt())) }
            at += n
        }
        assertTrue("16 kHz from one second: $out", out in 15_990..16_001)
        // Half the left channel's 0.5 amplitude once mixed with a silent right.
        assertTrue("peak $peak", peak in 7_800..8_400)
        assertEquals(0, MonoResampler(44_100, 1).push(FloatArray(0), 0).size)
    }

    @Test fun theChunkerCutsLikeTheRecorderAndKeepsEverySample() {
        val starts = ArrayList<Long>()
        var samples = 0
        val chunker = ImportChunker { _, count, startMs -> starts += startMs; samples += count }
        val tone = ShortArray(16_000) { if (it % 2 == 0) 3_000 else -3_000 }
        // 95 s of speech in 1 s blocks: cut at 40 s and 80 s, and the rest when it ends.
        repeat(95) { chunker.push(tone, tone.size) }
        chunker.push(tone, 123)
        chunker.finish()
        assertEquals(listOf(0L, 40_000L, 80_000L), starts)
        assertEquals(95 * 16_000 + 123, samples)
        assertEquals(95_007L, chunker.durationMs)
    }

    @Test fun aMeetingFileIsAddedOnceAndNeverOverARecordedOne() {
        val store = MeetingStore(folder.newFolder("meetings"))
        assertEquals(MeetingAdded.Added, store.add(meeting, "Imported meeting", "1.0"))
        val added = store.state("m-1")!!
        assertTrue(added.imported && added.finished)
        assertEquals(SummaryState.Done, added.summary)
        assertEquals(store.load("m-1")!!.segments.size, added.lines)
        assertEquals("Launch moved.", store.load("m-1")?.summary?.text)
        assertEquals(MeetingAdded.KeptMine, store.add(meeting, "Imported meeting", "1.0"))

        store.create(MeetingState("rec-1", meeting.start, "Here", "en", MeetingDevice(), "1.0", finished = true))
        assertEquals(MeetingAdded.KeptRecorded, store.add(meeting.copy(id = "rec-1"), "Imported meeting", "1.0"))
        assertFalse(store.state("rec-1")!!.imported)
        // The flag survives a round trip, and an old state file without it reads as recorded.
        assertEquals(added, MeetingState.parse(added.json()))
        assertFalse(MeetingState.parse("{\"id\": \"x\", \"startUtcMs\": 1}")!!.imported)
    }

    @Test fun aSummaryWrittenHereDropsTheTemplateNameTheFileCameWithAndKeepsItsTagsAndBookmarks() {
        val store = MeetingStore(folder.newFolder("meetings"))
        val templated = meeting.copy(tags = listOf("Acme"), moments = listOf(MeetingMoment(2_000, "bookmark", "Pricing")), templateName = "Stand-up")
        assertEquals(MeetingAdded.Added, store.add(templated, "Imported meeting", "1.0"))
        assertEquals("Stand-up", store.load("m-1")?.templateName)
        store.saveSummary("m-1", MeetingSummary("Written here."), MeetingSummarizer("geminiNano"), SummaryState.Done, null)
        val after = store.load("m-1")!!
        assertEquals("Written here.", after.summary?.text)
        assertEquals(null, after.templateName)
        assertEquals(listOf("Acme"), after.tags)
        assertEquals(listOf(MeetingMoment(2_000, "bookmark", "Pricing")), after.moments)
    }

    @Test fun aMeetingFileIsReadNoFurtherThanTheLimit() {
        val bytes = ByteArray(300_000) { it.toByte() }
        assertArrayEquals(bytes, MeetingFileBytes.read(ByteArrayInputStream(bytes)))
        assertEquals(1_001, MeetingFileBytes.read(ByteArrayInputStream(bytes), limit = 1_001).size)
    }
}
