import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A meeting being recorded on this iPhone: the time it has run, how many moments were bookmarked,
/// and Bookmark and Stop buttons, on the Lock Screen and in the Dynamic Island.
struct HushrelayMeetingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HushrelayMeetingActivityAttributes.self) { context in
            MeetingBanner(state: context.state)
                .activityBackgroundTint(Color(red: 0x11 / 255.0, green: 0x13 / 255.0, blue: 0x16 / 255.0))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let stage = context.state.stage
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    MeetingBanner(state: context.state)
                }
            } compactLeading: {
                HushrelayDotMatrixBadge(columns: 9, rows: 5, pitch: 2.2, cooling: stage != .recording)
                    .padding(.leading, 2)
            } compactTrailing: {
                if stage == .recording {
                    Text(timerInterval: context.state.startedAt...Date.distantFuture, countsDown: false)
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(HushrelayTheme.warmPearl)
                        .frame(maxWidth: 44, alignment: .trailing)
                        .padding(.trailing, 3)
                } else {
                    Image(systemName: stage == .saved || stage == .summaryQueued ? "checkmark" : stage == .paused ? "pause.fill" : "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HushrelayTheme.agentBlue)
                        .padding(.trailing, 4)
                }
            } minimal: {
                HushrelayDotMatrixBadge(columns: 7, rows: 5, pitch: 2.1, cooling: stage != .recording)
            }
            .keylineTint(stage == .recording ? HushrelayTheme.warmPearl : HushrelayTheme.agentBlue)
        }
    }
}

private struct MeetingBanner: View {
    let state: HushrelayMeetingActivityAttributes.ContentState

    private var title: LocalizedStringKey {
        switch state.stage {
        case .recording: "Recording meeting"
        case .paused: "Meeting paused"
        case .summarizing: "Writing the summary on this iPhone"
        case .saved: "Meeting saved"
        case .summaryQueued: "Meeting saved"
        }
    }

    private var isLive: Bool { state.stage == .recording || state.stage == .paused }

    var body: some View {
        HStack(spacing: 12) {
            if state.stage == .saved || state.stage == .summaryQueued {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(HushrelayTheme.success)
                    .frame(width: 28, height: 28)
                    .background(HushrelayTheme.layer02, in: Circle())
            } else {
                HushrelayDotMatrixBadge(columns: 19, rows: 7, pitch: 2.5, cooling: state.stage != .recording)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HushrelayTheme.textBase)
                if state.stage == .recording {
                    HStack(spacing: 6) {
                        Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
                            .monospacedDigit()
                        if state.moments > 0 {
                            Text("\(state.moments) bookmarked")
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HushrelayTheme.textMuted)
                } else if state.stage == .summaryQueued {
                    Text("Open Hushrelay to write the summary")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
            }

            Spacer(minLength: 8)

            if isLive {
                Button(intent: BookmarkHushrelayMeetingIntent()) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HushrelayTheme.textBase)
                        .frame(width: 34, height: 34)
                        .background(HushrelayTheme.layer02, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Bookmark this moment")
                Button(intent: StopHushrelayMeetingIntent()) {
                    Text("Stop")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HushrelayTheme.textContrast)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(HushrelayTheme.bgContrast, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop meeting")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
