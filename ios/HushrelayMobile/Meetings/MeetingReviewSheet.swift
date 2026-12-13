import SwiftUI

/// The review sheet for a Hushrelay meeting file (`docs/specs/hushrelay-meeting.md`, "Arrival"):
/// what the meeting is, who made it, its summary and chapters, whether it is already here, and
/// what the file skipped. Nothing changes until Add. Every string from the file is shown
/// verbatim (no Markdown, no links), shortened, in its own direction-isolated run.
struct MeetingReviewSheet: View {
    let result: HushrelayMeetingReadResult
    let controller: MeetingController
    let onClose: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var replace = false
    @State private var outcome: MeetingImport.Outcome?
    @State private var undone = false
    @State private var closed = false

    private static let shownChapters = 12
    private static let shownExamples = 3

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.textBase)
                    .accessibilityAddTraits(.isHeader)
                    .frame(minHeight: 52, alignment: .leading)
                content
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, HushrelayTheme.pageMargin)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(HushrelayTheme.bgDeep.ignoresSafeArea())
        .onDisappear(perform: close)
    }

    private var title: String {
        if case .added = outcome, !undone { return String(localized: "Meeting added") }
        return String(localized: "Meeting from a file")
    }

    @ViewBuilder
    private var content: some View {
        switch result {
        case .refused(let reason):
            paragraph(Self.sentence(for: reason))
            buttons(primary: String(localized: "Done")) { dismiss() }
        case .read(let file):
            if !controller.isEnabled {
                paragraph(String(localized: "Meetings is off in Hushrelay, so this meeting can’t be added. Turn on Meetings, then open the file again."))
                buttons(primary: String(localized: "Done")) { dismiss() }
            } else if undone {
                paragraph(String(localized: "The meeting was taken back out. Your meetings are as they were."))
                buttons(primary: String(localized: "Done")) { dismiss() }
            } else if let outcome {
                confirmation(outcome, file: file)
            } else {
                review(file)
            }
        }
    }

    @ViewBuilder
    private func confirmation(_ outcome: MeetingImport.Outcome, file: HushrelayMeetingFile) -> some View {
        switch outcome {
        case .added(let stored):
            paragraph(Self.confirmation(stored))
            buttons(primary: String(localized: "Done"), { dismiss() }, secondary: String(localized: "Undo")) {
                undone = controller.undoImport()
            }
        case .keptYours:
            paragraph(String(localized: "Already here · kept yours"))
            buttons(primary: String(localized: "Done")) { dismiss() }
        case .failed:
            paragraph(String(localized: "Hushrelay couldn’t save the meeting, so nothing was added. Free some space on this iPhone and open the file again."))
            buttons(primary: String(localized: "Done")) { dismiss() }
        }
    }

    /// Deletes the file's copies once: after Add, or when the sheet goes (Cancel, a refusal, a swipe down).
    private func close() {
        guard !closed else { return }
        closed = true
        onClose()
    }

    // MARK: Review

    @ViewBuilder
    private func review(_ file: HushrelayMeetingFile) -> some View {
        let meeting = file.meeting
        let arrival = MeetingImport(store: controller.store).arrival(of: meeting)

        SettingsCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: HushrelayWordsText.display(meeting.title ?? HushrelayMeetingWriter.fallbackTitle))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.textBase)
                ForEach(Self.facts(file), id: \.self) { line in
                    Text(verbatim: line)
                        .font(.subheadline)
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        if file.isNewerVersion {
            note(String(localized: "Made by a newer Hushrelay. Anything this version doesn’t know is left out."))
        }
        if let summary = meeting.summary {
            SettingsSectionHeader(title: "Summary")
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "\u{2068}" + summary.text + "\u{2069}")
                        .font(.body)
                        .foregroundStyle(HushrelayTheme.textBase)
                        .lineLimit(8)
                    ForEach(Array(summary.decisions.prefix(Self.shownChapters).enumerated()), id: \.offset) { _, decision in
                        Text(verbatim: String(localized: "Decision: \(HushrelayWordsText.display(decision))"))
                            .font(.subheadline)
                            .foregroundStyle(HushrelayTheme.textBase)
                    }
                    ForEach(Array(summary.nextSteps.prefix(Self.shownChapters).enumerated()), id: \.offset) { _, step in
                        Text(verbatim: String(localized: "Next step: \(HushrelayWordsText.display(step.text))")
                            + (step.owner.map { " (\(HushrelayWordsText.display($0)))" } ?? ""))
                            .font(.subheadline)
                            .foregroundStyle(HushrelayTheme.textBase)
                    }
                    if let engine = Self.engineName(meeting.summarizer.engine) {
                        Text(verbatim: String(localized: "Written by \(engine), as the file says. Decisions and next steps are a model’s guesses."))
                            .font(.footnote)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        if !meeting.chapters.isEmpty {
            SettingsSectionHeader(title: "Chapters")
            SettingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(meeting.chapters.prefix(Self.shownChapters).enumerated()), id: \.offset) { _, chapter in
                        Text(verbatim: MeetingFormat.duration(ms: chapter.startMs) + "  " + HushrelayWordsText.display(chapter.title))
                            .font(.subheadline)
                            .foregroundStyle(HushrelayTheme.textBase)
                    }
                    if meeting.chapters.count > Self.shownChapters {
                        Text(verbatim: String(localized: "and \(meeting.chapters.count - Self.shownChapters) more"))
                            .font(.subheadline)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        if !file.skipped.isEmpty {
            SettingsSectionHeader(title: "Left out of the file")
            SettingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Self.skippedLines(file.skipped), id: \.self) { line in
                        Text(verbatim: line)
                            .font(.subheadline)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        switch arrival {
        case .new:
            EmptyView()
        case .alreadyRecorded:
            note(String(localized: "This meeting was recorded on this iPhone, so yours is kept and the file isn’t added."))
        case .alreadyImported:
            SettingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This meeting was added from a file before.")
                        .font(.body)
                        .foregroundStyle(HushrelayTheme.textBase)
                    Picker("Already here", selection: $replace) {
                        Text("Keep mine").tag(false)
                        Text("Replace").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if replace {
                        Text("Replace swaps the whole meeting for the one in this file.")
                            .font(.footnote)
                            .foregroundStyle(HushrelayTheme.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        note(String(localized: "A meeting file holds a transcript and summary of private speech. It isn’t encrypted: whoever has it can read it. Adding keeps the meeting on this iPhone only; the file itself isn’t kept."))
        if arrival == .alreadyRecorded {
            buttons(primary: String(localized: "Done")) { dismiss() }
        } else {
            buttons(primary: String(localized: "Add"), {
                outcome = controller.addImported(file, replace: replace)
                close()
            }, secondary: String(localized: "Cancel")) { dismiss() }
        }
    }

    // MARK: Pieces

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.body)
            .foregroundStyle(HushrelayTheme.textBase)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(HushrelayTheme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A secondary text action and the one primary button, at the end of the row.
    private func buttons(primary: String, _ onPrimary: @escaping () -> Void, secondary: String? = nil, _ onSecondary: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if let secondary {
                Button(secondary, action: onSecondary)
                    .font(.body.weight(.medium))
                    .foregroundStyle(HushrelayTheme.textBase)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
            }
            Button(action: onPrimary) {
                Text(primary)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.textContrast)
                    .padding(.horizontal, 24)
                    .frame(minHeight: 48)
                    .background(HushrelayTheme.bgContrast, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Words

    /// When, how long, and who made it: the start in the recorder's own zone, and in this iPhone's when that differs.
    static func facts(_ file: HushrelayMeetingFile, here: TimeZone = .current) -> [String] {
        let meeting = file.meeting
        let date = Date(timeIntervalSince1970: Double(meeting.start.utcMs) / 1000)
        var lines = [MeetingFormat.start(meeting.start)]
        if here.secondsFromGMT(for: date) != meeting.start.offsetSeconds {
            let formatter = DateFormatter()
            formatter.timeZone = here
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            lines.append(String(localized: "\(formatter.string(from: date)) here"))
        }
        lines.append(MeetingFormat.duration(ms: meeting.durationMs) + " · " + String(localized: "\(meeting.segments.count) lines"))
        var made: [String] = []
        if let kind = meeting.device.kind { made.append(deviceName(kind)) }
        if let model = meeting.device.model { made.append(HushrelayWordsText.display(model)) }
        let claim = [file.madeBy.app, file.madeBy.version].compactMap { $0 }.joined(separator: " ")
        if !claim.isEmpty { made.append(HushrelayWordsText.display(claim)) }
        if !made.isEmpty { lines.append(String(localized: "Made on \(made.joined(separator: ", ")), as the file says")) }
        if meeting.summary == nil { lines.append(String(localized: "No summary")) }
        return lines
    }

    static func deviceName(_ kind: HushrelayMeetingDevice.Kind) -> String {
        switch kind {
        case .mac: "Mac"
        case .windows: "Windows"
        case .linux: "Linux"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        case .android: "Android"
        }
    }

    static func engineName(_ engine: HushrelayMeetingEngine) -> String? {
        switch engine {
        case .appleFoundationModels: "Apple Foundation Models"
        case .geminiNano: "Gemini Nano"
        case .opencode: "OpenCode"
        case .none, .unknown: nil
        }
    }

    /// "Added ‘Roadmap review’ · 42 lines · summary by Apple Foundation Models".
    static func confirmation(_ stored: StoredMeeting) -> String {
        var pieces = [
            String(localized: "Added \(HushrelayWordsText.display(stored.displayTitle))"),
            String(localized: "\(stored.meeting.segments.count) lines"),
        ]
        if stored.meeting.summary != nil, let engine = engineName(stored.meeting.summarizer.engine) {
            pieces.append(String(localized: "summary by \(engine)"))
        }
        return pieces.joined(separator: " · ")
    }

    /// Counts by reason, with the first few places as examples.
    static func skippedLines(_ skipped: [HushrelayMeetingSkip]) -> [String] {
        let grouped = Dictionary(grouping: skipped, by: \.reason)
        return HushrelayMeetingSkipReason.allCases.compactMap { reason in
            guard let entries = grouped[reason] else { return nil }
            let examples = entries.prefix(shownExamples).map { HushrelayWordsText.display($0.path) }.joined(separator: ", ")
            return String(localized: "\(entries.count) \(skippedReason(reason)): \(examples)")
        }
    }

    static func skippedReason(_ reason: HushrelayMeetingSkipReason) -> String {
        switch reason {
        case .badPart: String(localized: "parts of the wrong shape")
        case .badEntry: String(localized: "entries of the wrong shape")
        case .badField: String(localized: "fields of the wrong shape")
        case .unknownField: String(localized: "fields this Hushrelay doesn’t know")
        case .hiddenCharacters: String(localized: "with hidden characters")
        case .noLetters: String(localized: "with no letters or digits")
        case .tooLong: String(localized: "longer than the limit")
        case .badTiming: String(localized: "with times out of order")
        case .duplicate: String(localized: "already in the file")
        case .overLimit: String(localized: "past the file’s limit")
        }
    }

    static func sentence(for refusal: HushrelayMeetingRefusal) -> String {
        switch refusal {
        case .tooLarge: String(localized: "Hushrelay didn’t open this file: it’s larger than 16 MB.")
        case .notUTF8: String(localized: "Hushrelay didn’t open this file: it isn’t text Hushrelay can read.")
        case .empty: String(localized: "Hushrelay didn’t open this file: it’s empty.")
        case .tooDeep: String(localized: "Hushrelay didn’t open this file: it’s nested too deeply to be a meeting file.")
        case .duplicateKey: String(localized: "Hushrelay didn’t open this file: it names the same field twice.")
        case .notJSON: String(localized: "Hushrelay didn’t open this file: it’s damaged or isn’t a meeting file.")
        case .notAnObject, .notHushrelayMeeting: String(localized: "Hushrelay didn’t open this file: it isn’t a Hushrelay meeting file.")
        case .badVersion: String(localized: "Hushrelay didn’t open this file: its version isn’t one Hushrelay understands.")
        case .badMeeting: String(localized: "Hushrelay didn’t open this file: it doesn’t say when the meeting was or how long it ran.")
        }
    }
}
