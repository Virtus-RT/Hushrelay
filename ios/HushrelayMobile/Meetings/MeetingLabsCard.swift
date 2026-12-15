import SwiftUI
import UniformTypeIdentifiers

/// Settings › Labs › Meetings: export formats, search, tags and bookmark labels, and Markdown saved to a
/// folder. Each is off until turned on.
struct MeetingLibraryLabsCard: View {
    @State private var revision = 0
    @State private var choosingFolder = false
    @State private var folderProblem: String?

    private func binding(_ get: @escaping () -> Bool, _ set: @escaping (Bool) -> Void) -> Binding<Bool> {
        Binding(
            get: {
                _ = revision
                return get()
            },
            set: { value in
                set(value)
                revision += 1
            }
        )
    }

    var body: some View {
        SettingsCard {
            SettingsToggleRow(
                title: String(localized: "Export as text and subtitles"),
                detail: String(localized: "Export a meeting, or several at once, as Markdown, plain text, text with timestamps or speakers, SRT or WebVTT. Every Hushrelay writes the same file for the same meeting."),
                isOn: binding({ MeetingLabs().exportFormats }, { MeetingLabs().exportFormats = $0 })
            )
            SettingsDivider()
            SettingsToggleRow(
                title: String(localized: "Search meetings"),
                detail: String(localized: "Search titles, summaries, transcripts, speakers and tags in Hushrelay. Nothing is added to the iPhone's search or Spotlight."),
                isOn: binding({ MeetingLabs().search }, { MeetingLabs().search = $0 })
            )
            SettingsDivider()
            SettingsToggleRow(
                title: String(localized: "Tags and bookmark labels"),
                detail: String(localized: "Tag meetings, show only the meetings with a tag, and label bookmarks. Tags and labels travel with the meeting when you export it."),
                isOn: binding({ MeetingLabs().tags }, { MeetingLabs().tags = $0 })
            )
            SettingsDivider()
            SettingsToggleRow(
                title: String(localized: "Save Markdown to a folder"),
                detail: String(localized: "Each finished meeting is saved as Markdown in a folder you choose in Files, and saved again when it changes. Hushrelay never deletes a file there."),
                isOn: binding({ MeetingLabs().autoExport }, { MeetingLabs().autoExport = $0 })
            )
            if MeetingLabs().autoExport {
                let _ = revision
                SettingsDivider()
                Button { choosingFolder = true } label: {
                    SettingsLinkLabel(
                        title: MeetingAutoExport().folderName.map { String(localized: "Folder: \($0)") } ?? String(localized: "Choose a folder…"),
                        icon: "folder",
                        trailingIcon: "chevron.right"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Choose the folder finished meetings are saved in"))
                if let folderProblem {
                    Text(verbatim: folderProblem)
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            folderProblem = nil
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try MeetingAutoExport().choose(url)
            } catch {
                folderProblem = String(localized: "Hushrelay can't keep this folder. Choose another one.")
            }
            revision += 1
        }
    }
}
