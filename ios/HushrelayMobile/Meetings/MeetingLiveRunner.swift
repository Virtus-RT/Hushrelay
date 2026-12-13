import Foundation
import UIKit

/// Runs live passes (Labs › Live meeting notes) while a meeting records: Apple's on-device model reads
/// each few minutes of new lines for the chapter, decisions and next steps. Only in the foreground, only
/// while the iPhone is cool and out of Low Power Mode, within `MeetingLivePlan`'s budget. Going to the
/// background, heating up or Low Power Mode cancels a pass in flight; its lines stay unread and are
/// caught up on return. Without Apple Intelligence it never starts a pass and says why.
@MainActor
final class MeetingLiveRunner {
    private(set) var notes = MeetingLiveNotes()
    private let generator: (any MeetingNotesGenerating)?
    private let lines: @MainActor () -> [MeetingLine]
    private let timelineMs: @MainActor () -> Int
    private let changed: @MainActor (MeetingLiveNotes) -> Void
    private let conditions: @MainActor () -> MeetingLiveConditions
    private var plan = MeetingLivePlan()
    private var task: Task<Void, Never>?
    /// Which pass is current: a cancelled pass that finishes late changes nothing.
    private var pass = 0
    private var observers: [NSObjectProtocol] = []

    init(
        generator: (any MeetingNotesGenerating)?,
        unavailableReason: String?,
        lines: @escaping @MainActor () -> [MeetingLine],
        timelineMs: @escaping @MainActor () -> Int,
        conditions: @escaping @MainActor () -> MeetingLiveConditions = MeetingLiveRunner.currentConditions,
        changed: @escaping @MainActor (MeetingLiveNotes) -> Void
    ) {
        self.generator = generator
        self.lines = lines
        self.timelineMs = timelineMs
        self.conditions = conditions
        self.changed = changed
        if generator == nil {
            notes.status = unavailableReason ?? String(localized: "Live notes need Apple Intelligence.")
        }
    }

    static func currentConditions() -> MeetingLiveConditions {
        MeetingLiveConditions(
            isForeground: UIApplication.shared.applicationState == .active,
            thermal: ProcessInfo.processInfo.thermalState,
            isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    func start() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.didBecomeActiveNotification,
            ProcessInfo.thermalStateDidChangeNotification,
            .NSProcessInfoPowerStateDidChange,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.conditionsChanged() }
            })
        }
        changed(notes)
    }

    /// After each new line, and whenever conditions change: runs a pass when one is due.
    func consider() {
        guard let generator else { return }
        let now = conditions()
        if notes.status != now.pauseReason {
            notes.status = now.pauseReason
            changed(notes)
        }
        let lines = lines()
        let timeline = timelineMs()
        let covered = notes.chapters.coveredMs
        guard task == nil,
              plan.due(coveredMs: covered, timelineMs: timeline, freshWords: MeetingLivePlan.freshWords(lines, coveredMs: covered), conditions: now),
              let window = MeetingLivePlan.window(lines, coveredMs: covered) else { return }
        pass += 1
        let current = pass
        task = Task { [weak self] in
            let result: MeetingChunkNotes?
            do {
                result = try await generator.notes(forTranscript: window.transcript)
            } catch {
                result = nil
            }
            self?.finished(pass: current, result: result, startMs: window.startMs, endMs: timeline)
        }
    }

    /// Stops passes and returns the chapters, with a departure still awaiting confirmation opened.
    func stop() -> [HushrelayMeetingChapter] {
        cancel()
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers = []
        notes.chapters.close()
        return notes.chapters.chapters
    }

    private func finished(pass finishedPass: Int, result: MeetingChunkNotes?, startMs: Int, endMs: Int) {
        // A pass cancelled by a pause or Stop leaves its lines unread and records nothing.
        guard finishedPass == pass, task != nil else { return }
        task = nil
        if let result, HushrelayWordsText.hasLetterOrDigit(result.summary) || HushrelayWordsText.hasLetterOrDigit(result.topic) {
            notes.absorb(result, startMs: startMs, endMs: endMs)
            plan.record(succeeded: true, timelineMs: endMs)
        } else {
            plan.record(succeeded: false, timelineMs: endMs)
        }
        changed(notes)
    }

    private func conditionsChanged() {
        if !conditions().allowsModel { cancel() }
        consider()
    }

    private func cancel() {
        task?.cancel()
        task = nil
        pass += 1
    }
}
