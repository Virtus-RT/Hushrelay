import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct HushrelayDictationControl: ControlWidget {
    static let kind = "ai.virtus.hushrelay.mobile.control.dictate"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ToggleHushrelayControlIntent()) {
                Label("Dictate", systemImage: "mic.fill")
                Text("Hushrelay")
            }
        }
        .displayName("Dictate with Hushrelay")
        .description("Starts or finishes on-device dictation and copies the text.")
    }
}
