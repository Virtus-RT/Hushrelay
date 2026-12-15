import AppIntents
import SwiftUI
import WidgetKit

/// Control Center and the Action Button: pause the meeting being recorded, or resume the paused one
/// (Labs › Pause meetings).
@available(iOS 18.0, *)
struct HushrelayMeetingPauseControl: ControlWidget {
    static let kind = "dev.hushrelay.control.meeting-pause"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ToggleHushrelayMeetingPauseIntent()) {
                Label("Pause or resume meeting", systemImage: "pause.circle")
                Text("Hushrelay")
            }
        }
        .displayName("Pause or resume meeting")
        .description("Pauses the meeting being recorded, or resumes the paused one. Turn on Pause meetings in Hushrelay's Labs.")
    }
}
