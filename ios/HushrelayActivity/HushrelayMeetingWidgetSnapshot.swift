import Foundation

/// What the meeting widgets show, written by Hushrelay into the App Group and read by the widget
/// extension. It holds no transcript: the last meeting's title, start, length and state only. The title
/// reaches the Lock Screen only when the person turned that on (`titleOnLockScreen`).
nonisolated struct HushrelayMeetingWidgetSnapshot: Codable, Equatable, Sendable {
    nonisolated enum Recording: Codable, Equatable, Sendable {
        case idle
        /// `countsFrom` is when a running timer started counting, after every finished pause;
        /// `startedAt` is when Record was pressed, which bounds how long a meeting can run.
        case recording(countsFrom: Date, startedAt: Date)
        case paused(elapsed: TimeInterval, startedAt: Date)
    }

    nonisolated enum LastStatus: String, Codable, Equatable, Sendable {
        case complete
        case summaryToWrite
        case cutShort
    }

    nonisolated struct LastMeeting: Codable, Equatable, Sendable {
        var title: String
        var start: Date
        var durationMs: Int
        var status: LastStatus
    }

    /// Labs › Meeting widget is on. Off, Hushrelay writes nothing about meetings here.
    var isOn = false
    var recording = Recording.idle
    var last: LastMeeting?
    var titleOnLockScreen = false

    static let off = HushrelayMeetingWidgetSnapshot()
}

/// One moment of the widget's timeline.
nonisolated struct HushrelayMeetingWidgetEntry: Equatable, Sendable {
    var date: Date
    var snapshot: HushrelayMeetingWidgetSnapshot
}

nonisolated enum HushrelayMeetingWidgetTimeline {
    static let kind = "dev.hushrelay.widget.meeting"
    /// A meeting ends by itself after this long (`MeetingController.maxDuration`).
    static let maxDuration: TimeInterval = 6 * 3_600

    /// The entries from `now`. A meeting being recorded shows its timer until it must have ended; if
    /// Hushrelay was ended before it could say so, the widget falls back to Record then, never a timer
    /// that runs forever.
    static func entries(_ snapshot: HushrelayMeetingWidgetSnapshot, now: Date) -> [HushrelayMeetingWidgetEntry] {
        let startedAt: Date
        switch snapshot.recording {
        case .idle: return [HushrelayMeetingWidgetEntry(date: now, snapshot: snapshot)]
        case .recording(_, let started), .paused(_, let started): startedAt = started
        }
        var ended = snapshot
        ended.recording = .idle
        let end = startedAt.addingTimeInterval(maxDuration)
        guard end > now else { return [HushrelayMeetingWidgetEntry(date: now, snapshot: ended)] }
        return [HushrelayMeetingWidgetEntry(date: now, snapshot: snapshot), HushrelayMeetingWidgetEntry(date: end, snapshot: ended)]
    }
}

/// The snapshot in the App Group's defaults, shared by Hushrelay and its widgets.
nonisolated struct HushrelayMeetingWidgetStore: Sendable {
    static let appGroup = "group.dev.hushrelay"
    static let key = "meetings.widget.snapshot"
    private let suite: String?

    init(suite: String? = Self.appGroup) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    func read() -> HushrelayMeetingWidgetSnapshot {
        guard let data = defaults.data(forKey: Self.key),
              let snapshot = try? JSONDecoder().decode(HushrelayMeetingWidgetSnapshot.self, from: data) else { return .off }
        return snapshot
    }

    /// false when nothing changed.
    @discardableResult
    func write(_ snapshot: HushrelayMeetingWidgetSnapshot) -> Bool {
        guard snapshot != read(), let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: Self.key)
        return true
    }
}
