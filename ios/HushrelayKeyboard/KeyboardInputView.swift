import UIKit

/// The keyboard's root view. `UIDevice.playInputClick()` plays the key click only while the
/// visible input view adopts `UIInputViewAudioFeedback` and enables it (UIKit's docs for
/// both): a subview that adopts it, as the full keyboard's did, plays nothing. The click then
/// follows Settings › Sounds & Haptics › Keyboard Feedback › Sound, as the system keyboard's
/// does, and like any keyboard sound needs Allow Full Access (Apple's custom keyboard guide).
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }

    private struct WeakView {
        weak var view: UIView?
    }

    private var mountedByHushrelay: [WeakView] = []

    /// Records a subview Hushrelay itself mounted (`surface`, `backdrop`, `barEmojiPanel`) so
    /// `unmountHushrelayViews()` removes only those exact views by reference—never any view UIKit
    /// adds inside `UIInputView`.
    func noteHushrelaySubview(_ subview: UIView) {
        mountedByHushrelay.removeAll { $0.view == nil || $0.view === subview }
        mountedByHushrelay.append(WeakView(view: subview))
    }

    func unmountHushrelayViews() {
        for entry in mountedByHushrelay {
            entry.view?.removeFromSuperview()
        }
        mountedByHushrelay.removeAll()
    }
}
