import Foundation

/// Adding a meeting from a `.hushrelaymeeting` file (`docs/specs/hushrelay-meeting.md`, "Arrival"):
/// one meeting, whole, as a new meeting. Never merged line by line, never over one recorded here,
/// and over an earlier import only when the person chooses Replace. What is kept is the
/// validated meeting, never the file. The last Add can be undone until another file is added,
/// across restarts.
nonisolated struct MeetingImport: Sendable {
    nonisolated enum Arrival: Equatable, Sendable {
        case new
        /// The same `id` was added from a file before: Keep mine (default) or Replace.
        case alreadyImported
        /// The same `id` was recorded on this iPhone: always kept.
        case alreadyRecorded
    }

    nonisolated enum Outcome: Equatable, Sendable {
        case added(StoredMeeting)
        case keptYours
        /// The iPhone couldn't save it (full, or a write failed): nothing was added.
        case failed
    }

    /// What Undo puts back: the meeting the last Add wrote, and the one it replaced.
    nonisolated struct UndoRecord: Codable, Equatable, Sendable {
        var addedID: String
        var replaced: StoredMeeting?
    }

    let store: MeetingStore

    /// In the meetings folder, which is never backed up: after a Replace it holds a whole meeting.
    var undoURL: URL {
        store.folder.appendingPathComponent("import-undo.state")
    }

    func arrival(of meeting: HushrelayMeeting) -> Arrival {
        guard let here = store.all().first(where: { $0.id == meeting.id }) else { return .new }
        return here.imported ? .alreadyImported : .alreadyRecorded
    }

    func add(_ file: HushrelayMeetingFile, replace: Bool) -> Outcome {
        let existing = store.all().first { $0.id == file.meeting.id }
        if let existing, !existing.imported || !replace { return .keptYours }
        var stored = StoredMeeting(meeting: file.meeting, status: .complete)
        stored.imported = true
        let record = UndoRecord(addedID: stored.id, replaced: existing)
        do {
            try store.save(stored)
        } catch {
            return .failed
        }
        do {
            try JSONEncoder().encode(record).write(to: undoURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if let existing { try? store.save(existing) } else { store.delete(id: stored.id) }
            try? FileManager.default.removeItem(at: undoURL)
            return .failed
        }
        return .added(stored)
    }

    /// The meeting the last Add wrote, while it can still be undone.
    var undoable: StoredMeeting? {
        guard let record = pendingUndo else { return nil }
        return store.all().first { $0.id == record.addedID && $0.imported }
    }

    var pendingUndo: UndoRecord? {
        guard let data = try? Data(contentsOf: undoURL) else { return nil }
        return try? JSONDecoder().decode(UndoRecord.self, from: data)
    }

    /// Removes the last added meeting and puts back the one it replaced. false when there is nothing to undo.
    @discardableResult
    func undo() -> Bool {
        guard let record = pendingUndo else { return false }
        try? FileManager.default.removeItem(at: undoURL)
        guard store.all().contains(where: { $0.id == record.addedID && $0.imported }) else { return false }
        store.delete(id: record.addedID)
        if let replaced = record.replaced { try? store.save(replaced) }
        return true
    }

    /// The undo record goes when the meeting it would remove is deleted.
    func forget(_ id: String) {
        if pendingUndo?.addedID == id { try? FileManager.default.removeItem(at: undoURL) }
    }
}
