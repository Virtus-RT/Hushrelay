import SwiftUI

/// Labs › Live transcript: the lines heard so far, on the Meetings page while a meeting records. A
/// line appears once its turn is transcribed, after a pause in speech, so the card says when it is
/// behind. It lives only in Hushrelay: the Lock Screen and the Live Activity never show what was said.
struct MeetingLiveTranscriptCard: View {
    let stored: StoredMeeting
    /// Turns recorded and not yet transcribed.
    let waitingTurns: Int
    let isPaused: Bool

    var body: some View {
        let labels = Dictionary(uniqueKeysWithValues: MeetingVoices.shown(stored).map { ($0.id, $0.label) })
        // A line of only fillers has an empty cleaned line and nothing to show.
        let lines = stored.meeting.segments.filter { !$0.cleaned.isEmpty }
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Live transcript")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.textBase)
                    .accessibilityAddTraits(.isHeader)
                Text(MeetingLiveTranscriptStatus(waitingTurns: waitingTurns, isPaused: isPaused).text)
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
                    .accessibilityAddTraits(.updatesFrequently)
                if !lines.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { _, segment in
                                line(segment, label: segment.speaker.flatMap { labels[$0] })
                            }
                        }
                    }
                    .defaultScrollAnchor(.bottom, for: .sizeChanges)
                    .defaultScrollAnchor(.bottom)
                    .frame(maxHeight: 260)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    private func line(_ segment: HushrelayMeetingSegment, label: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: MeetingFormat.duration(ms: segment.startMs))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(HushrelayTheme.textMuted)
            VStack(alignment: .leading, spacing: 2) {
                if let label {
                    Text(verbatim: isolated(label))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HushrelayTheme.textMuted)
                }
                Text(verbatim: isolated(segment.cleaned))
                    .font(.body)
                    .foregroundStyle(HushrelayTheme.textBase)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func isolated(_ text: String) -> String {
        "\u{2068}" + text + "\u{2069}"
    }
}

/// What the live transcript says about itself, so it is never quietly behind.
nonisolated enum MeetingLiveTranscriptStatus: Equatable {
    case paused
    case listening
    case transcribing
    case catchingUp(Int)

    init(waitingTurns: Int, isPaused: Bool) {
        switch waitingTurns {
        case 0: self = isPaused ? .paused : .listening
        case 1: self = .transcribing
        default: self = .catchingUp(waitingTurns)
        }
    }

    var text: LocalizedStringKey {
        switch self {
        case .paused: "Paused. Nothing is heard until you resume."
        case .listening: "Listening. Each line appears after a pause in speech."
        case .transcribing: "Transcribing what was just said…"
        case .catchingUp(let count): "Catching up: \(count) parts still to transcribe."
        }
    }
}
