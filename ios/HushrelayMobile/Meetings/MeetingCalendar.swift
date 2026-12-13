import EventKit
import Foundation

/// A calendar event as a meeting reads it: no identifiers, no notes, no addresses.
nonisolated struct MeetingCalendarEvent: Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    /// The names of the people invited, the person themself left out.
    var invitees: [String]
}

/// Which calendar event a meeting being recorded now is, and what it takes from it: the title,
/// and the invitees' first names as hints. Nothing here reaches the meeting file.
nonisolated enum MeetingCalendarMatch {
    /// A meeting started this long before its event counts as that event.
    static let lead: TimeInterval = 10 * 60
    static let maxPeople = 12

    /// The event happening now (or about to start), preferring one with other people invited,
    /// then the one whose start is nearest. All-day events are never meetings.
    static func current(_ events: [MeetingCalendarEvent], now: Date) -> MeetingCalendarEvent? {
        events
            .filter { !$0.isAllDay && $0.start <= now.addingTimeInterval(lead) && $0.end > now }
            .min { a, b in
                if a.invitees.isEmpty != b.invitees.isEmpty { return !a.invitees.isEmpty }
                return abs(a.start.timeIntervalSince(now)) < abs(b.start.timeIntervalSince(now))
            }
    }

    /// The event's title as a meeting title, or nil when it has none worth keeping.
    static func title(_ raw: String) -> String? {
        let title = String(HushrelayWordsText.cleanLine(raw).prefix(HushrelayMeetingReader.Limit.title))
        return HushrelayMeetingReader.titleProblem(title) == nil ? title : nil
    }

    /// "Priya Patel" and "Patel, Priya" are both "Priya"; a name with no letters is nothing.
    static func firstName(_ name: String) -> String? {
        var text = HushrelayWordsText.cleanLine(name)
        if let comma = text.firstIndex(of: ",") { text = String(text[text.index(after: comma)...]) }
        guard let first = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let word = String(first.prefix(40)).trimmingCharacters(in: .punctuationCharacters)
        return word.contains(where: \.isLetter) ? word : nil
    }

    /// Each invitee's first name once, in the event's order.
    static func firstNames(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for name in names {
            guard let first = firstName(name), seen.insert(first.lowercased()).inserted else { continue }
            result.append(first)
            if result.count == maxPeople { break }
        }
        return result
    }
}

/// Settings › Meetings › Use Calendar: off until the person turns it on and allows calendar access.
nonisolated struct MeetingCalendarSettings: Sendable {
    static let key = "meetings.calendar"
    private let suite: String?

    init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.key) }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// Reads the person's calendars on this iPhone, only with their permission and only when a meeting starts.
@MainActor
final class MeetingCalendar {
    private lazy var store = EKEventStore()

    var isAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async -> Bool {
        if isAuthorized { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    func currentEvent(now: Date = Date()) -> MeetingCalendarEvent? {
        guard isAuthorized else { return nil }
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-12 * 3_600),
            end: now.addingTimeInterval(MeetingCalendarMatch.lead),
            calendars: nil
        )
        let events = store.events(matching: predicate).map { event in
            MeetingCalendarEvent(
                title: event.title ?? "",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                invitees: (event.attendees ?? [])
                    .filter { !$0.isCurrentUser && ![.room, .resource, .group].contains($0.participantType) }
                    .compactMap(\.name)
            )
        }
        return MeetingCalendarMatch.current(events, now: now)
    }
}
