import BackgroundTasks
import Foundation

/// Runs a meeting's summary so that leaving Hushrelay doesn't stop it. On iOS 26 it is a
/// continued-processing task: iOS shows its progress and lets it finish in the background. It is
/// only ever started while Hushrelay is in front, after the person pressed Stop, Summarize or
/// opened Hushrelay to a summary waiting for it. Without one, it gets the half minute iOS gives
/// any app. Either way `work` is cancelled when the time is up, and a cancelled summary stays
/// queued for next time.
/// File imports (Labs › Import audio and video) run the same way, as `.mediaImport`.
@MainActor
enum MeetingSummaryRun {
    typealias Work = @MainActor @Sendable (_ progress: @escaping @Sendable (Double) -> Void) async -> Void

    enum Kind {
        case summary
        case mediaImport

        /// Each matches a `BGTaskSchedulerPermittedIdentifiers` wildcard in Info.plist.
        var identifierPrefix: String {
            let app = Bundle.main.bundleIdentifier ?? "dev.hushrelay.ios"
            switch self {
            case .summary: return app + ".meeting-summary."
            case .mediaImport: return app + ".meeting-import."
            }
        }

        var title: String {
            switch self {
            case .summary: String(localized: "Writing the meeting summary")
            case .mediaImport: String(localized: "Transcribing files")
            }
        }

        var backgroundName: String {
            switch self {
            case .summary: "Hushrelay meeting summary"
            case .mediaImport: "Hushrelay file import"
            }
        }
    }

    static func run(_ kind: Kind = .summary, _ work: @escaping Work) async {
        if #available(iOS 26.0, *), await runContinued(kind, work) { return }
        await runWithBackgroundTime(kind, work)
    }

    /// false when iOS wouldn't take the task (not allowed now, or no room): the caller falls back.
    @available(iOS 26.0, *)
    private static func runContinued(_ kind: Kind, _ work: @escaping Work) async -> Bool {
        let identifier = kind.identifierPrefix + UUID().uuidString
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                let task = UncheckedTask(task)
                guard let continued = task.value as? BGContinuedProcessingTask else {
                    task.value.setTaskCompleted(success: false)
                    once.resume(false)
                    return
                }
                let progress = UncheckedProgress(continued.progress)
                progress.value.totalUnitCount = 100
                let job = Task { @MainActor in
                    await work { fraction in progress.value.completedUnitCount = Int64(min(max(fraction, 0), 1) * 100) }
                    task.value.setTaskCompleted(success: !Task.isCancelled)
                    once.resume(true)
                }
                continued.expirationHandler = { @Sendable in job.cancel() }
            }
            guard registered else {
                once.resume(false)
                return
            }
            let request = BGContinuedProcessingTaskRequest(
                identifier: identifier,
                title: kind.title,
                subtitle: String(localized: "On this iPhone")
            )
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                once.resume(false)
            }
        }
    }

    private static func runWithBackgroundTime(_ kind: Kind, _ work: @escaping Work) async {
        let job = Task { @MainActor in await work { _ in } }
        let time = BackgroundTime(kind.backgroundName) { job.cancel() }
        await job.value
        time.end()
    }
}

/// Resumes a continuation the first time only: the launch handler, a failed submission and a
/// failed registration can each try.
private nonisolated final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<Bool, Never>?

    func resume(_ value: Bool) {
        let pending = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}

/// `BGTask` and `Progress` are used only on the main queue here, which the scheduler calls on.
private nonisolated struct UncheckedTask: @unchecked Sendable {
    let value: BGTask
    init(_ value: BGTask) { self.value = value }
}

private nonisolated struct UncheckedProgress: @unchecked Sendable {
    let value: Progress
    init(_ value: Progress) { self.value = value }
}

/// The summaries still to write, one at a time, oldest first. The meetings are read again after each,
/// so one that finished meanwhile (an import) is written in turn; asked while another summary is
/// being written, it says so (`waiting`), and the caller drains it once that one is done.
@MainActor
final class MeetingSummaryQueue {
    private(set) var waiting = false
    private var draining = false

    /// `summarize` is false when the model can't answer now: the rest stay queued.
    func drain(
        busy: Bool, meetings: () -> [StoredMeeting], summarize: (StoredMeeting) async -> Bool
    ) async {
        guard !busy, !draining else {
            waiting = true
            return
        }
        draining = true
        defer {
            draining = false
            waiting = false
        }
        var tried: Set<String> = []
        while let next = meetings()
            .filter({ $0.status == .queued && !tried.contains($0.id) })
            .min(by: { $0.meeting.start.utcMs < $1.meeting.start.utcMs }) {
            tried.insert(next.id)
            guard await summarize(next) else { return }
        }
    }
}
