import CoreTransferable
import CryptoKit
import Foundation

/// Labs › Export as text and subtitles: a meeting as Markdown, text, SRT or WebVTT
/// (`HushrelayMeetingExport`, the same bytes as every other Hushrelay), shared as a file through `ShareLink`.
nonisolated struct MeetingTextExport: Transferable, Sendable {
    /// A file written to a private temporary folder, named from the meeting's UTC start (never its title).
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        // The file's own URL: the share sheet reads its type (Markdown, text, subtitles) from its extension.
        ProxyRepresentation(exporting: \.url)
    }

    /// The meeting as the person reads it on this iPhone: its cleaned lines (or as heard), and its voices'
    /// labels, `Speaker 2` and `Maya (you)` included.
    static func document(_ stored: StoredMeeting, cleaned: Bool = true) -> HushrelayMeetingExport {
        let labels = Dictionary(uniqueKeysWithValues: MeetingVoices.shown(stored).map { ($0.id, $0.label) })
        return HushrelayMeetingExport(stored.meeting, text: cleaned ? .cleaned : .raw, labels: labels)
    }

    /// The formats this meeting can be exported in: text with speakers only when some line has a label.
    static func formats(_ stored: StoredMeeting) -> [HushrelayMeetingExportFormat] {
        let labelled = document(stored).hasLabels
        return HushrelayMeetingExportFormat.allCases.filter { $0 != .textSpeakers || labelled }
    }

    /// Writes each meeting in `format` into one private temporary folder, removed by `discard`.
    static func prepare(
        _ meetings: [StoredMeeting], format: HushrelayMeetingExportFormat, cleaned: Bool = true
    ) throws -> [MeetingTextExport] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushrelayMeetingExport-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var used: Set<String> = []
        return try meetings.map { stored in
            let document = document(stored, cleaned: cleaned)
            let url = folder.appendingPathComponent(uniqueName(document.fileName(format), used: &used))
            try Data(document.render(format).utf8).write(to: url, options: [.atomic, .completeFileProtection])
            return MeetingTextExport(url: url)
        }
    }

    static func discard(_ items: [MeetingTextExport]) {
        for folder in Set(items.map { $0.url.deletingLastPathComponent() }) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Two meetings started in the same minute get `-2`, `-3` before the extension.
    static func uniqueName(_ name: String, used: inout Set<String>) -> String {
        var candidate = name
        var number = 2
        while used.contains(candidate) {
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            candidate = "\(stem)-\(number).\(ext)"
            number += 1
        }
        used.insert(candidate)
        return candidate
    }
}

/// Labs › Save Markdown to a folder: each finished meeting is written as Markdown into a folder the person
/// chose in Files, and written again when it changes (its summary, tags or bookmark labels). The folder is
/// kept as a security-scoped bookmark; Hushrelay never reads anything else in it, and never deletes a file there.
/// Each meeting has its own file (`fileName`), so one meeting's Markdown never replaces another's.
nonisolated struct MeetingAutoExport: Sendable {
    static let folderKey = "meetings.labs.autoExportFolder"
    private let suite: String?

    init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    /// Remembers `url`, a folder the person picked (its security scope is open while this runs).
    func choose(_ url: URL) throws {
        defaults.set(try url.bookmarkData(), forKey: Self.folderKey)
    }

    func forget() {
        defaults.removeObject(forKey: Self.folderKey)
    }

    /// The folder's name, to show; nil when none is chosen or it can no longer be found.
    var folderName: String? { resolve()?.lastPathComponent }

    private func resolve() -> URL? {
        guard let data = defaults.data(forKey: Self.folderKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            try? choose(url)
        }
        return url
    }

    /// The meeting's file in the folder: the export's name, then eight hex digits of its id's SHA-256
    /// (`hushrelay-meeting-20260921-1421-3fa9c2d1.md`). Two meetings started in the same minute would
    /// otherwise share a name and replace each other's file; a meeting saved again replaces only its own.
    static func fileName(_ stored: StoredMeeting) -> String {
        let name = MeetingTextExport.document(stored).fileName(.markdown) as NSString
        let mark = SHA256.hash(data: Data(stored.id.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(name.deletingPathExtension)-\(mark).\(name.pathExtension)"
    }

    /// Writes a finished meeting's Markdown when the lab is on and a folder is chosen; true when written.
    @discardableResult
    func write(_ stored: StoredMeeting, labs: MeetingLabs = MeetingLabs()) -> Bool {
        guard labs.autoExport, stored.status == .complete, let folder = resolve() else { return false }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let document = MeetingTextExport.document(stored)
        let url = folder.appendingPathComponent(Self.fileName(stored))
        var written = false
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: nil) { target in
            written = (try? Data(document.render(.markdown).utf8).write(to: target, options: .atomic)) != nil
        }
        return written
    }
}
