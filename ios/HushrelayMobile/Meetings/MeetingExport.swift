import Foundation
import UniformTypeIdentifiers

/// A meeting as a `.hushrelaymeeting` file for the share sheet or Files (`docs/specs/hushrelay-meeting.md`): the
/// raw and cleaned lines, the summary with its decisions and next steps, and the chapters. No audio.
nonisolated enum MeetingExport {
    /// `ai.virtus.hushrelay.meeting`, declared in Info.plist (exported type, conforming to JSON).
    static let type = UTType(exportedAs: "ai.virtus.hushrelay.meeting", conformingTo: .json)

    struct Prepared: Sendable {
        let url: URL
        /// What the writer left out because a reader would have skipped it, by the meeting's own paths.
        let notExported: [HushrelayMeetingSkip]
        let lines: Int
    }

    static func prepare(_ stored: StoredMeeting) throws -> Prepared {
        let output = try HushrelayMeetingWriter.write(stored.meeting, appVersion: HushrelayMeetingWriter.appVersion())
        let url = try HushrelayMeetingWriter.temporaryFile(
            output.data, named: HushrelayMeetingWriter.fileName(for: output.meeting.start)
        )
        return Prepared(url: url, notExported: output.notExported, lines: output.meeting.segments.count)
    }

    /// The private temporary copy goes when the share sheet closes.
    static func discard(_ prepared: Prepared) {
        try? FileManager.default.removeItem(at: prepared.url.deletingLastPathComponent())
    }
}
