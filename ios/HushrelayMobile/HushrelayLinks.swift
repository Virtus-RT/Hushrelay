import SafariServices
import UIKit

/// Hushrelay's web pages for the iPhone app.
enum HushrelayLinks {
    static let site = URL(string: "https://virtusrt.ai/hushrelay")!
    static let privacyPolicy = site.appending(path: "privacy")
    static let support = site.appending(path: "iphone")
    static let appStoreReview = URL(string: "itms-apps://itunes.apple.com/app/id6836837368?action=write-review")!
}

/// Opens a web page in Safari inside Hushrelay (`SFSafariViewController`), over whatever is showing.
@MainActor
enum SafariSheet {
    static func present(_ url: URL) {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        let controller = SFSafariViewController(url: url)
        controller.overrideUserInterfaceStyle = .dark
        top.present(controller, animated: true)
    }
}
