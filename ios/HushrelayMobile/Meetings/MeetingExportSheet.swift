import SwiftUI

/// Export: what the file holds, said plainly, and the share sheet (AirDrop, Save to Files). With Labs › Export
/// as text and subtitles the person also picks Markdown, text, SRT or WebVTT.
struct MeetingExportSheet: View {
    /// What the sheet offers: the meeting file, or one of the text formats.
    enum Choice: Hashable {
        case meetingFile
        case text(HushrelayMeetingExportFormat)
    }

    let stored: StoredMeeting
    /// Export the transcript as the person reads it: cleaned, or as heard.
    var cleaned = true
    @Environment(\.dismiss) private var dismiss
    @State private var choice = Choice.meetingFile
    @State private var prepared: MeetingExport.Prepared?
    @State private var text: MeetingTextExport?
    @State private var failed = false

    private var choices: [Choice] {
        [.meetingFile] + (MeetingLabs().exportFormats ? MeetingTextExport.formats(stored).map(Choice.text) : [])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Export this meeting as a file")
                        .font(.title3.weight(.semibold))
                    if choices.count > 1 {
                        Picker("Format", selection: $choice) {
                            ForEach(choices, id: \.self) { choice in
                                Text(MeetingExportLabels.name(choice)).tag(choice)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityLabel(Text("Export format"))
                    }
                    Text(MeetingExportLabels.disclosure(choice))
                        .font(.body)
                        .foregroundStyle(HushrelayTheme.textMuted)
                    shareButton
                }
                .padding(HushrelayTheme.pageMargin)
            }
            .background(HushrelayTheme.bgDeep.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .task(id: choice) { prepare() }
        .onDisappear(perform: discard)
    }

    @ViewBuilder
    private var shareButton: some View {
        if failed {
            Text("Hushrelay couldn't make the file. Try again.")
                .foregroundStyle(HushrelayTheme.textMuted)
        } else if let text {
            ShareLink(item: text, preview: SharePreview(text.url.lastPathComponent)) { shareLabel }
        } else if let prepared {
            if !prepared.notExported.isEmpty {
                Text("\(prepared.notExported.count) parts that another Hushrelay couldn't read were left out of the file.")
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
            }
            ShareLink(item: prepared.url) { shareLabel }
        } else {
            ProgressView()
        }
    }

    private var shareLabel: some View {
        Label("Share or save the file", systemImage: "square.and.arrow.up")
            .font(.body.weight(.semibold))
            .foregroundStyle(HushrelayTheme.textContrast)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(HushrelayTheme.bgContrast, in: Capsule())
    }

    private func prepare() {
        discard()
        failed = false
        do {
            switch choice {
            case .meetingFile: prepared = try MeetingExport.prepare(stored)
            case .text(let format): text = try MeetingTextExport.prepare([stored], format: format, cleaned: cleaned).first
            }
        } catch {
            failed = true
        }
    }

    /// The private temporary copy goes when the choice changes or the sheet closes.
    private func discard() {
        if let prepared { MeetingExport.discard(prepared) }
        if let text { MeetingTextExport.discard([text]) }
        prepared = nil
        text = nil
    }
}

/// The words the export sheets show for each format.
enum MeetingExportLabels {
    static func name(_ choice: MeetingExportSheet.Choice) -> String {
        switch choice {
        case .meetingFile: String(localized: "Hushrelay meeting file")
        case .text(let format): name(format)
        }
    }

    static func name(_ format: HushrelayMeetingExportFormat) -> String {
        switch format {
        case .markdown: String(localized: "Markdown")
        case .text: String(localized: "Plain text")
        case .textTimestamps: String(localized: "Text with timestamps")
        case .textSpeakers: String(localized: "Text with speakers")
        case .srt: String(localized: "SRT subtitles")
        case .vtt: String(localized: "WebVTT subtitles")
        }
    }

    static func disclosure(_ choice: MeetingExportSheet.Choice) -> String {
        switch choice {
        case .meetingFile:
            String(localized: "The file holds the transcript, as heard and cleaned, the summary with its decisions and next steps, and the chapters. It holds no audio. It is not encrypted: whoever has the file can read it. Hushrelay sends it nowhere; you choose where it goes.")
        case .text:
            String(localized: "The file holds the transcript as you read it here, and in Markdown also the summary, bookmarks and chapters. It holds no audio and is not encrypted: whoever has the file can read it. Hushrelay sends it nowhere; you choose where it goes.")
        }
    }
}
