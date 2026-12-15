import AppIntents
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Action Button, Back Tap, Siri, and Shortcuts entry point.
/// Conforms to `AudioRecordingIntent` + `LiveActivityIntent` so iOS permits
/// starting or stopping background microphone dictation with a Live Activity.
nonisolated struct DictateWithHushrelayIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Dictate with Hushrelay"
    static let description = IntentDescription(
        "Press once to record, again to transcribe on device and copy the text."
    )

    init() {}

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let output = await HushrelaySystemCommandBus.shared.dispatch(.toggleDictation) ?? ""
        return .result(value: output)
    }
}

nonisolated struct WarmHushrelayKeyboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Warm Hushrelay Keyboard"
    static let description = IntentDescription(
        "Lets the keyboard dictate without opening Hushrelay."
    )
    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .foreground

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelaySystemCommandBus.shared.dispatch(.warmSession)
        return .result()
    }
}

nonisolated struct HushrelayShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DictateWithHushrelayIntent(),
            phrases: [
                "Dictate with \(.applicationName)",
                "Start \(.applicationName) dictation",
            ],
            shortTitle: "Dictate",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: WarmHushrelayKeyboardIntent(),
            phrases: [
                "Warm \(.applicationName) keyboard",
                "Start \(.applicationName) session",
            ],
            shortTitle: "Warm keyboard",
            systemImageName: "keyboard"
        )
        AppShortcut(
            intent: ToggleHushrelayMeetingIntent(),
            phrases: [
                "Record a meeting with \(.applicationName)",
                "Start or stop a \(.applicationName) meeting",
            ],
            shortTitle: "Record meeting",
            systemImageName: "waveform.badge.mic"
        )
        AppShortcut(
            intent: BookmarkHushrelayMeetingIntent(),
            phrases: [
                "Bookmark this moment in \(.applicationName)",
                "Mark this in the \(.applicationName) meeting",
            ],
            shortTitle: "Bookmark moment",
            systemImageName: "bookmark"
        )
        AppShortcut(
            intent: StopHushrelayMeetingIntent(),
            phrases: [
                "Stop the \(.applicationName) meeting",
            ],
            shortTitle: "Stop meeting",
            systemImageName: "stop.fill"
        )
    }
}

// MARK: Labs › Import audio and video

/// A meeting's transcript for Shortcuts: its text and the same text as a file, so a shortcut can use
/// either. As text it is the transcript itself.
struct HushrelayTranscriptEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Transcript"
    static let defaultQuery = HushrelayTranscriptQuery()

    let id: String
    @Property(title: "Title") var title: String
    @Property(title: "Date") var date: Date
    @Property(title: "Text") var text: String
    @Property(title: "File") var file: IntentFile

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    init(_ stored: StoredMeeting, timestamps: Bool) {
        id = stored.id
        let text = MeetingTranscriptText.render(stored, timestamps: timestamps)
        self.title = stored.displayTitle
        self.date = stored.startDate
        self.text = text
        self.file = IntentFile(data: Data(text.utf8), filename: MeetingTranscriptText.fileName(stored), type: .plainText)
    }
}

extension HushrelayTranscriptEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.text)
    }
}

nonisolated struct HushrelayTranscriptQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [String]) async throws -> [HushrelayTranscriptEntity] {
        guard MeetingMediaIntentGate.isOpen else { return [] }
        let meetings = MeetingStore.standard.all()
        return identifiers.compactMap { id in
            meetings.first { $0.id == id }.map { HushrelayTranscriptEntity($0, timestamps: false) }
        }
    }

    func suggestedEntities() async throws -> [HushrelayTranscriptEntity] {
        guard MeetingMediaIntentGate.isOpen else { return [] }
        return MeetingStore.standard.all()
            .filter { !$0.meeting.segments.isEmpty }
            .prefix(10)
            .map { HushrelayTranscriptEntity($0, timestamps: false) }
    }
}

/// Transcribes an audio or video file on this iPhone into Meetings. A shortcut can wait only so
/// long: up to five minutes of sound is transcribed while it waits, and a longer file (or one that
/// arrives while dictation, a meeting or another file has the speech model) is left for Hushrelay
/// to transcribe the next time it is open, and the shortcut says so.
struct TranscribeAudioFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Transcribe audio file"
    static let description = IntentDescription(
        "Transcribes an audio or video file on device and adds it to Meetings. Up to five minutes is transcribed while the shortcut waits; a longer file is transcribed the next time Hushrelay is open. Only transcribe recordings everyone in them agreed to."
    )

    @Parameter(title: "File", supportedContentTypes: [.audio, .movie])
    var file: IntentFile

    @Parameter(title: "Include timestamps", default: false)
    var timestamps: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Transcribe \(\.$file)") {
            \.$timestamps
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<HushrelayTranscriptEntity?> & ProvidesDialog {
        try MeetingMediaIntentGate.check()
        let local = try MeetingIntentFile.local(file)
        defer { local.cleanup() }
        switch await MeetingMediaImporter.shared.transcribeForShortcut(local.url, kind: local.kind) {
        case .transcribed(let stored):
            return .result(
                value: HushrelayTranscriptEntity(stored, timestamps: timestamps),
                dialog: IntentDialog(stringLiteral: String(localized: "Transcribed on device and added to Meetings."))
            )
        case .queued(let reason):
            return .result(value: nil, dialog: IntentDialog(stringLiteral: reason.message))
        case .failed(let problem):
            throw MeetingMediaIntentError(message: problem.message)
        }
    }
}

/// The transcript finished last on this iPhone: a meeting just stopped, or a file just transcribed.
struct GetLastTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Get last transcript"
    static let description = IntentDescription(
        "Returns the transcript Hushrelay finished last on device, as text or as a text file."
    )

    @Parameter(title: "Include timestamps", default: false)
    var timestamps: Bool

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<HushrelayTranscriptEntity?> & ProvidesDialog {
        try MeetingMediaIntentGate.check()
        guard let stored = MeetingLastTranscript.find(in: MeetingStore.standard.all()) else {
            return .result(value: nil, dialog: IntentDialog(stringLiteral: String(localized: "There's no transcript here yet.")))
        }
        return .result(
            value: HushrelayTranscriptEntity(stored, timestamps: timestamps),
            dialog: IntentDialog(stringLiteral: stored.displayTitle)
        )
    }
}

/// Both shortcuts run only with Labs › Import audio and video and Meetings on.
nonisolated enum MeetingMediaIntentGate {
    static var isOpen: Bool {
        MeetingMediaImportSettings().isEnabled && MeetingsSettings().isEnabled
    }

    static func check() throws {
        guard MeetingMediaImportSettings().isEnabled else {
            throw MeetingMediaIntentError(message: String(localized: "Turn on Settings › Labs › Import audio and video in Hushrelay first."))
        }
        guard MeetingsSettings().isEnabled else {
            throw MeetingMediaIntentError(message: String(localized: "Meetings is off. Turn it on in Hushrelay first."))
        }
    }
}

nonisolated struct MeetingMediaIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// The shortcut's file on disk: read where Shortcuts keeps it when it has a URL, else written to
/// Hushrelay's private temporary folder until the shortcut is answered.
nonisolated enum MeetingIntentFile {
    struct Local {
        let url: URL
        let kind: MeetingMediaKind
        let cleanup: () -> Void
    }

    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("HushrelayIntentFiles", isDirectory: true)
    }

    /// Once, when Hushrelay starts: a shortcut's file that a quit or a crash left behind is deleted.
    static func sweep(folder: URL = MeetingIntentFile.folder) {
        try? FileManager.default.removeItem(at: folder)
    }

    static func kind(type: UTType?, filename: String) -> MeetingMediaKind? {
        MeetingMediaKind.of(type) ?? MeetingMediaKind.of(URL(fileURLWithPath: filename))
    }

    static func local(_ file: IntentFile) throws -> Local {
        guard let kind = kind(type: file.type, filename: file.filename) else {
            throw MeetingMediaIntentError(message: MeetingMediaProblem.unsupported.message)
        }
        if let url = file.fileURL {
            let accessed = url.startAccessingSecurityScopedResource()
            return Local(url: url, kind: kind) { if accessed { url.stopAccessingSecurityScopedResource() } }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = URL(fileURLWithPath: file.filename).pathExtension.filter { $0.isLetter || $0.isNumber }.prefix(8)
        let url = folder.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : ".\(ext)"))
        try file.data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return Local(url: url, kind: kind) { try? FileManager.default.removeItem(at: url) }
    }
}
