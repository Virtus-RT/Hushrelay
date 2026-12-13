import SwiftUI

/// One meeting: its summary, decisions and next steps, chapters and transcript, and Export.
struct MeetingDetailView: View {
    @Bindable var controller: MeetingController
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var showCleaned = true
    @State private var exporting = false
    @State private var confirmingDelete = false

    private var stored: StoredMeeting? {
        controller.current?.id == id ? controller.current : controller.meetings.first { $0.id == id }
    }

    var body: some View {
        SettingsPageScaffold(title: "Meeting") {
            if let stored {
                header(stored)
                let voices = MeetingVoices.shown(stored)
                if !voices.isEmpty {
                    MeetingSpeakerChips(controller: controller, meetingID: id, voices: voices)
                }
                if controller.current?.id == id, let live = controller.live {
                    MeetingLiveNotesCard(notes: live)
                }
                summary(stored)
                if !stored.moments.isEmpty { moments(stored) }
                if !stored.meeting.chapters.isEmpty { chapters(stored.meeting.chapters) }
                transcript(stored)
                actions(stored)
            }
        }
        .sheet(isPresented: $exporting) {
            if let stored { MeetingExportSheet(stored: stored) }
        }
        .confirmationDialog("Delete this meeting?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                controller.delete(id)
                dismiss()
            }
        } message: {
            Text("The transcript and summary are removed from this iPhone. A file you exported isn't touched.")
        }
    }

    // MARK: Parts

    private func header(_ stored: StoredMeeting) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: isolated(stored.displayTitle))
                .font(.title3.weight(.semibold))
                .foregroundStyle(HushrelayTheme.textBase)
            Text(verbatim: MeetingFormat.subtitle(stored) + " · " + String(localized: "\(stored.meeting.segments.count) lines"))
                .font(.subheadline)
                .foregroundStyle(HushrelayTheme.textMuted)
            if stored.status == .interrupted {
                Text("This meeting was cut short. The lines heard before that are kept.")
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
            }
            if !stored.people.isEmpty {
                Text(verbatim: String(localized: "Invited: \(stored.people.map(isolated).joined(separator: ", "))"))
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
                Text("From your calendar. Kept on this iPhone and never in an exported file.")
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func summary(_ stored: StoredMeeting) -> some View {
        if let summary = stored.meeting.summary {
            SettingsSectionHeader(title: "Summary")
            SettingsCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: isolated(summary.text))
                        .font(.body)
                        .foregroundStyle(HushrelayTheme.textBase)
                    if !summary.decisions.isEmpty {
                        list("Decisions", summary.decisions.map { ($0, nil) })
                    }
                    if !summary.nextSteps.isEmpty {
                        list("Next steps", summary.nextSteps.map { ($0.text, $0.owner) })
                    }
                    Text("Written on this iPhone by Apple's on-device model. Decisions and next steps are its guesses from what was said: check them before relying on them.")
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        } else if stored.status == .queued {
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    if controller.summarizingID == id {
                        ProgressView(value: controller.summaryProgress)
                        Text("Writing the summary on this iPhone…")
                            .font(.subheadline)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    } else {
                        Text("The transcript is saved. The summary is written on this iPhone while Hushrelay is open.")
                            .font(.subheadline)
                            .foregroundStyle(HushrelayTheme.textMuted)
                        Button("Write the summary now") { Task { await controller.summarizeAgain(id) } }
                            .disabled(controller.summarizingID != nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        } else if stored.status == .complete || stored.status == .interrupted {
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: stored.summaryNote ?? String(localized: "No summary. This meeting is a transcript."))
                        .font(.subheadline)
                        .foregroundStyle(HushrelayTheme.textMuted)
                    if MeetingSummaryAvailability.unavailableReason(language: nil) == nil, !stored.meeting.segments.isEmpty {
                        Button("Summarize on this iPhone") { Task { await controller.summarizeAgain(id) } }
                            .disabled(controller.summarizingID != nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
    }

    private func list(_ title: LocalizedStringKey, _ items: [(String, String?)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HushrelayTheme.textBase)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "•")
                    Text(verbatim: isolated(item.0) + (item.1.map { " (\(isolated($0)))" } ?? ""))
                }
                .font(.body)
                .foregroundStyle(HushrelayTheme.textBase)
            }
        }
    }

    /// Each bookmarked moment with the line it points at.
    private func moments(_ stored: StoredMeeting) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(title: "Bookmarks")
            SettingsCard {
                ForEach(Array(stored.moments.enumerated()), id: \.offset) { index, moment in
                    if index > 0 { SettingsDivider() }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "bookmark.fill")
                            .font(.footnote)
                            .foregroundStyle(HushrelayTheme.textMuted)
                        Text(verbatim: MeetingFormat.duration(ms: moment.atMs))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(HushrelayTheme.textMuted)
                        Text(verbatim: momentLine(moment, in: stored.meeting.segments))
                            .font(.body)
                            .foregroundStyle(HushrelayTheme.textBase)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private func momentLine(_ moment: MeetingMoment, in segments: [HushrelayMeetingSegment]) -> String {
        guard let index = MeetingMoments.lineIndex(at: moment.atMs, in: segments) else {
            return String(localized: "Before anyone spoke")
        }
        let segment = segments[index]
        return isolated(segment.cleaned.isEmpty ? segment.text : segment.cleaned)
    }

    private func chapters(_ chapters: [HushrelayMeetingChapter]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(title: "Chapters")
            SettingsCard {
                ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                    if index > 0 { SettingsDivider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: MeetingFormat.duration(ms: chapter.startMs) + "  " + isolated(chapter.title))
                            .font(.body)
                            .foregroundStyle(HushrelayTheme.textBase)
                        if !chapter.summary.isEmpty {
                            Text(verbatim: isolated(chapter.summary))
                                .font(.subheadline)
                                .foregroundStyle(HushrelayTheme.textMuted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    @ViewBuilder
    private func transcript(_ stored: StoredMeeting) -> some View {
        let meeting = stored.meeting
        let labels = Dictionary(uniqueKeysWithValues: MeetingVoices.shown(stored).map { ($0.id, $0.label) })
        if !meeting.segments.isEmpty {
            SettingsSectionHeader(title: "Transcript")
            Picker("Transcript", selection: $showCleaned) {
                Text("Cleaned").tag(true)
                Text("As heard").tag(false)
            }
            .pickerStyle(.segmented)
            SettingsCard {
                ForEach(Array(meeting.segments.enumerated()), id: \.offset) { index, segment in
                    if index > 0 { SettingsDivider() }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: MeetingFormat.duration(ms: segment.startMs))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(HushrelayTheme.textMuted)
                        VStack(alignment: .leading, spacing: 2) {
                            if let label = segment.speaker.flatMap({ labels[$0] }) {
                                Text(verbatim: isolated(label))
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(HushrelayTheme.textMuted)
                            }
                            Text(verbatim: isolated(showCleaned && !segment.cleaned.isEmpty ? segment.cleaned : segment.text))
                                .font(.body)
                                .foregroundStyle(HushrelayTheme.textBase)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private func actions(_ stored: StoredMeeting) -> some View {
        SettingsCard {
            Button { exporting = true } label: {
                SettingsLinkLabel(title: String(localized: "Export meeting file"), icon: "square.and.arrow.up", trailingIcon: "arrow.up.right")
            }
            .buttonStyle(.plain)
            .disabled(stored.meeting.segments.isEmpty || stored.status == .recording || stored.status == .processing || stored.status == .queued)
            SettingsDivider(leading: 50)
            Button(role: .destructive) { confirmingDelete = true } label: {
                SettingsLinkLabel(title: String(localized: "Delete meeting"), icon: "trash", trailingIcon: "chevron.right")
            }
            .buttonStyle(.plain)
            .disabled(stored.status == .recording || stored.status == .processing || controller.summarizingID == id)
        }
    }

    /// Each string in its own direction-isolated run, so a right-to-left line can't reorder the labels around it.
    private func isolated(_ text: String) -> String {
        "\u{2068}" + text + "\u{2069}"
    }
}

/// Export: what the file holds, said plainly, and the share sheet (AirDrop, Save to Files).
private struct MeetingExportSheet: View {
    let stored: StoredMeeting
    @Environment(\.dismiss) private var dismiss
    @State private var prepared: MeetingExport.Prepared?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Export this meeting as a file")
                    .font(.title3.weight(.semibold))
                Text("The file holds the transcript, as heard and cleaned, the summary with its decisions and next steps, and the chapters. It holds no audio. It is not encrypted: whoever has the file can read it. Hushrelay sends it nowhere; you choose where it goes.")
                    .font(.body)
                    .foregroundStyle(HushrelayTheme.textMuted)
                if let prepared {
                    if !prepared.notExported.isEmpty {
                        Text("\(prepared.notExported.count) parts that another Hushrelay couldn't read were left out of the file.")
                            .font(.footnote)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                    ShareLink(item: prepared.url) {
                        Label("Share or save the file", systemImage: "square.and.arrow.up")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(HushrelayTheme.textContrast)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(HushrelayTheme.bgContrast, in: Capsule())
                    }
                } else if failed {
                    Text("Hushrelay couldn't make the file. Try again.")
                        .foregroundStyle(HushrelayTheme.textMuted)
                } else {
                    ProgressView()
                }
                Spacer()
            }
            .padding(HushrelayTheme.pageMargin)
            .background(HushrelayTheme.bgDeep.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .task {
            do { prepared = try MeetingExport.prepare(stored) } catch { failed = true }
        }
        .onDisappear {
            if let prepared { MeetingExport.discard(prepared) }
        }
    }
}
