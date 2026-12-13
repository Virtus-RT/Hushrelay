import Foundation

/// Meetings on this iPhone, one JSON file each in Application Support (never in a shared
/// container, never backed up, never audio).
nonisolated struct MeetingStore: Sendable {
    let folder: URL

    static var standard: MeetingStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return MeetingStore(folder: base.appendingPathComponent("Meetings", isDirectory: true))
    }

    private func url(for id: String) -> URL? {
        // The id names a file, so it must be one a reader would accept: never a path.
        HushrelayMeetingReader.isValidID(id) ? folder.appendingPathComponent(id + ".json") : nil
    }

    func save(_ stored: StoredMeeting) throws {
        guard let url = url(for: stored.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        var folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        // Written while the screen is locked too, so a recording in a pocket keeps saving.
        try JSONEncoder().encode(stored).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Newest first. A file that can't be read is left alone, not deleted.
    func all() -> [StoredMeeting] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(StoredMeeting.self, from: Data(contentsOf: $0)) }
            .sorted { $0.meeting.start.utcMs > $1.meeting.start.utcMs }
    }

    func delete(id: String) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// A meeting still marked recording or processing when Hushrelay starts was cut short: it keeps the
    /// lines it has, and says so.
    func recoverInterrupted() {
        for var stored in all() where stored.status == .recording || stored.status == .processing {
            stored.status = .interrupted
            try? save(stored)
        }
    }
}
