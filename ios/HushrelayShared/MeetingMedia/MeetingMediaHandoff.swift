import Foundation
import UniformTypeIdentifiers

/// Settings › Labs › Meetings › Import audio and video: off until turned on. It lives in the App
/// Group so the share extension can say it is off instead of taking files Hushrelay won't transcribe.
nonisolated struct MeetingMediaImportSettings: Sendable {
    static let key = "meetings.labs.mediaImport"
    static let appGroup = "group.dev.hushrelay"
    private let suite: String?

    init(suite: String? = MeetingMediaImportSettings.appGroup) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.key) }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// What a file holds, told by its type: sound, or a video whose sound track is transcribed.
nonisolated enum MeetingMediaKind: String, Codable, Equatable, Sendable {
    case audio
    case video

    /// The types Hushrelay offers in Files and the share sheet.
    static let contentTypes: [UTType] = [.audio, .movie]

    static func of(_ type: UTType?) -> MeetingMediaKind? {
        guard let type else { return nil }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return nil
    }

    /// From the file's extension; never its contents, which are only read once it is transcribed.
    static func of(_ url: URL) -> MeetingMediaKind? {
        of(UTType(filenameExtension: url.pathExtension.lowercased()))
    }
}

/// Files the share extension, a shortcut or Open in Hushrelay hand to the app, waiting in the App
/// Group until Hushrelay transcribes them (`MeetingMediaImporter`). The extension never transcribes:
/// it moves files here and stops. Each file is deleted as soon as it is transcribed or refused; it is
/// never part of a meeting and never backed up.
nonisolated struct MeetingMediaHandoff: Sendable {
    nonisolated enum Source: String, Codable, Sendable {
        case share
        case shortcut
        case openIn
    }

    nonisolated struct Item: Codable, Equatable, Identifiable, Sendable {
        var id: String
        /// The file's name without its extension, as the person sees it.
        var name: String
        var kind: MeetingMediaKind
        var source: Source
        /// The media file's name inside the item's folder.
        var fileName: String
        /// When it was handed over, so the oldest is transcribed first.
        var stagedAtMs: Int
    }

    /// The share sheet takes at most this many files at once.
    static let maxFiles = 20
    static let folderName = "MeetingMediaInbox"
    private static let manifestName = "item.json"

    let folder: URL

    /// nil when the App Group isn't available (a build without the entitlement).
    static var shared: MeetingMediaHandoff? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: MeetingMediaImportSettings.appGroup)
            .map { MeetingMediaHandoff(folder: $0.appendingPathComponent(folderName, isDirectory: true)) }
    }

    /// Puts `url` in the hand-off folder. `move` takes the file itself (a copy iOS already made for
    /// Hushrelay); otherwise the bytes are copied, since the sender's file is gone once it returns.
    /// `name` is the sender's name for the file when it has one (the share sheet's suggested name).
    func stage(
        _ url: URL, name: String? = nil, kind: MeetingMediaKind, source: Source, move: Bool, now: Date = Date()
    ) throws -> Item {
        let id = UUID().uuidString.lowercased()
        let itemFolder = folder.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: itemFolder, withIntermediateDirectories: true)
        var root = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        let ext = url.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(8)
        let fileName = "media" + (ext.isEmpty ? "" : ".\(ext)")
        let media = itemFolder.appendingPathComponent(fileName)
        do {
            if move {
                try FileManager.default.moveItem(at: url, to: media)
            } else {
                try FileManager.default.copyItem(at: url, to: media)
            }
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: media.path
            )
            let item = Item(
                id: id, name: name.map(Self.cleanName).flatMap { $0.isEmpty ? nil : $0 } ?? Self.displayName(url), kind: kind, source: source, fileName: fileName,
                stagedAtMs: Int(now.timeIntervalSince1970 * 1000)
            )
            // The manifest is written last: a folder without one is a hand-off still arriving.
            try JSONEncoder().encode(item).write(
                to: itemFolder.appendingPathComponent(Self.manifestName),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            return item
        } catch {
            try? FileManager.default.removeItem(at: itemFolder)
            throw error
        }
    }

    /// The files waiting, in the order they arrived.
    func pending() -> [(item: Item, media: URL)] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { itemFolder -> (item: Item, media: URL)? in
            guard let data = try? Data(contentsOf: itemFolder.appendingPathComponent(Self.manifestName)),
                  let item = try? JSONDecoder().decode(Item.self, from: data),
                  item.id == itemFolder.lastPathComponent else { return nil }
            return (item, itemFolder.appendingPathComponent(item.fileName))
        }
        .sorted { ($0.item.stagedAtMs, $0.item.id) < ($1.item.stagedAtMs, $1.item.id) }
    }

    func remove(_ id: String) {
        guard UUID(uuidString: id) != nil else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true))
    }

    /// The file's name as the person knows it: no extension, no control characters, at most 120 characters.
    static func displayName(_ url: URL) -> String {
        cleanName(url.deletingPathExtension().lastPathComponent)
    }

    static func cleanName(_ base: String) -> String {
        let cleaned = String(String.UnicodeScalarView(base.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(120))
    }
}
