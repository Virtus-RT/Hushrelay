import SwiftUI

/// The voices told apart in a meeting, as chips: one tap to say "This is me", or to give a voice a name.
/// Names are checked as the Mac checks them: Hushrelay's own labels (You, Speaker 2) are refused.
struct MeetingSpeakerChips: View {
    @Bindable var controller: MeetingController
    let meetingID: String
    let voices: [MeetingVoice]
    @State private var chosen: MeetingVoice?
    @State private var renaming: MeetingVoice?
    @State private var draft = ""
    @State private var refused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(title: "Speakers")
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(voices) { voice in
                                Button { chosen = voice } label: { MeetingSpeakerChip(voice: voice) }
                                    .buttonStyle(.plain)
                                    // Stop labels every line again: a change made meanwhile would be lost.
                                    .disabled(controller.phase == .finishing && controller.current?.id == meetingID)
                                    .accessibilityHint(Text("Say this is you, or give this speaker a name"))
                            }
                        }
                    }
                    Text("Told apart by voice on this iPhone. Voice prints stay in memory while recording and are erased at Stop; only these labels are kept. A line Hushrelay wasn't sure of has no speaker.")
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        .confirmationDialog(
            chosen.map { Text(verbatim: $0.label) } ?? Text(verbatim: ""),
            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
            titleVisibility: .visible,
            presenting: chosen
        ) { voice in
            if voice.isRecorder {
                Button("This isn't me") { controller.markRecorder(nil, in: meetingID) }
            } else {
                Button("This is me") { controller.markRecorder(voice.id, in: meetingID) }
            }
            Button("Rename…") {
                draft = voice.name ?? ""
                refused = false
                renaming = voice
            }
        }
        .alert(
            "Name this speaker",
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { voice in
            TextField("Name", text: $draft)
                .textInputAutocapitalization(.words)
            Button("Save") {
                if !controller.rename(voice.id, in: meetingID, to: draft) {
                    refused = true
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Leave it empty to remove the name.")
        }
        .alert("Choose another name", isPresented: $refused) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("A speaker's name can't be You, Them, Notes or Speaker and a number, and needs a letter or digit.")
        }
    }
}

private struct MeetingSpeakerChip: View {
    let voice: MeetingVoice

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: voice.isRecorder ? "person.fill.checkmark" : "person.wave.2")
                .font(.footnote.weight(.semibold))
            Text(verbatim: "\u{2068}" + voice.label + "\u{2069}")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(HushrelayTheme.textBase)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(HushrelayTheme.bgDeep, in: Capsule())
        .overlay(Capsule().strokeBorder(HushrelayTheme.textMuted.opacity(0.3)))
        .contentShape(Capsule())
    }
}

/// Live chapters, decisions and next steps while a meeting records (Labs › Live meeting notes).
struct MeetingLiveNotesCard: View {
    let notes: MeetingLiveNotes

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Live notes")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.textBase)
                if let status = notes.status {
                    Text(verbatim: status)
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
                if notes.chapters.chapters.isEmpty, notes.decisions.isEmpty, notes.nextSteps.isEmpty, notes.status == nil {
                    Text("Chapters, decisions and next steps appear here every few minutes while Hushrelay is open.")
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
                ForEach(Array(notes.chapters.chapters.enumerated()), id: \.offset) { _, chapter in
                    Text(verbatim: MeetingFormat.duration(ms: chapter.startMs) + "  \u{2068}" + chapter.title + "\u{2069}")
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textBase)
                }
                items("Decisions", notes.decisions)
                items("Next steps", notes.nextSteps.map(\.text))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    @ViewBuilder
    private func items(_ title: LocalizedStringKey, _ texts: [String]) -> some View {
        if !texts.isEmpty {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(HushrelayTheme.textBase)
            ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                Text(verbatim: "• \u{2068}" + text + "\u{2069}")
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textBase)
            }
        }
    }
}
