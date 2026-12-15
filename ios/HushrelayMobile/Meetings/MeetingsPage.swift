import SwiftUI

/// Settings › Meetings: Record, and the meetings on this iPhone.
struct MeetingsPage: View {
    @Bindable var controller: MeetingController
    /// Labs › Search meetings: what is typed in the search field.
    @State private var query = ""
    /// Labs › Tags and bookmark labels: the tag the list shows.
    @State private var tag: String?
    @State private var exportingMany = false

    var body: some View {
        page
            .modifier(MeetingSearchField(query: $query, isOn: MeetingLabs().search))
            .sheet(isPresented: $exportingMany) { MeetingBulkExportSheet(meetings: controller.meetings) }
    }

    /// The tag the list filters by. A filter chosen before the lab was turned off filters nothing, and neither
    /// does a tag no meeting has any more: its chip is gone, so nothing could clear it and the list would be empty.
    private var activeTag: String? {
        MeetingLabs().tags ? HushrelayMeetingTags.filter(tag, in: controller.meetings.map(\.meeting)) : nil
    }

    private var searching: Bool {
        MeetingLabs().search && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var page: some View {
        SettingsPageScaffold(title: "Meetings") {
            SettingsCard {
                SettingsToggleRow(
                    title: String(localized: "Meetings"),
                    detail: String(localized: "Record, transcribe and summarize meetings on this iPhone."),
                    isOn: $controller.isEnabled
                )
            }
            if controller.isEnabled {
                SettingsCard {
                    SettingsToggleRow(
                        title: String(localized: "Use Calendar"),
                        detail: String(localized: "Name a meeting after the calendar event happening now, and use the invitees' first names as hints for names. They stay on this iPhone and are never in an exported file."),
                        isOn: Binding(
                            get: { controller.usesCalendar },
                            set: { on in Task { await controller.setUsesCalendar(on) } }
                        )
                    )
                }
                recordCard
                if controller.showsLiveTranscript, controller.phase == .recording, let current = controller.current {
                    MeetingLiveTranscriptCard(stored: current, waitingTurns: controller.waitingTurns, isPaused: controller.pause.isPaused)
                }
                MeetingMediaImportCard(importer: .shared)
                if let live = controller.live, controller.phase == .recording {
                    MeetingLiveNotesCard(notes: live)
                }
                if let notice = controller.notice {
                    Text(verbatim: notice)
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                        .padding(.horizontal, 16)
                }
                disclosure
                if searching {
                    MeetingSearchResults(controller: controller, query: query)
                } else if !controller.meetings.isEmpty || controller.current != nil {
                    SettingsSectionHeader(title: "Meetings")
                    let tags = MeetingLabs().tags ? HushrelayMeetingTags.all(in: controller.meetings.map(\.meeting)) : []
                    if !tags.isEmpty {
                        MeetingTagFilter(tags: tags, selected: Binding(get: { activeTag }, set: { tag = $0 }))
                    }
                    list
                    if MeetingLabs().exportFormats, controller.meetings.contains(where: { $0.status == .complete }) {
                        SettingsCard {
                            Button { exportingMany = true } label: {
                                SettingsLinkLabel(title: String(localized: "Export meetings…"), icon: "square.and.arrow.up.on.square", trailingIcon: "chevron.right")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let added = controller.undoableImport {
                    SettingsCard {
                        Button { controller.undoImport() } label: {
                            SettingsLinkLabel(
                                title: String(localized: "Undo adding \(HushrelayWordsText.display(added.displayTitle))"),
                                icon: "arrow.uturn.backward",
                                trailingIcon: "chevron.right"
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(controller.summarizingID == added.id)
                    }
                }
            }
        }
        .task { controller.load() }
    }

    private var recordCard: some View {
        SettingsCard {
            VStack(spacing: 14) {
                switch controller.phase {
                case .idle:
                    recordButton(title: "Record", icon: "record.circle") { Task { await controller.start() } }
                case .preparing(let detail):
                    ProgressView()
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(HushrelayTheme.textMuted)
                case .recording:
                    if let clock = controller.clock {
                        Text(timerInterval: clock.countsFrom...Date.distantFuture, pauseTime: clock.pausedSince, countsDown: false)
                            .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(HushrelayTheme.textBase)
                    }
                    Text(controller.pause.byHand
                        ? "Paused. The microphone is off and nothing is heard until you resume."
                        : controller.isInterrupted
                        ? "Paused: a call or another app has the microphone. Recording continues when it lets go."
                        : "Recording. Speech becomes text on this iPhone as you go.")
                        .font(.subheadline)
                        .foregroundStyle(HushrelayTheme.textMuted)
                        .multilineTextAlignment(.center)
                    if let input = controller.inputName {
                        Text("Microphone: \(input)")
                            .font(.footnote)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                    let moments = controller.current?.moments.count ?? 0
                    Button { controller.bookmark() } label: {
                        Label(
                            moments == 0 ? String(localized: "Bookmark this moment") : String(localized: "Bookmark this moment (\(moments))"),
                            systemImage: "bookmark"
                        )
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    if controller.canPause {
                        pauseButton
                    }
                    recordButton(title: "Stop", icon: "stop.fill") { Task { await controller.stop() } }
                case .finishing:
                    ProgressView()
                    Text("Writing the transcript on this iPhone…")
                        .font(.subheadline)
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(16)
        }
    }

    /// Resume also tries a microphone a call let go of without saying so.
    private var pauseButton: some View {
        let paused = controller.pause.isPaused
        return Button {
            if paused { controller.resumeByHand() } else { controller.pauseByHand() }
        } label: {
            Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(paused ? Text("Resume meeting") : Text("Pause meeting"))
    }

    private func recordButton(title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(HushrelayTheme.textContrast)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(HushrelayTheme.bgContrast, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// What a meeting does and doesn't hear, and where it goes.
    private var disclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hushrelay records with this iPhone's own microphone, so it hears the people in the room as one voice. Put the iPhone where everyone can be heard. AirPods and other Bluetooth headsets aren't used as the microphone, since they would hear only the person wearing them.")
            Text("It can't record calls. A phone or FaceTime call on this iPhone pauses the recording, and other apps' call audio isn't available to it.")
            Text("Speech is turned into text on this iPhone and the audio is deleted as each part is transcribed. Summaries are written by Apple's on-device model where this iPhone has Apple Intelligence, while Hushrelay is open; otherwise a meeting is a transcript. Nothing is sent anywhere.")
        }
        .font(.footnote)
        .foregroundStyle(HushrelayTheme.textMuted)
        .padding(.horizontal, 16)
    }

    private var list: some View {
        SettingsCard {
            let all = (controller.current.map { [$0] } ?? []) + controller.meetings.filter { $0.id != controller.current?.id }
            let rows = activeTag.map { tag in all.filter { HushrelayMeetingTags.has($0.meeting, tag: tag) } } ?? all
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, stored in
                if index > 0 { SettingsDivider() }
                NavigationLink {
                    MeetingDetailView(controller: controller, id: stored.id)
                } label: {
                    MeetingRow(stored: stored, summarizing: controller.summarizingID == stored.id)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct MeetingRow: View {
    let stored: StoredMeeting
    let summarizing: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: stored.displayTitle)
                    .font(.body)
                    .foregroundStyle(HushrelayTheme.textBase)
                    .lineLimit(1)
                Text(verbatim: MeetingFormat.subtitle(stored, summarizing: summarizing))
                    .font(.subheadline)
                    .foregroundStyle(HushrelayTheme.textMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HushrelayTheme.textMuted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }
}

/// How a meeting is shown: its start in the zone it was recorded in, its length, and where it is.
nonisolated enum MeetingFormat {
    static func subtitle(_ stored: StoredMeeting, summarizing: Bool = false) -> String {
        var parts = [start(stored.meeting.start)]
        switch stored.status {
        case .recording: parts.append(String(localized: "Recording"))
        case .processing: parts.append(String(localized: "Writing the transcript"))
        case .queued: parts.append(summarizing ? String(localized: "Writing the summary") : String(localized: "Summary to write"))
        case .interrupted: parts.append(String(localized: "Cut short"))
        case .complete: parts.append(duration(ms: stored.meeting.durationMs))
        }
        if stored.imported { parts.append(String(localized: "Added from a file")) }
        if stored.fromMedia { parts.append(String(localized: "Transcribed from a file")) }
        return parts.joined(separator: " · ")
    }

    static func start(_ start: HushrelayMeetingStart) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: start.offsetSeconds) ?? .gmt
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: Double(start.utcMs) / 1000))
    }

    static func duration(ms: Int) -> String {
        let seconds = ms / 1000
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Labs › Search meetings: a search field in the navigation bar, only while the lab is on.
private struct MeetingSearchField: ViewModifier {
    @Binding var query: String
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.searchable(text: $query, prompt: Text("Titles, summaries, transcripts, speakers, tags"))
        } else {
            content
        }
    }
}

/// The meetings that hold the query, each with the words around its first match, the match in bold.
private struct MeetingSearchResults: View {
    @Bindable var controller: MeetingController
    let query: String

    var body: some View {
        let results = MeetingSearch.results(controller.meetings, query: query)
        if results.isEmpty {
            Text("No meeting holds these words.")
                .font(.subheadline)
                .foregroundStyle(HushrelayTheme.textMuted)
                .padding(.horizontal, 16)
        } else {
            SettingsSectionHeader(title: "Results")
            SettingsCard {
                ForEach(Array(results.enumerated()), id: \.element.0.id) { index, result in
                    if index > 0 { SettingsDivider() }
                    NavigationLink {
                        MeetingDetailView(controller: controller, id: result.0.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: result.0.displayTitle)
                                .font(.body)
                                .foregroundStyle(HushrelayTheme.textBase)
                                .lineLimit(1)
                            Text(Self.highlighted(result.1))
                                .font(.subheadline)
                                .foregroundStyle(HushrelayTheme.textMuted)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Where it matched, then the text with each match bold, in its own direction-isolated run.
    static func highlighted(_ match: MeetingSearch.Match) -> AttributedString {
        let place = switch match.field {
        case .title: String(localized: "Title")
        case .summary: String(localized: "Summary")
        case .transcript: match.atMs.map { MeetingFormat.duration(ms: $0) } ?? String(localized: "Transcript")
        case .speaker: String(localized: "Speaker")
        case .tag: String(localized: "Tag")
        }
        var text = AttributedString(match.text)
        for range in match.ranges {
            guard let lower = AttributedString.Index(range.lowerBound, within: text),
                  let upper = AttributedString.Index(range.upperBound, within: text) else { continue }
            text[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            text[lower..<upper].foregroundColor = HushrelayTheme.textBase
        }
        return AttributedString(place + " · \u{2068}") + text + AttributedString("\u{2069}")
    }
}
