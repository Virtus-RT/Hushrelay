import Foundation

/// A built-in way to write a meeting's summary. The name and detail are shown to the person in their
/// language; the guidance is what the model reads, in English like the rest of its instructions.
nonisolated enum MeetingPreset: String, CaseIterable, Codable, Sendable {
    case general
    case oneOnOne
    case standup
    case interview
    case lecture
    case salesCall
    case brainstorm

    var name: String {
        switch self {
        case .general: String(localized: "General")
        case .oneOnOne: String(localized: "One-on-one")
        case .standup: String(localized: "Stand-up")
        case .interview: String(localized: "Interview")
        case .lecture: String(localized: "Lecture")
        case .salesCall: String(localized: "Sales call")
        case .brainstorm: String(localized: "Brainstorm")
        }
    }

    /// Its English name, which a meeting file names its template by whatever this iPhone's language,
    /// as the Mac does (`templates::Preset::name`).
    var fileName: String {
        switch self {
        case .general: "General"
        case .oneOnOne: "One-on-one"
        case .standup: "Stand-up"
        case .interview: "Interview"
        case .lecture: "Lecture"
        case .salesCall: "Sales call"
        case .brainstorm: "Brainstorm"
        }
    }

    var detail: String {
        switch self {
        case .general: String(localized: "What was discussed, decided and agreed")
        case .oneOnOne: String(localized: "Feedback, concerns and what each person agreed to")
        case .standup: String(localized: "Progress, plans and anything blocking someone")
        case .interview: String(localized: "The candidate's answers, strengths and concerns")
        case .lecture: String(localized: "The main ideas, terms and examples explained")
        case .salesCall: String(localized: "The customer's needs, objections, pricing and follow-ups")
        case .brainstorm: String(localized: "The ideas raised, how they were judged and which were kept")
        }
    }

    var guidance: MeetingTemplateGuidance {
        switch self {
        case .general:
            .general
        case .oneOnOne:
            MeetingTemplateGuidance(
                focus: "This is a one-on-one between two people. Note feedback given, concerns raised, and what each person agreed to do.",
                summary: "One or two plain sentences on what the two people discussed, including feedback and concerns"
            )
        case .standup:
            MeetingTemplateGuidance(
                focus: "This is a stand-up. Note what each person has done, what they will do next, and anything blocking them.",
                summary: "One or two plain sentences on progress, plans and blockers"
            )
        case .interview:
            MeetingTemplateGuidance(
                focus: "This is an interview. Note the questions asked, what the candidate answered, and the strengths and concerns the interviewers stated. Never judge the candidate yourself.",
                summary: "One or two plain sentences on the candidate's answers and the strengths and concerns stated"
            )
        case .lecture:
            MeetingTemplateGuidance(
                focus: "This is a lecture or a class. Note the main ideas, the terms defined and the examples given, in the order they were explained.",
                summary: "One or two plain sentences on the ideas explained"
            )
        case .salesCall:
            MeetingTemplateGuidance(
                focus: "This is a sales call. Note what the customer needs, their objections, any pricing or dates mentioned, and the follow-ups agreed.",
                summary: "One or two plain sentences on the customer's needs, objections and what was agreed"
            )
        case .brainstorm:
            MeetingTemplateGuidance(
                focus: "This is a brainstorm. Note each idea raised, how it was judged, and which ideas the speakers chose to keep.",
                summary: "One or two plain sentences on the ideas raised and which were kept"
            )
        }
    }
}

/// What a template tells the model beyond the usual instructions: a line on what to look for, and
/// how to describe each stretch. Decisions and next steps keep their meaning in every template,
/// so the summary file and the owner checks read the same.
nonisolated struct MeetingTemplateGuidance: Equatable, Sendable {
    static let general = MeetingTemplateGuidance(
        focus: nil,
        summary: "One or two plain sentences on what was discussed"
    )

    var focus: String?
    var summary: String
}

/// A prompt the person wrote and saved ("recipe"), used like a preset. It is their own instruction to
/// the model on this iPhone, never shared and never in an exported file.
nonisolated struct MeetingRecipe: Codable, Equatable, Hashable, Identifiable, Sendable {
    static let nameLimit = 40
    static let promptLimit = 500

    var id: UUID
    var name: String
    var prompt: String

    /// nil when either part has nothing to read once cleaned.
    init?(id: UUID = UUID(), name: String, prompt: String) {
        let name = String(HushrelayWordsText.cleanLine(name).prefix(Self.nameLimit))
        let prompt = String(HushrelayWordsText.cleanLine(prompt).prefix(Self.promptLimit))
        guard HushrelayWordsText.hasLetterOrDigit(name), HushrelayWordsText.hasLetterOrDigit(prompt) else { return nil }
        self.id = id
        self.name = name
        self.prompt = prompt
    }

    var guidance: MeetingTemplateGuidance {
        MeetingTemplateGuidance(
            focus: "The person who recorded this meeting asked for this: \"\(prompt)\". Follow it where the transcript allows, but never add anything the transcript does not say.",
            summary: MeetingTemplateGuidance.general.summary
        )
    }
}

/// How a meeting's summary was, or will be, written. A recipe is kept whole, so a summary can be
/// written again with it after the saved prompt is changed or deleted.
nonisolated enum MeetingTemplate: Codable, Equatable, Hashable, Sendable {
    case preset(MeetingPreset)
    case recipe(MeetingRecipe)

    static let general = MeetingTemplate.preset(.general)

    var name: String {
        switch self {
        case .preset(let preset): preset.name
        case .recipe(let recipe): recipe.name
        }
    }

    /// What a meeting file names it by (`templateName`): a preset's English name, a saved prompt's own.
    var fileName: String {
        switch self {
        case .preset(let preset): preset.fileName
        case .recipe(let recipe): recipe.name
        }
    }

    var guidance: MeetingTemplateGuidance {
        switch self {
        case .preset(let preset): preset.guidance
        case .recipe(let recipe): recipe.guidance
        }
    }
}

/// The template automatic summaries use (Labs › Summary templates): general until the person picks
/// another. A saved prompt is read as it is now, and one deleted since reads as general.
nonisolated struct MeetingTemplateDefault: Sendable {
    static let key = "meetings.summaryTemplate"
    private let suite: String?

    init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var template: MeetingTemplate {
        get {
            guard let data = defaults.data(forKey: Self.key),
                  let template = try? JSONDecoder().decode(MeetingTemplate.self, from: data) else { return .general }
            guard case .recipe(let recipe) = template else { return template }
            return MeetingRecipes(suite: suite).all.first { $0.id == recipe.id }.map(MeetingTemplate.recipe) ?? .general
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    /// What a summary written without a pick uses: the default with the lab on, general with it off.
    static func automatic(labs: MeetingLabs = MeetingLabs(), suite: String? = nil) -> MeetingTemplate {
        labs.templates ? MeetingTemplateDefault(suite: suite).template : .general
    }
}

/// The saved prompts on this iPhone, newest last. Kept in this app's defaults, not backed up with
/// meetings, and never exported.
nonisolated struct MeetingRecipes: Sendable {
    static let key = "meetings.recipes"
    static let limit = 20
    private let suite: String?

    init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var all: [MeetingRecipe] {
        guard let data = defaults.data(forKey: Self.key),
              let recipes = try? JSONDecoder().decode([MeetingRecipe].self, from: data) else { return [] }
        return recipes
    }

    /// Adds `recipe`, or replaces the one with its id. false when the list is full.
    @discardableResult
    func save(_ recipe: MeetingRecipe) -> Bool {
        var recipes = all
        if let index = recipes.firstIndex(where: { $0.id == recipe.id }) {
            recipes[index] = recipe
        } else {
            guard recipes.count < Self.limit else { return false }
            recipes.append(recipe)
        }
        write(recipes)
        return true
    }

    func delete(_ id: UUID) {
        write(all.filter { $0.id != id })
    }

    private func write(_ recipes: [MeetingRecipe]) {
        guard let data = try? JSONEncoder().encode(recipes) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
