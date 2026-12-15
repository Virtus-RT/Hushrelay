import Foundation
import os

/// A meeting's clock. It runs only while the microphone records: a pause by hand or by a call stops
/// it, so the timer, the lines' times, the bookmarks and the meeting's length all count recorded time.
nonisolated struct MeetingClock: Equatable, Sendable {
    let startedAt: Date
    private(set) var pausedTotal: TimeInterval = 0
    private(set) var pausedSince: Date?

    init(startedAt: Date) {
        self.startedAt = startedAt
    }

    var isPaused: Bool { pausedSince != nil }

    /// What a running timer counts up from (`Text(timerInterval:)`): the start, moved later by every finished pause.
    var countsFrom: Date { startedAt.addingTimeInterval(pausedTotal) }

    mutating func pause(at now: Date) {
        guard pausedSince == nil else { return }
        pausedSince = max(now, countsFrom)
    }

    mutating func resume(at now: Date) {
        guard let since = pausedSince else { return }
        pausedTotal += max(0, now.timeIntervalSince(since))
        pausedSince = nil
    }

    func elapsed(at now: Date) -> TimeInterval {
        max(0, (pausedSince ?? now).timeIntervalSince(countsFrom))
    }

    func elapsedMs(at now: Date) -> Int {
        Int(elapsed(at: now) * 1000)
    }
}

/// The meeting clock, shared with the audio thread, which times each turn from it.
nonisolated final class MeetingSharedClock: Sendable {
    private let state: OSAllocatedUnfairLock<MeetingClock>

    init(startedAt: Date) {
        state = OSAllocatedUnfairLock(initialState: MeetingClock(startedAt: startedAt))
    }

    var value: MeetingClock { state.withLock { $0 } }

    func elapsedMs(at now: Date = Date()) -> Int {
        state.withLock { $0.elapsedMs(at: now) }
    }

    func pause(at now: Date = Date()) {
        state.withLock { $0.pause(at: now) }
    }

    func resume(at now: Date = Date()) {
        state.withLock { $0.resume(at: now) }
    }
}

/// Why a meeting being recorded is paused. Two causes are kept apart: the person's Pause, and a call
/// or another app taking the microphone. The microphone runs only when neither holds.
nonisolated struct MeetingPauseState: Equatable, Sendable {
    private(set) var byHand = false
    private(set) var interrupted = false

    var isPaused: Bool { byHand || interrupted }

    nonisolated enum Event: Equatable, Sendable {
        case pause
        case resume
        case interruptionBegan
        case interruptionEnded(shouldResume: Bool)
        /// The microphone couldn't start again (a call still has it).
        case resumeFailed
    }

    /// What the recorder does next.
    nonisolated enum Effect: Equatable, Sendable {
        case none
        /// Ends the turn being written and stops the microphone; nothing is heard until `startMicrophone`.
        case stopMicrophone
        case startMicrophone
    }

    mutating func apply(_ event: Event) -> Effect {
        switch event {
        case .pause:
            guard !byHand else { return .none }
            byHand = true
            return interrupted ? .none : .stopMicrophone
        case .resume:
            guard isPaused else { return .none }
            // A resume by hand also tries a microphone a call let go of without saying so.
            byHand = false
            interrupted = false
            return .startMicrophone
        case .interruptionBegan:
            guard !interrupted else { return .none }
            interrupted = true
            return byHand ? .none : .stopMicrophone
        case .interruptionEnded(let shouldResume):
            guard interrupted else { return .none }
            if byHand {
                interrupted = false
                return .none
            }
            guard shouldResume else { return .none }
            interrupted = false
            return .startMicrophone
        case .resumeFailed:
            interrupted = true
            return .none
        }
    }
}

/// Settings › Labs › Meetings: pause by hand, the live transcript and the meeting widget.
extension MeetingLabs {
    static let pauseKey = "meetings.labs.pause"
    static let liveTranscriptKey = "meetings.labs.liveTranscript"
    static let widgetKey = "meetings.labs.widget"
    static let widgetTitleOnLockScreenKey = "meetings.labs.widgetTitleOnLockScreen"

    /// Pause and Resume in Hushrelay, the Live Activity and Control Center; the time doesn't count a pause.
    var pause: Bool {
        get { defaults.bool(forKey: Self.pauseKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.pauseKey) }
    }

    /// The lines heard so far, on the Meetings page while a meeting records.
    var liveTranscript: Bool {
        get { defaults.bool(forKey: Self.liveTranscriptKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.liveTranscriptKey) }
    }

    /// The Home Screen and Lock Screen widget shows Record and the last meeting.
    var widget: Bool {
        get { defaults.bool(forKey: Self.widgetKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.widgetKey) }
    }

    /// The last meeting's title on the Lock Screen widget too, where others can see it.
    var widgetTitleOnLockScreen: Bool {
        get { defaults.bool(forKey: Self.widgetTitleOnLockScreenKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.widgetTitleOnLockScreenKey) }
    }
}
