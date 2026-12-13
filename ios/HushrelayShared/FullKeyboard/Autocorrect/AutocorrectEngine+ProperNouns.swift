import Foundation

/// Which lowercase tokens take a capital: names, days, places and German nouns.
@MainActor
extension AutocorrectEngine {
    /// `token` capitalised when it is all lowercase and the dictionary knows it only that way
    /// (a name, day or place: "mary" -> "Mary", "monday" -> "Monday"; a German noun:
    /// "haus" -> "Haus"), else nil. Two-letter tokens need evidence beyond `UITextChecker`'s
    /// title-case answer (`hasTwoLetterNameEvidence`), because UIKit accepts arbitrary
    /// capitalised two-letter pairs ("Js", "Jt", "Jn").
    func properNoun(for token: String) -> String? {
        guard token.count >= 2, token == token.lowercased(), let first = token.first else { return nil }
        let capitalised = first.uppercased() + token.dropFirst()
        guard checker.isWordValid(capitalised), !checker.isWordValid(token) else { return nil }
        if token.count == 2, !hasTwoLetterNameEvidence(token) { return nil }
        return capitalised
    }

    /// Evidence that a two-letter lowercase token is a real word or name beyond
    /// `UITextChecker`'s title-case validity check: the typing model, the language's names or
    /// capitals table (`en.names` / `<lang>.capitals`), or your own terms.
    func hasTwoLetterNameEvidence(_ lower: String) -> Bool {
        if let model = contextModel ?? decoder?.model, model.language == language.rawValue,
           model.index(of: lower) != nil || modelSpelling(of: lower) != nil {
            return true
        }
        let code = language.rawValue
        let base = String(code.prefix { $0 != "-" })
        if language == .german, germanNouns?.percent(of: lower) != nil { return true }
        if (HushrelayWordList.bundled(code, "names") ?? HushrelayWordList.bundled(base, "names"))?.contains(lower) == true {
            return true
        }
        if (HushrelayWordList.bundled(code, "capitals") ?? HushrelayWordList.bundled(base, "capitals"))?.contains(lower) == true {
            return true
        }
        return learnedWords.contains(lower)
            || vocabularyTerm(for: lower) != nil
            || lexiconTerms.contains { $0.lowercased() == lower }
            || lexiconShortcuts.keys.contains { $0.lowercased() == lower }
            || lexiconShortcuts.values.contains { $0.lowercased() == lower }
            || learning.dictationWords.contains { mayOffer($0) && $0.lowercased() == lower }
    }
}
