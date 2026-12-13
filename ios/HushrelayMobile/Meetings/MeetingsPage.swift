import SwiftUI

/// Settings › Meetings: Record, and the meetings on this iPhone.
struct MeetingsPage: View {
    @Bindable var controller: MeetingController

    var body: some View {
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
                if !controller.meetings.isEmpty || controller.current != nil {
                    SettingsSectionHeader(title: "Meetings")
                    list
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
                    if let started = controller.recordingStartedAt {
                        Text(timerInterval: started...Date.distantFuture, countsDown: false)
                            .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(HushrelayTheme.textBase)
                    }
                    Text(controller.isInterrupted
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
            let rows = (controller.current.map { [$0] } ?? []) + controller.meetings.filter { $0.id != controller.current?.id }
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
