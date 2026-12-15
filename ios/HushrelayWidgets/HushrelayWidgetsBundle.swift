import SwiftUI
import WidgetKit

@main
struct HushrelayWidgetsBundle: WidgetBundle {
    var body: some Widget {
        HushrelayDictationLiveActivity()
        HushrelayMeetingLiveActivity()
        HushrelayMeetingWidget()
        if #available(iOS 18.0, *) {
            HushrelayDictationControl()
            HushrelayMeetingControl()
            HushrelayMeetingPauseControl()
        }
    }
}
