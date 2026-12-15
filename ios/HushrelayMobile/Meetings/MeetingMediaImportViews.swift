import SwiftUI
import UniformTypeIdentifiers

/// Labs › Import audio and video, on the Meetings page: pick files, and how the import is going.
struct MeetingMediaImportCard: View {
    @Bindable var importer: MeetingMediaImporter
    @State private var picking = false

    var body: some View {
        if importer.isEnabled {
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    if let current = importer.current {
                        running(current)
                    } else {
                        Button { picking = true } label: {
                            Label(String(localized: "Import audio or video…"), systemImage: "square.and.arrow.down")
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityHint(String(localized: "Pick audio or video files to transcribe on this iPhone."))
                    }
                    ForEach(importer.problems, id: \.self) { line in
                        Text(verbatim: line)
                            .font(.footnote)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                    if !importer.problems.isEmpty, importer.current == nil {
                        Button(String(localized: "Clear")) { importer.clearProblems() }
                            .font(.footnote.weight(.medium))
                            .frame(minHeight: 44)
                            .accessibilityLabel(String(localized: "Clear import messages"))
                    }
                    MeetingMediaConsentText()
                }
                .padding(16)
            }
            .fileImporter(
                isPresented: $picking,
                allowedContentTypes: MeetingMediaKind.contentTypes,
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result { importer.picked(urls) }
            }
        }
    }

    @ViewBuilder
    private func running(_ current: MeetingMediaQueue.Entry) -> some View {
        Text(verbatim: HushrelayWordsText.display(current.name))
            .font(.body.weight(.semibold))
            .foregroundStyle(HushrelayTheme.textBase)
            .lineLimit(2)
        ProgressView(value: importer.progress)
            .accessibilityLabel(String(localized: "Transcribing \(HushrelayWordsText.display(current.name))"))
            .accessibilityValue(Text(importer.progress, format: .percent.precision(.fractionLength(0))))
        let waiting = max(0, importer.queue.count - 1)
        Text(waiting == 0
            ? String(localized: "Transcribing on this iPhone. Dictation and meetings go first.")
            : String(localized: "Transcribing on this iPhone, \(waiting) more waiting. Dictation and meetings go first."))
            .font(.footnote)
            .foregroundStyle(HushrelayTheme.textMuted)
        Button(role: .destructive) { importer.stopAll() } label: {
            Text(String(localized: "Stop importing"))
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityHint(String(localized: "Stops this file and drops the files waiting."))
    }
}

/// The consent line, wherever files are chosen for transcription.
struct MeetingMediaConsentText: View {
    var body: some View {
        Text("Only transcribe recordings you're allowed to. If other people can be heard, make sure they agreed to be recorded and transcribed.")
            .font(.footnote)
            .foregroundStyle(HushrelayTheme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Before any file is transcribed: which files, what happens to them, and the consent line.
/// With the lab or Meetings off, says how to turn it on instead.
struct MeetingMediaReviewSheet: View {
    let importer: MeetingMediaImporter
    let review: MeetingMediaImporter.Review?

    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(review == nil ? String(localized: "Can't transcribe this file") : String(localized: "Transcribe on this iPhone"))
                    .font(.title.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.textBase)
                    .accessibilityAddTraits(.isHeader)
                    .frame(minHeight: 52, alignment: .leading)
                if let review {
                    files(review)
                    Text("Each file is read where it is and transcribed on this iPhone. Its sound isn't kept, and a video gives only its sound. Nothing is sent anywhere.")
                        .font(.body)
                        .foregroundStyle(HushrelayTheme.textBase)
                    MeetingMediaConsentText()
                    buttons(review)
                } else {
                    Text("Turn on Settings › Labs › Import audio and video in Hushrelay, with Meetings on, then open the file again.")
                        .font(.body)
                        .foregroundStyle(HushrelayTheme.textBase)
                    primaryButton(String(localized: "Done")) { dismiss() }
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, HushrelayTheme.pageMargin)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(HushrelayTheme.bgDeep.ignoresSafeArea())
        .onDisappear {
            if let review, !confirmed { importer.cancel(review) }
        }
    }

    private func files(_ review: MeetingMediaImporter.Review) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(review.entries) { entry in
                    Label {
                        Text(verbatim: HushrelayWordsText.display(entry.name))
                            .foregroundStyle(HushrelayTheme.textBase)
                            .lineLimit(2)
                    } icon: {
                        Image(systemName: entry.kind == .video ? "film" : "waveform")
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(entry.kind == .video
                        ? String(localized: "Video: \(HushrelayWordsText.display(entry.name))")
                        : String(localized: "Audio: \(HushrelayWordsText.display(entry.name))"))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func buttons(_ review: MeetingMediaImporter.Review) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(String(localized: "Cancel")) { dismiss() }
                .font(.body.weight(.medium))
                .foregroundStyle(HushrelayTheme.textBase)
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
            primaryButton(review.entries.count == 1
                ? String(localized: "Transcribe")
                : String(localized: "Transcribe \(review.entries.count) files")) {
                confirmed = true
                importer.confirm(review)
                dismiss()
            }
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(HushrelayTheme.textContrast)
                .padding(.horizontal, 24)
                .frame(minHeight: 48)
                .background(HushrelayTheme.bgContrast, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
