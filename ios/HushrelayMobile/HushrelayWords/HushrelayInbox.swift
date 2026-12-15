import Foundation
import OSLog
import SwiftUI
import UIKit

/// Files handed to Hushrelay to open:
/// - AirDrop, Files and Open in Hushrelay arrive in `onOpenURL` as a copy iOS makes in Hushrelay's own
///   container (`LSSupportsOpeningDocumentsInPlace` is NO): `Documents/Inbox`, or
///   `tmp/<bundle id>-Inbox` on iOS 27.
/// - Settings › Dictation › Custom vocabulary › Words file › Open a words file… (`.fileImporter`)
///   hands Hushrelay a security-scoped URL in place, which may live on a remote File Provider such as
///   Tailscale Taildrive or iCloud Drive.
///
/// Hushrelay words files and Hushrelay meeting files, told apart by what they hold, never by their
/// name; another kind (a typing config, #2529) would add its own `Opened` case and sheet. Local Inbox copies are read at once and both copies are deleted when
/// the sheet closes; external URLs are coordinated off `@MainActor` with `NSFileCoordinator`
/// while holding their security scope, size-checked and copied into Hushrelay's private temporary
/// folder inside the accessor, and only Hushrelay's temporary copy is deleted when the sheet closes.
/// Nothing applies without the sheet's Add, and only counts and reasons are logged, never what a
/// file holds.
@MainActor
enum HushrelayInbox {
    /// A file that was read, by what it turned out to be.
    nonisolated enum Opened: Equatable, Sendable {
        case words(HushrelayWordsReadResult)
        case meeting(HushrelayMeetingReadResult)

        var isTooLarge: Bool { self == .words(.refused(.tooLarge)) || self == .meeting(.refused(.tooLarge)) }
    }

    /// The largest file any kind accepts: a meeting file's 16 MiB.
    nonisolated static let maxBytes = max(HushrelayWordsReader.maxBytes, HushrelayMeetingReader.maxBytes)

    nonisolated struct StagedOpen: Sendable {
        /// nil: the file couldn't be opened at all.
        let result: Opened?
        let temporaryCopy: URL?
        let cleanup: @Sendable () -> Void
    }

    nonisolated struct AccessHooks: Sendable {
        var startAccessing: @Sendable (URL) -> Bool = { $0.startAccessingSecurityScopedResource() }
        var stopAccessing: @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
        var coordinate: @Sendable (
            _ url: URL,
            _ registerCancel: (@escaping @Sendable () -> Void) -> Void,
            _ accessor: (URL) -> Void
        ) throws -> Void = Self.defaultCoordinate

        static func defaultCoordinate(
            _ url: URL,
            registerCancel: (@escaping @Sendable () -> Void) -> Void,
            accessor: (URL) -> Void
        ) throws {
            let coordinator = CancellableCoordinator()
            registerCancel { coordinator.cancel() }
            var coordinatorError: NSError?
            var ran = false
            coordinator.raw.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
                ran = true
                accessor(coordinatedURL)
            }
            if let coordinatorError, !ran {
                throw coordinatorError
            }
        }
    }

    private static let log = Logger(subsystem: "dev.hushrelay.ios", category: "inbox")
    private nonisolated static let folderName = "HushrelayInbox"
    private nonisolated static let coordinationQueue = DispatchQueue(
        label: "dev.hushrelay.ios.inbox",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static var activeOpenTask: Task<Void, Never>?

    nonisolated static var privateFolderUrl: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Where iOS puts the copies it hands Hushrelay.
    nonisolated static var inboxFolderUrls: [URL] {
        var folders: [URL] = []
        if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            folders.append(documents.appendingPathComponent("Inbox", isDirectory: true))
        }
        if let bundle = Bundle.main.bundleIdentifier {
            folders.append(FileManager.default.temporaryDirectory.appendingPathComponent(bundle + "-Inbox", isDirectory: true))
        }
        return folders
    }

    /// Handles a file URL Hushrelay was asked to open; false for any other URL.
    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        // Audio and video (Labs › Import audio and video) are transcribed, never read as a Hushrelay file.
        if MeetingMediaKind.of(url) != nil {
            DispatchQueue.main.async { MeetingMediaImporter.shared.opened(url) }
            return true
        }
        if isInInbox(url) {
            openInboxCopy(url)
            return true
        }
        activeOpenTask?.cancel()
        let folder = privateFolderUrl
        activeOpenTask = Task { @MainActor in
            guard let staged = await stageCoordinated(url, privateFolder: folder) else { return }
            guard !Task.isCancelled else {
                staged.cleanup()
                return
            }
            logResult(staged.result)
            present(staged.result, onClose: staged.cleanup)
        }
        return true
    }

    /// Clears copies a sheet never got to delete (Hushrelay ended while it showed). Inbox copies
    /// are cleared only once they have been there an hour, so a file that is arriving now stays.
    /// iOS's copy keeps the original's modification and creation dates, so a recording made last
    /// week would look old the moment it arrives: its age is counted from when it was added.
    static func sweep(
        now: Date = Date(),
        privateFolder: URL = Self.privateFolderUrl,
        inboxFolders: [URL] = Self.inboxFolderUrls
    ) {
        try? FileManager.default.removeItem(at: privateFolder)
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .contentModificationDateKey]
        for inbox in inboxFolders {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: Array(keys)
            ) else { continue }
            for file in files {
                let values = try? file.resourceValues(forKeys: keys)
                let arrived = values?.addedToDirectoryDate ?? values?.contentModificationDate
                if let arrived, now.timeIntervalSince(arrived) < 3600 { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Coordinates reading an external or File Provider URL off `@MainActor` while holding its
    /// security scope, checks size, copies the coordinated URL into `privateFolder`, and reads it.
    /// Returns `nil` when cancelled before completion.
    nonisolated static func stageCoordinated(
        _ url: URL,
        privateFolder: URL = Self.privateFolderUrl,
        hooks: AccessHooks = AccessHooks()
    ) async -> StagedOpen? {
        let gate = CoordinationGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                coordinationQueue.async {
                    let staged = Self.runCoordinatedRead(
                        url,
                        privateFolder: privateFolder,
                        gate: gate,
                        hooks: hooks
                    )
                    continuation.resume(returning: staged)
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }

    nonisolated static func isInInbox(_ url: URL, inboxFolders: [URL] = Self.inboxFolderUrls) -> Bool {
        let candidate = canonicalLocalPath(url.standardizedFileURL.path)
        return inboxFolders.contains { inbox in
            let prefix = inbox.standardizedFileURL.resolvingSymlinksInPath().path
            let canonicalPrefix = canonicalLocalPath(prefix)
            return candidate.hasPrefix(canonicalPrefix + "/")
        }
    }

    // MARK: Local Inbox

    private static func openInboxCopy(_ url: URL) {
        let folder = privateFolderUrl
        var leftovers: [URL] = [url]
        let staged = copyAndRead(url, in: folder, isCancelled: { false })
        if let copy = staged.copy {
            leftovers.append(copy)
        }
        let result = staged.result
        logResult(result)
        // On a cold launch the window may not be up yet when the URL arrives.
        DispatchQueue.main.async {
            present(result) {
                for file in leftovers { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    // MARK: Off-main coordinated read

    nonisolated private static func runCoordinatedRead(
        _ url: URL,
        privateFolder: URL,
        gate: CoordinationGate,
        hooks: AccessHooks
    ) -> StagedOpen? {
        guard !gate.isCancelled else { return nil }
        let accessed = hooks.startAccessing(url)
        defer {
            gate.clearCancelAction()
            if accessed { hooks.stopAccessing(url) }
        }
        guard !gate.isCancelled else { return nil }

        var copiedFile: URL?
        var readResult: Opened?
        var accessorRan = false

        do {
            try hooks.coordinate(url, { gate.onCancel($0) }) { coordinatedURL in
                accessorRan = true
                guard !gate.isCancelled else { return }
                let staged = Self.copyAndRead(
                    coordinatedURL,
                    in: privateFolder,
                    isCancelled: { gate.isCancelled }
                )
                copiedFile = staged.copy
                readResult = staged.result
            }
        } catch {
            if let copiedFile { try? FileManager.default.removeItem(at: copiedFile) }
            return gate.isCancelled ? nil : StagedOpen(result: nil, temporaryCopy: nil, cleanup: {})
        }

        if gate.isCancelled {
            if let copiedFile { try? FileManager.default.removeItem(at: copiedFile) }
            return nil
        }

        guard accessorRan else {
            if let copiedFile { try? FileManager.default.removeItem(at: copiedFile) }
            return StagedOpen(result: nil, temporaryCopy: nil, cleanup: {})
        }

        if readResult == nil, let copy = copiedFile {
            try? FileManager.default.removeItem(at: copy)
            copiedFile = nil
        }

        let copyToDelete = copiedFile
        return StagedOpen(
            result: readResult,
            temporaryCopy: copyToDelete,
            cleanup: {
                if let copyToDelete {
                    try? FileManager.default.removeItem(at: copyToDelete)
                }
            }
        )
    }

    /// A meeting file when it says it is one; anything else is read as a words file, which
    /// refuses what it isn't.
    nonisolated static func classify(_ data: Data) -> Opened {
        let meeting = HushrelayMeetingReader.read(data)
        switch meeting {
        case .read, .refused(.badVersion), .refused(.badMeeting), .refused(.tooLarge):
            return .meeting(meeting)
        case .refused:
            return .words(HushrelayWordsReader.read(data))
        }
    }

    /// Reads at most `maxBytes` + 1 bytes; nil when the file can't be opened.
    nonisolated static func read(contentsOf url: URL) -> Opened? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1) else { return classify(Data()) }
        return classify(data)
    }

    /// Checks the 16 MiB cap on `source` before copying into `folder` under a name Hushrelay picks,
    /// then reads the private copy. Never leaves a temporary file behind on failure, cancellation,
    /// or oversized refusal.
    nonisolated private static func copyAndRead(
        _ source: URL,
        in folder: URL,
        isCancelled: () -> Bool
    ) -> (result: Opened?, copy: URL?) {
        let values = try? source.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true { return (nil, nil) }

        let knownSize = values?.fileSize
            ?? (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue

        if let knownSize {
            if knownSize > maxBytes {
                return (.meeting(.refused(.tooLarge)), nil)
            }
            if let copy = privateCopy(of: source, in: folder) {
                if isCancelled() {
                    try? FileManager.default.removeItem(at: copy)
                    return (nil, nil)
                }
                let opened = read(contentsOf: copy)
                if opened == nil || opened?.isTooLarge == true {
                    try? FileManager.default.removeItem(at: copy)
                    return (opened, nil)
                }
                return (opened, copy)
            }
            return (read(contentsOf: source), nil)
        }

        // Size wasn't reported (missing file, or a provider stream without stat metadata):
        // bound the read to `maxBytes + 1` before touching disk or memory.
        guard let handle = try? FileHandle(forReadingFrom: source) else {
            return (nil, nil)
        }
        defer { try? handle.close() }
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: maxBytes + 1) ?? Data()
        } catch {
            return (nil, nil)
        }
        if isCancelled() { return (nil, nil) }
        if chunk.count > maxBytes {
            return (.meeting(.refused(.tooLarge)), nil)
        }
        if let copy = privateWrite(chunk, in: folder) {
            if isCancelled() {
                try? FileManager.default.removeItem(at: copy)
                return (nil, nil)
            }
            let opened = read(contentsOf: copy)
            if opened == nil || opened?.isTooLarge == true {
                try? FileManager.default.removeItem(at: copy)
                return (opened, nil)
            }
            return (opened, copy)
        }
        return (classify(chunk), nil)
    }

    /// Normalizes `/var/` and `/tmp/` prefixes without touching external File Provider mounts.
    nonisolated private static func canonicalLocalPath(_ path: String) -> String {
        if path.hasPrefix("/var/") { return "/private" + path }
        if path.hasPrefix("/tmp/") { return "/private" + path }
        return path
    }

    /// A copy under a name Hushrelay picks: a file's own name is never used as a path.
    nonisolated private static func privateCopy(of url: URL, in folder: URL) -> URL? {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let copy = folder.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        } catch {
            try? FileManager.default.removeItem(at: copy)
            return nil
        }
    }

    nonisolated private static func privateWrite(_ data: Data, in folder: URL) -> URL? {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let copy = folder.appendingPathComponent(UUID().uuidString)
        do {
            try data.write(to: copy, options: .atomic)
            return copy
        } catch {
            try? FileManager.default.removeItem(at: copy)
            return nil
        }
    }

    private static func logResult(_ result: Opened?) {
        switch result {
        case nil:
            log.notice("file couldn't be opened")
        case .words(.refused(let reason)):
            log.notice("words file refused: \(reason.rawValue, privacy: .public)")
        case .words(.read(let file)):
            let reasons = Dictionary(grouping: file.skipped, by: \.reason.rawValue)
                .map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
            log.notice("words file read: version \(file.version), \(file.vocabulary.count) terms, \(file.replacements.count) replacements, skipped: \(reasons, privacy: .public)")
        case .meeting(.refused(let reason)):
            log.notice("meeting file refused: \(reason.rawValue, privacy: .public)")
        case .meeting(.read(let file)):
            let reasons = Dictionary(grouping: file.skipped, by: \.reason.rawValue)
                .map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
            log.notice("meeting file read: version \(file.version), \(file.meeting.segments.count) lines, skipped: \(reasons, privacy: .public)")
        }
    }

    private static func present(_ opened: Opened?, onClose: @escaping () -> Void) {
        let view: AnyView
        switch opened {
        case nil:
            view = AnyView(HushrelayWordsReviewSheet(result: nil, onClose: onClose))
        case .words(let result):
            view = AnyView(HushrelayWordsReviewSheet(result: result, onClose: onClose))
        case .meeting(let result):
            view = AnyView(MeetingReviewSheet(result: result, controller: .shared, onClose: onClose))
        }
        if !presentOnTop(view) { onClose() }
    }

    /// Shows `view` as a sheet over whatever is on screen; false when there is no window yet.
    @discardableResult
    static func presentOnTop(_ view: some View) -> Bool {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController else {
            return false
        }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        let controller = UIHostingController(rootView: view)
        controller.overrideUserInterfaceStyle = .dark
        top.present(controller, animated: true)
        return true
    }
}

private nonisolated final class CancellableCoordinator: @unchecked Sendable {
    let raw = NSFileCoordinator()
    func cancel() { raw.cancel() }
}

private nonisolated final class CoordinationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var cancelAction: (@Sendable () -> Void)?

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func onCancel(_ action: @escaping @Sendable () -> Void) {
        let runNow = lock.withLock {
            if cancelled { return true }
            cancelAction = action
            return false
        }
        if runNow { action() }
    }

    func clearCancelAction() {
        lock.withLock { cancelAction = nil }
    }

    func cancel() {
        let action = lock.withLock { () -> (@Sendable () -> Void)? in
            cancelled = true
            let current = cancelAction
            cancelAction = nil
            return current
        }
        action?()
    }
}