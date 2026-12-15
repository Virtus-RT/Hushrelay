import SwiftUI

/// The meeting page's Labs actions under the summary: write the summary again with a template, and ask
/// about the meeting. Each shows only when its lab is on, and says why when Apple Intelligence can't run.
struct MeetingAIActions: View {
    @Bindable var controller: MeetingController
    let stored: StoredMeeting
    @State private var asking = false

    private var finished: Bool {
        (stored.status == .complete || stored.status == .interrupted) && !stored.meeting.segments.isEmpty
    }

    var body: some View {
        let labs = MeetingLabs()
        if finished, labs.templates || labs.chat {
            VStack(alignment: .leading, spacing: 10) {
                if let reason = MeetingSummaryAvailability.unavailableReason(language: stored.language) {
                    Text(verbatim: reason)
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                } else {
                    if labs.templates {
                        if let template = stored.summaryTemplate, stored.meeting.summary != nil {
                            Text(verbatim: String(localized: "Template: \(template.name)"))
                                .font(.footnote)
                                .foregroundStyle(HushrelayTheme.textMuted)
                        }
                        MeetingTemplateMenu(controller: controller, id: stored.id)
                        if controller.summaryKeptID == stored.id {
                            Text("Apple Intelligence wrote no new summary, so the one you had is kept.")
                                .font(.footnote)
                                .foregroundStyle(HushrelayTheme.textMuted)
                        }
                    }
                    if labs.chat {
                        Button("Ask about this meeting", systemImage: "bubble.left.and.text.bubble.right") { asking = true }
                            .accessibilityHint(Text("Asks Apple's on-device model. Answers cite the meeting's lines and aren't saved."))
                    }
                }
            }
            .sheet(isPresented: $asking) {
                MeetingChatView(stored: stored)
            }
        }
    }
}

/// Labs › Chat with a meeting: questions to Apple's on-device model about this meeting. Every sentence
/// of an answer cites the lines it comes from, and a sentence with no line it read is dropped. Nothing
/// here is saved: closing the sheet forgets it.
struct MeetingChatView: View {
    let stored: StoredMeeting
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var question = ""
    @State private var turns: [Turn] = []
    @State private var running: Task<Void, Never>?
    @State private var conditions = MeetingChatConditions.current

    struct Turn: Identifiable {
        let id = UUID()
        var question: String
        var outcome: MeetingChatOutcome?
    }

    private let transcript: MeetingChatTranscript

    init(stored: StoredMeeting) {
        self.stored = stored
        transcript = MeetingChatTranscript(stored)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Answers come from Apple's on-device model and cite the lines they use. Check them against the transcript. Questions and answers aren't saved.")
                        .font(.footnote)
                        .foregroundStyle(HushrelayTheme.textMuted)
                    ForEach(turns) { turn in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: turn.question)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(HushrelayTheme.textBase)
                            answer(turn.outcome)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(HushrelayTheme.pageMargin)
            }
            .background(HushrelayTheme.bgDeep.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("Ask about this meeting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in refresh() }
        .onDisappear { cancel() }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reason = conditions.pauseReason {
                Text(verbatim: reason)
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
            }
            HStack(spacing: 10) {
                TextField("Ask a question", text: $question, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .accessibilityLabel(Text("Question about this meeting"))
                if running != nil {
                    Button("Stop", systemImage: "stop.circle.fill") { cancel() }
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .accessibilityLabel(Text("Stop answering"))
                } else {
                    Button("Ask", systemImage: "arrow.up.circle.fill", action: send)
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .disabled(!canSend)
                        .accessibilityLabel(Text("Ask"))
                }
            }
        }
        .padding(.horizontal, HushrelayTheme.pageMargin)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canSend: Bool {
        HushrelayWordsText.hasLetterOrDigit(question) && conditions.pauseReason == nil
    }

    @ViewBuilder
    private func answer(_ outcome: MeetingChatOutcome?) -> some View {
        switch outcome {
        case nil:
            ProgressView().accessibilityLabel(Text("Answering on this iPhone"))
        case .answered(let answer):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(answer.sentences.enumerated()), id: \.offset) { _, sentence in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: isolated(sentence.text))
                            .font(.body)
                            .foregroundStyle(HushrelayTheme.textBase)
                        ForEach(sentence.lines, id: \.self) { number in
                            if let line = transcript.line(number) {
                                Text(verbatim: "L\(number) · " + MeetingFormat.duration(ms: line.startMs) + "  " + isolated(line.text))
                                    .font(.footnote)
                                    .foregroundStyle(HushrelayTheme.textMuted)
                                    .lineLimit(3)
                                    .accessibilityLabel(Text("Source line \(number): \(line.text)"))
                            }
                        }
                    }
                }
                if answer.dropped > 0 {
                    droppedNote(answer.dropped)
                }
            }
        case .notFound(let dropped):
            VStack(alignment: .leading, spacing: 4) {
                Text("The meeting doesn't seem to say.")
                    .foregroundStyle(HushrelayTheme.textMuted)
                if dropped > 0 { droppedNote(dropped) }
            }
        case .failed(let error):
            Text(verbatim: message(error))
                .foregroundStyle(HushrelayTheme.textMuted)
        }
    }

    private func droppedNote(_ count: Int) -> some View {
        Text("\(count) sentences were left out because they cited no line the model read.")
            .font(.footnote)
            .foregroundStyle(HushrelayTheme.textMuted)
    }

    private func message(_ error: MeetingModelError) -> String {
        switch error {
        case .tooLong: String(localized: "That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.")
        case .refused: String(localized: "Apple Intelligence declined to answer that.")
        case .unavailable: String(localized: "Apple Intelligence couldn't answer now. Try again in a moment.")
        }
    }

    private func send() {
        refresh()
        guard canSend, running == nil,
              let model = MeetingChatAvailability.model(language: stored.language) else { return }
        let asked = question
        question = ""
        let turn = Turn(question: asked)
        turns.append(turn)
        let chat = MeetingChat(model: model, transcript: transcript)
        running = Task {
            let outcome = await chat.ask(asked)
            if let index = turns.firstIndex(where: { $0.id == turn.id }) {
                turns[index].outcome = Task.isCancelled ? .failed(.unavailable) : outcome
            }
            running = nil
        }
    }

    private func cancel() {
        running?.cancel()
    }

    private func refresh() {
        conditions = .current
        if conditions.pauseReason != nil { cancel() }
    }

    private func isolated(_ text: String) -> String {
        "\u{2068}" + text + "\u{2069}"
    }
}
