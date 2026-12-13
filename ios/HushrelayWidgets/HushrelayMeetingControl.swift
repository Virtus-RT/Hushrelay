import AppIntents
import SwiftUI
import WidgetKit

/// Control Center, the Lock Screen and the Action Button: record a meeting, or stop the one being recorded.
@available(iOS 18.0, *)
struct HushrelayMeetingControl: ControlWidget {
    static let kind = "dev.hushrelay.control.meeting"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ToggleHushrelayMeetingIntent()) {
                Label("Record meeting", systemImage: "waveform.badge.mic")
                Text("Hushrelay")
            }
        }
        .displayName("Record a meeting")
        .description("Starts recording a meeting, or stops the one being recorded. Transcribed on device.")
    }
}
