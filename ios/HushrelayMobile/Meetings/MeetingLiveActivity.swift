import ActivityKit
import Foundation

/// The meeting's Dynamic Island and Lock Screen activity. It is its own kind of activity, so
/// ending a dictation's never ends it. Ending one runs under the background task the controller
/// holds, so a suspending app can't leave one behind.
@MainActor
final class MeetingLiveActivity {
    private var activityID: String?

    func start(clock: MeetingClock, canPause: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let leftovers = Activity<HushrelayMeetingActivityAttributes>.activities.map(\.id)
        if !leftovers.isEmpty {
            Task.detached { await Self.end(ids: leftovers, state: nil, dismissAfter: nil) }
        }
        let attributes = HushrelayMeetingActivityAttributes(sessionID: UUID().uuidString)
        let state = Self.state(.recording, clock: clock, moments: 0, canPause: canPause)
        if let created = try? Activity.request(
            attributes: attributes, content: ActivityContent(state: state, staleDate: nil), pushType: nil
        ) {
            activityID = created.id
        }
    }

    func update(_ stage: HushrelayMeetingActivityAttributes.Stage, clock: MeetingClock, moments: Int, canPause: Bool) {
        guard let id = activityID else { return }
        let state = Self.state(stage, clock: clock, moments: moments, canPause: canPause)
        Task.detached { await Self.update(id: id, state: state) }
    }

    /// The timer counts recorded time: from `countsFrom`, standing still while paused.
    nonisolated static func state(
        _ stage: HushrelayMeetingActivityAttributes.Stage, clock: MeetingClock, moments: Int, canPause: Bool
    ) -> HushrelayMeetingActivityAttributes.ContentState {
        HushrelayMeetingActivityAttributes.ContentState(
            stage: stage, startedAt: clock.countsFrom, moments: moments, pausedAt: clock.pausedSince, canPause: canPause
        )
    }

    /// Shows Saved for a moment, then the activity goes. A summary left for later says so a little longer.
    func finish(startedAt: Date, summaryQueued: Bool = false) async {
        guard let id = activityID else { return }
        activityID = nil
        let state = HushrelayMeetingActivityAttributes.ContentState(
            stage: summaryQueued ? .summaryQueued : .saved, startedAt: startedAt
        )
        await Self.end(ids: [id], state: state, dismissAfter: summaryQueued ? 60 : 3)
    }

    nonisolated private static func update(id: String, state: HushrelayMeetingActivityAttributes.ContentState) async {
        guard let activity = Activity<HushrelayMeetingActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.update(ActivityContent(state: state, staleDate: nil))
    }

    nonisolated private static func end(
        ids: [String],
        state: HushrelayMeetingActivityAttributes.ContentState?,
        dismissAfter: TimeInterval?
    ) async {
        for activity in Activity<HushrelayMeetingActivityAttributes>.activities where ids.contains(activity.id) {
            await activity.end(
                state.map { ActivityContent(state: $0, staleDate: nil) },
                dismissalPolicy: dismissAfter.map { .after(Date().addingTimeInterval($0)) } ?? .immediate
            )
        }
    }
}
