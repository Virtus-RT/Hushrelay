package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.Json
import ai.virtus.hushrelay.words.SchemaCheck
import ai.virtus.hushrelay.words.StrictJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** The Hushrelay meeting file's shared cases (tests/fixtures/hushrelay-meeting, copied under `hushrelay-meeting/` in the test
 * resources by build.gradle.kts): every read case against Android's reader, and the writer's output checked against
 * hushrelay-meeting.schema.json and read back by the reader with nothing skipped. */
class HushrelayMeetingCasesTest {
    private fun resource(name: String): ByteArray =
        requireNotNull(javaClass.classLoader!!.getResourceAsStream("hushrelay-meeting/$name")) { "missing fixture $name" }.use { it.readBytes() }

    private fun fixture(name: String) = StrictJson.parse(String(resource(name), Charsets.UTF_8), maxDepth = 64) as Json.Obj

    private fun str(value: Json?) = (value as Json.Str).value

    /** Plain Kotlin values, so assertEquals compares objects as maps and numbers by value. */
    private fun plain(value: Json?): Any? = when (value) {
        null, Json.Null -> null
        is Json.Obj -> value.members.mapValues { plain(it.value) }
        is Json.Arr -> value.items.map(::plain)
        is Json.Str -> value.value
        is Json.Bool -> value.value
        is Json.Num -> BigDecimal(value.text).let { if (it.stripTrailingZeros().scale() <= 0) it.toLong() else it.toDouble() }
    }

    private fun skips(list: List<MeetingSkip>) = list.map { mapOf("path" to it.path, "reason" to it.reason) }

    /** A read meeting as the cases' `expect` object spells it: optional keys are there only when the file gave them. */
    private fun shown(read: MeetingRead.Read): Map<String, Any?> {
        val m = read.meeting
        return buildMap {
            put("version", read.version)
            put("newerVersion", read.newerVersion)
            put("madeBy", buildMap { read.madeByApp?.let { put("app", it) }; read.madeByVersion?.let { put("version", it) } })
            put("id", m.id)
            put("start", buildMap { put("utcMs", m.start.utcMs); put("offsetSeconds", m.start.offsetSeconds.toLong()); m.start.timeZone?.let { put("timeZone", it) } })
            put("durationMs", m.durationMs)
            m.title?.let { put("title", it) }
            m.callApp?.let { put("callApp", it) }
            put("device", buildMap { m.device.kind?.let { put("kind", it) }; m.device.model?.let { put("model", it) }; m.device.os?.let { put("os", it) } })
            put("cleanup", mapOf("method" to m.cleanup.method))
            put("speakers", m.speakers.map { mapOf("id" to it.id, "name" to it.name) })
            put("segments", m.segments.map {
                buildMap { put("startMs", it.startMs); put("endMs", it.endMs); put("source", it.source); put("text", it.text)
                    put("cleaned", it.cleaned); it.speaker?.let { id -> put("speaker", id) } }
            })
            put("chapters", m.chapters.map { mapOf("title" to it.title, "summary" to it.summary, "startMs" to it.startMs) })
            put("chaptersRefined", m.chaptersRefined)
            put("summary", m.summary?.let { s ->
                buildMap {
                    put("text", s.text); put("decisions", s.decisions)
                    put("nextSteps", s.nextSteps.map { step -> buildMap { put("text", step.text); step.owner?.let { put("owner", it) } } })
                    s.generatedAtMs?.let { put("generatedAtMs", it) }; s.excerpted?.let { put("excerpted", it) }
                }
            })
            put("summarizer", buildMap { put("engine", m.summarizer.engine); m.summarizer.model?.let { put("model", it) } })
            put("tags", m.tags)
            put("moments", m.moments.map { buildMap { put("atMs", it.atMs); put("kind", it.kind); it.text?.let { text -> put("text", text) } } })
            put("templateName", m.templateName)
        }
    }

    /** The bytes of a case: a stored file, or one built exactly as read.json's `generate` says. */
    private fun bytes(case: Json.Obj): ByteArray {
        val recipe = (case.members["generate"] as Json.Obj?)?.members ?: return resource(str(case.members["file"]))
        recipe["padWithSpacesTo"]?.let { size ->
            val base = resource(str(recipe["base"]))
            return ByteArray((plain(size) as Long).toInt()) { if (it < base.size) base[it] else ' '.code.toByte() }
        }
        val count = (plain(recipe["segmentCount"]) as Long).toInt()
        val word = recipe["textLength"]?.let { "a".repeat((plain(it) as Long).toInt()) } ?: "word"
        val out = StringBuilder("{\"format\":\"hushrelay.meeting\",\"version\":1,\"id\":\"generated-segments\"," +
            "\"start\":{\"utcMs\":1790000000000,\"offsetSeconds\":0},\"durationMs\":${count * 10},\"segments\":[")
        for (i in 0 until count) {
            if (i > 0) out.append(',')
            out.append("{\"startMs\":${i * 10},\"endMs\":${i * 10 + 9},\"source\":\"room\",\"text\":\"$word\",\"cleaned\":\"$word\"}")
        }
        return out.append("]}").toString().toByteArray(Charsets.UTF_8)
    }

    @Test fun everyReadCase() {
        val all = (fixture("read.json").members["cases"] as Json.Arr).items.map { it as Json.Obj }
        for (case in all) {
            val name = str(case.members["name"])
            val expect = (case.members["expect"] as Json.Obj).members
            val actual = MeetingReader.read(bytes(case))
            if (str(expect["result"]) == "refused") {
                assertEquals(name, MeetingRead.Refused(str(expect["reason"])), actual)
                continue
            }
            assertTrue("$name: $actual", actual is MeetingRead.Read)
            val read = actual as MeetingRead.Read
            val shown = shown(read)
            for ((key, value) in expect) {
                if (key == "result" || key == "skipped" || key == "skippedCounts") continue
                if (key == "segmentCount") assertEquals(name, plain(value), read.meeting.segments.size.toLong())
                else assertEquals("$name: $key", plain(value), shown[key])
            }
            if (expect["skippedCounts"] != null) {
                assertEquals(name, plain(expect["skippedCounts"]), read.skipped.groupingBy { it.reason }.eachCount().mapValues { it.value.toLong() })
            } else {
                val wanted = (plain(expect["skipped"]) as List<*>)
                assertEquals(name, wanted.toSet(), skips(read.skipped).toSet())
                assertEquals("$name: each skip once", wanted.size, read.skipped.size)
            }
        }
        assertTrue(all.size >= 60)
    }

    private val schema by lazy { fixture("hushrelay-meeting.schema.json") }

    /** UTF-8 without a byte order mark, passes the schema and reads back with nothing skipped, as the same meeting. */
    private fun checkWritten(name: String, written: MeetingWritten): MeetingFile {
        assertFalse(name, written.bytes.size >= 3 && written.bytes[0] == 0xEF.toByte())
        val errors = ArrayList<String>()
        SchemaCheck(schema).check(schema, StrictJson.parse(String(written.bytes, Charsets.UTF_8)), "", errors)
        assertEquals(name, emptyList<String>(), errors)
        val back = MeetingReader.read(written.bytes) as MeetingRead.Read
        assertEquals(name, emptyList<MeetingSkip>(), back.skipped)
        assertEquals(name, MeetingFormat.APP, back.madeByApp)
        return back.meeting
    }

    @Test fun everyValidFileSurvivesAWriteAndARead() {
        for (name in listOf("valid-phone", "valid-desktop", "valid-android", "valid-no-summarizer")) {
            val read = MeetingReader.read(resource("files/$name.hushrelaymeeting")) as MeetingRead.Read
            val written = MeetingWriter.write(read.meeting, "1.0.0")
            assertEquals(name, emptyList<MeetingSkip>(), written.notExported)
            // The desktop's meeting keeps the device that recorded it; the writer changes nothing else.
            assertEquals(name, read.meeting, checkWritten(name, written))
        }
    }

    @Test fun aVersion2FileKeepsItsTagsMomentsAndTemplateNameThroughAWrite() {
        val read = MeetingReader.read(resource("files/v2-tags-moments.hushrelaymeeting")) as MeetingRead.Read
        val written = MeetingWriter.write(read.meeting, "1.0.0")
        assertEquals(emptyList<MeetingSkip>(), written.notExported)
        assertTrue(String(written.bytes, Charsets.UTF_8).contains("\"version\": 2,"))
        assertEquals(read.meeting, checkWritten("v2-tags-moments", written))
    }

    /** template-name.json: the name is written in a version 2 file, and none once the summary is written with no template. */
    @Test fun everyTemplateNameWriteCase() {
        val all = (fixture("template-name.json").members["write"] as Json.Arr).items.map { it as Json.Obj }
        for (case in all) {
            val name = str(case.members["name"])
            val read = MeetingReader.read(resource(str(case.members["file"]))) as MeetingRead.Read
            val wanted = case.members["templateName"].let { if (it is Json.Str) it.value else null }
            val written = MeetingWriter.write(read.meeting.copy(templateName = wanted), "1.0.0")
            val back = MeetingReader.read(written.bytes) as MeetingRead.Read
            checkWritten(name, written)
            val expect = (case.members["expect"] as Json.Obj).members
            assertEquals(name, plain(expect["version"]), back.version)
            assertEquals(name, plain(expect["templateName"]), back.meeting.templateName)
        }
        assertTrue(all.size >= 4)
    }

    private fun android(vararg segments: MeetingSegment, summary: MeetingSummary? = null, engine: String = "geminiNano") = MeetingFile(
        id = "9b2d7c44-51f0-4a36-b8c1-0e6a3d7f2a90", start = MeetingStart(1790090000000, 7200, "Europe/Stockholm"), durationMs = 65000,
        title = "Veckomöte", device = MeetingDevice("android", "Pixel 9", "Android 16"), cleanup = MeetingCleanup("rules"),
        segments = segments.toList(), summarizer = MeetingSummarizer(engine), summary = summary)

    private fun room(start: Long, text: String, cleaned: String = text) = MeetingSegment(start, start + 1000, "room", text, cleaned)

    @Test fun writerKeepsRawAndCleanedBothAndNonAscii() {
        val meeting = android(room(0, "Eh, vi ses på måndag då.", "Vi ses på måndag då."), room(1500, "Hmm.", ""))
        val written = MeetingWriter.write(meeting, "0.2.3")
        assertTrue(String(written.bytes, Charsets.UTF_8).contains("på måndag"))
        assertFalse(String(written.bytes, Charsets.UTF_8).contains("\\u00e5"))
        val back = checkWritten("raw and cleaned", written)
        assertEquals(listOf("Eh, vi ses på måndag då.", "Hmm."), back.segments.map { it.text })
        assertEquals(listOf("Vi ses på måndag då.", ""), back.segments.map { it.cleaned })
        assertEquals("no summary, so the engine reads none", "none", back.summarizer.engine)
        assertEquals(null, back.summary)
    }

    @Test fun writerWritesTheSummaryOnlyWithAnEngine() {
        val summary = MeetingSummary("They booked Monday.", listOf("Meet on Monday."), listOf(MeetingNextStep("Send the invite", "Eva")), 1790090100000, false)
        val withNano = checkWritten("nano", MeetingWriter.write(android(room(0, "Hej."), summary = summary), "0.2.3"))
        assertEquals(summary, withNano.summary)
        assertEquals("geminiNano", withNano.summarizer.engine)
        val without = checkWritten("none", MeetingWriter.write(android(room(0, "Hej."), summary = summary, engine = "none"), "0.2.3"))
        assertEquals(null, without.summary)
        assertEquals("none", without.summarizer.engine)
    }

    @Test fun writerLeavesOutWhatAReaderWouldSkipAndSaysWhy() {
        val long = "a".repeat(MeetingFormat.MAX_SEGMENT_CHARS + 1)
        val meeting = android(room(0, "Fine."), room(1000, "... ?!"), room(2000, "Zero​width."), room(3000, long),
            MeetingSegment(5000, 4000, "room", "Backwards.", "Backwards."), room(0, "Same span again."),
            MeetingSegment(0, 1000, "speaker", "Unknown track.", "Unknown track."), room(8000, "Last."))
        val written = MeetingWriter.write(meeting, "0.2.3")
        assertEquals(setOf(mapOf("path" to "segments[1]", "reason" to "noLetters"), mapOf("path" to "segments[2]", "reason" to "hiddenCharacters"),
            mapOf("path" to "segments[3]", "reason" to "tooLong"), mapOf("path" to "segments[4]", "reason" to "badTiming"),
            mapOf("path" to "segments[5]", "reason" to "duplicate"), mapOf("path" to "segments[6]", "reason" to "badEntry")),
            skips(written.notExported).toSet())
        assertEquals(listOf("Fine.", "Last."), checkWritten("skips", written).segments.map { it.text })
    }

    @Test fun writerStopsAtTheCountAndTextLimits() {
        val many = android(*Array(MeetingFormat.MAX_SEGMENTS + 2) { room(it * 10L, "word") })
        val written = MeetingWriter.write(many, "0.2.3")
        assertEquals(mapOf("overLimit" to 2), written.notExported.groupingBy { it.reason }.eachCount())
        assertEquals(MeetingFormat.MAX_SEGMENTS, checkWritten("count", written).segments.size)
        val heavy = "a".repeat(1000)
        val text = MeetingWriter.write(android(*Array(1001) { room(it * 10L, heavy) }), "0.2.3")
        assertEquals(mapOf("overLimit" to 1), text.notExported.groupingBy { it.reason }.eachCount())
        assertEquals(1000, checkWritten("text", text).segments.size)
    }

    @Test fun writerNamesTheFileFromTheUtcStartNeverTheTitle() {
        val written = MeetingWriter.write(android(room(0, "Hej.")).copy(title = "Layoffs next week"), "0.2.3")
        assertEquals("hushrelay-meeting-20260922-1513.hushrelaymeeting", written.fileName)
        assertFalse(written.fileName.contains("Layoffs"))
    }

    @Test fun writerFallsBackToATitleAndDropsAHiddenOne() {
        val written = MeetingWriter.write(android(room(0, "Hej.")).copy(title = "Bad‮title"), "0.2.3")
        assertEquals(listOf(MeetingSkip("title", "badField")), written.notExported)
        assertEquals(MeetingWriter.DEFAULT_TITLE, checkWritten("title", written).title)
    }
}
