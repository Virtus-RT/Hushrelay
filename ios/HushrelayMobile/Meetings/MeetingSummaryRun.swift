import BackgroundTasks
import Foundation

/// Runs a meeting's summary so that leaving Hushrelay doesn't stop it. On iOS 26 it is a
/// continued-processing task: iOS shows its progress and lets it finish in the background. It is
/// only ever started while Hushrelay is in front, after the person pressed Stop, Summarize or
/// opened Hushrelay to a summary waiting for it. Without one, it gets the half minute iOS gives
/// any app. Either way `work` is cancelled when the time is up, and a cancelled summary stays
/// queued for next time.
@MainActor
enum MeetingSummaryRun {
    typealias Work = @MainActor @Sendable (_ progress: @escaping @Sendable (Double) -> Void) async -> Void

    static var identifierPrefix: String {
        (Bundle.main.bundleIdentifier ?? "dev.hushrelay.ios") + ".meeting-summary."
    }

    static func run(_ work: @escaping Work) async {
        if #available(iOS 26.0, *), await runContinued(work) { return }
        await runWithBackgroundTime(work)
    }

    /// false when iOS wouldn't take the task (not allowed now, or no room): the caller falls back.
    @available(iOS 26.0, *)
    private static func runContinued(_ work: @escaping Work) async -> Bool {
        let identifier = identifierPrefix + UUID().uuidString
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
                title: String(localized: "Writing the meeting summary"),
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

    private static func runWithBackgroundTime(_ work: @escaping Work) async {
        let job = Task { @MainActor in await work { _ in } }
        let time = BackgroundTime("Hushrelay meeting summary") { job.cancel() }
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
