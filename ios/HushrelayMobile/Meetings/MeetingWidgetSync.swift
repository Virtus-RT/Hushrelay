import Foundation
import WidgetKit

/// Keeps the meeting widget's App Group snapshot in step with Hushrelay. With Labs › Meeting widget
/// off it writes `off`, so nothing about a meeting leaves Hushrelay's own container.
nonisolated enum MeetingWidgetSync {
    static func snapshot(
        labs: MeetingLabs,
        isRecording: Bool,
        clock: MeetingClock?,
        meetings: [StoredMeeting],
        now: Date = Date()
    ) -> HushrelayMeetingWidgetSnapshot {
        guard labs.widget else { return .off }
        var snapshot = HushrelayMeetingWidgetSnapshot(isOn: true, titleOnLockScreen: labs.widgetTitleOnLockScreen)
        if isRecording, let clock {
            snapshot.recording = clock.isPaused
                ? .paused(elapsed: clock.elapsed(at: now), startedAt: clock.startedAt)
                : .recording(countsFrom: clock.countsFrom, startedAt: clock.startedAt)
        }
        snapshot.last = meetings.lazy.compactMap(lastMeeting).first
        return snapshot
    }

    private static func lastMeeting(_ stored: StoredMeeting) -> HushrelayMeetingWidgetSnapshot.LastMeeting? {
        let status: HushrelayMeetingWidgetSnapshot.LastStatus
        switch stored.status {
        case .recording: return nil
        case .processing, .queued: status = .summaryToWrite
        case .interrupted: status = .cutShort
        case .complete: status = .complete
        }
        return HushrelayMeetingWidgetSnapshot.LastMeeting(
            title: stored.displayTitle,
            start: Date(timeIntervalSince1970: Double(stored.meeting.start.utcMs) / 1000),
            durationMs: stored.meeting.durationMs,
            status: status
        )
    }

    static func publish(_ snapshot: HushrelayMeetingWidgetSnapshot, store: HushrelayMeetingWidgetStore = HushrelayMeetingWidgetStore()) {
        guard store.write(snapshot) else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: HushrelayMeetingWidgetTimeline.kind)
    }
}
