import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share to Hushrelay from Voice Memos, Files and other apps: up to 20 audio or video files are handed
/// to the app through the App Group (`MeetingMediaHandoff`) and transcribed there the next time it is
/// open. The extension never transcribes and never loads a speech model (an extension has about
/// 120 MB of memory); it only moves the files the system gives it, without reading them into memory.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.providers = Self.mediaProviders(in: extensionContext?.inputItems ?? [])
        model.finish = { [weak self] added in
            if added {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        host.overrideUserInterfaceStyle = .dark
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private static func mediaProviders(in items: [Any]) -> [ShareModel.Provider] {
        items.compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] }
            .compactMap { provider in
                for identifier in provider.registeredTypeIdentifiers {
                    if let kind = MeetingMediaKind.of(UTType(identifier)) {
                        return ShareModel.Provider(provider: provider, typeIdentifier: identifier, kind: kind)
                    }
                }
                return nil
            }
    }
}

@MainActor
@Observable
final class ShareModel {
    struct Provider {
        let provider: NSItemProvider
        let typeIdentifier: String
        let kind: MeetingMediaKind
    }

    enum Stage: Equatable {
        case ready
        case adding
        case added(Int)
        case failed
    }

    var providers: [Provider] = []
    var stage = Stage.ready
    var finish: (Bool) -> Void = { _ in }

    var isEnabled: Bool { MeetingMediaImportSettings().isEnabled }
    var accepted: [Provider] { Array(providers.prefix(MeetingMediaHandoff.maxFiles)) }
    var leftOut: Int { max(0, providers.count - MeetingMediaHandoff.maxFiles) }

    func add() async {
        guard let handoff = MeetingMediaHandoff.shared else {
            stage = .failed
            return
        }
        stage = .adding
        var added = 0
        for entry in accepted where await Self.stage(entry, in: handoff) {
            added += 1
        }
        stage = added > 0 ? .added(added) : .failed
    }

    /// The system's temporary file is moved (not read) into the hand-off before the callback returns.
    private static func stage(_ entry: Provider, in handoff: MeetingMediaHandoff) async -> Bool {
        let name = entry.provider.suggestedName
        let kind = entry.kind
        return await withCheckedContinuation { continuation in
            _ = entry.provider.loadFileRepresentation(forTypeIdentifier: entry.typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: false)
                    return
                }
                let staged = (try? handoff.stage(url, name: name, kind: kind, source: .share, move: true))
                    ?? (try? handoff.stage(url, name: name, kind: kind, source: .share, move: false))
                continuation.resume(returning: staged != nil)
            }
        }
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                content
                Spacer(minLength: 0)
            }
            .padding(.horizontal, HushrelayTheme.pageMargin)
            .padding(.top, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HushrelayTheme.bgDeep.ignoresSafeArea())
            .navigationTitle(String(localized: "Transcribe with Hushrelay"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.stage == .ready || model.stage == .failed || !model.isEnabled {
                        Button(String(localized: "Cancel")) { model.finish(false) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !model.isEnabled {
            paragraph(String(localized: "Turn on Settings › Labs › Import audio and video in Hushrelay, then share the files again."))
            primary(String(localized: "Done")) { model.finish(false) }
        } else if model.providers.isEmpty {
            paragraph(String(localized: "There's no audio or video here for Hushrelay to transcribe."))
            primary(String(localized: "Done")) { model.finish(false) }
        } else {
            switch model.stage {
            case .ready:
                paragraph(model.accepted.count == 1
                    ? String(localized: "Hushrelay will transcribe this file on your iPhone the next time you open it. Its sound isn't kept.")
                    : String(localized: "Hushrelay will transcribe these \(model.accepted.count) files on your iPhone the next time you open it. Their sound isn't kept."))
                if model.leftOut > 0 {
                    note(String(localized: "Only \(MeetingMediaHandoff.maxFiles) files can be shared at once, so \(model.leftOut) were left out."))
                }
                note(String(localized: "Only transcribe recordings you're allowed to. If other people can be heard, make sure they agreed to be recorded and transcribed."))
                primary(String(localized: "Add to Hushrelay")) { Task { await model.add() } }
            case .adding:
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(String(localized: "Adding files to Hushrelay"))
            case .added(let count):
                paragraph(count == 1
                    ? String(localized: "Added. Open Hushrelay to transcribe it.")
                    : String(localized: "Added \(count) files. Open Hushrelay to transcribe them."))
                primary(String(localized: "Done")) { model.finish(true) }
            case .failed:
                paragraph(String(localized: "Hushrelay couldn't take these files. Free some space on this iPhone, then try again."))
                primary(String(localized: "Done")) { model.finish(false) }
            }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.body)
            .foregroundStyle(HushrelayTheme.textBase)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(HushrelayTheme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(HushrelayTheme.textContrast)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(HushrelayTheme.bgContrast, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
