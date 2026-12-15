package ai.virtus.hushrelay.meeting

import ai.virtus.hushrelay.words.Json
import ai.virtus.hushrelay.words.StrictJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The export formats' shared cases (tests/fixtures/hushrelay-meeting/export/cases.json), which the desktop and the
 * iPhone run too: every case's bytes match exactly. */
class MeetingExportCasesTest {
    private fun resource(name: String): ByteArray =
        requireNotNull(javaClass.classLoader!!.getResourceAsStream("hushrelay-meeting/$name")) { "missing fixture $name" }.use { it.readBytes() }

    private fun str(value: Json?) = (value as Json.Str).value

    @Test fun everyExportCase() {
        val cases = (StrictJson.parse(String(resource("export/cases.json"), Charsets.UTF_8), maxDepth = 64) as Json.Obj)
            .members["cases"] as Json.Arr
        for (item in cases.items.map { it as Json.Obj }) {
            val case = item.members
            val name = str(case["name"])
            val read = MeetingReader.read(resource(str(case["file"]))) as MeetingRead.Read
            val export = MeetingExport(read.meeting, cleaned = str(case["text"]) == "cleaned")
            val format = MeetingExportFormat.entries.first { it.key == str(case["format"]) }
            val expected = String(resource("export/" + str(case["expected"])), Charsets.UTF_8)
            assertEquals(name, expected, export.render(format))
            case["fileName"]?.let { assertEquals(name, str(it), export.fileName(format)) }
            (case["hasLabels"] as? Json.Bool)?.let { assertEquals(name, it.value, export.hasLabels) }
        }
        assertTrue(cases.items.size >= 25)
    }
}
