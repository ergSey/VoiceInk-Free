import AppKit
import Foundation

// VoiceInk-Free: removes Russian hesitations from transcripts.
// Copied into VoiceInk/Features/Recording/Processing/ by scripts/free/patch.sh at build time; not part
// of upstream. Based on GPL-3.0 work by Oleg Kossoy (commits 30b8a9dc7, f7976c815 and 5daae1c4a of
// a VoiceInk fork).
//
// - Fillers: «э-э», «э-э-э», «м-м», «ээ»… are in the default filler word list.
// - Drawn-out endings: «системааа» → «система», only when the system Russian spelling dictionary knows
//   the short form and does not know the long one.
// - Restarts: «н-над» → «над», «н-н-надо» → «надо», «пр-- просто» → «просто».
//
// Text in quotes and code, URLs, abbreviations and compounds («кто-нибудь») stay as they are.
// Everything is off when none of the Russian fillers is in the user's filler word list.
enum FreeRussianCleanup {
    /// Added to the default filler words. «мм» is left out on purpose: it also means millimeters.
    static let fillers = ["э-э", "э-э-э", "ээ", "эээ", "м-м", "м-м-м", "ммм"]

    /// Matches a filler as a whole word. A Russian or hyphenated filler must not match inside «м-м-модель»
    /// or «ммм-да».
    static func fillerPattern(_ phrase: String, for filler: String) -> String {
        guard fillers.contains(filler) || filler.contains(where: { "-\u{2010}\u{2011}".contains($0) }) else { return "\\b\(phrase)\\b" }
        return "(?<![\\p{L}\\p{M}\\p{N}_][-\\u2010\\u2011])\\b\(phrase)\\b(?![-\\u2010\\u2011][\\p{L}\\p{M}\\p{N}_])"
    }

    /// Marks whole hesitations in `removed`, so that the caller repairs spaces and punctuation around them,
    /// and returns the characters to drop inside words that stay.
    static func mark(
        in text: String, characters: [Character], protected: [Bool], offsets: [Int], fillers: [String],
        removed: inout [Bool], isKnownWord: (String) -> Bool = isSpelledInRussian
    ) -> Set<Int> {
        guard fillers.contains(where: Self.fillers.contains) else { return [] }
        let fullRange = NSRange(location: 0, length: offsets.count - 1)

        func matches(_ regex: NSRegularExpression) -> [Range<Int>] {
            regex.matches(in: text, range: fullRange).compactMap { match in
                let start = offsets[match.range.location]
                let end = offsets[NSMaxRange(match.range)]
                return start >= 0 && end > start ? start..<end : nil
            }
        }

        var untouchable = protected
        for range in matches(quotes) {
            for index in range { untouchable[index] = true }
        }
        func isEditable(_ range: Range<Int>) -> Bool {
            !untouchable[range].contains(true) && !removed[range].contains(true)
        }

        var cuts = Set<Int>()

        for range in matches(repeatedSounds) where isEditable(range) {
            guard characters[range].contains(where: \.isLowercase) else { continue }
            if isWord(characters[range.lowerBound], endsPhrase: endsPhrase(range.upperBound, in: characters)) {
                // «у-у меня» → «у меня»
                cuts.formUnion(range.dropFirst())
            } else {
                for index in range { removed[index] = true }
            }
        }
        for range in matches(abandonedStarts) where isEditable(range) {
            guard characters[range].contains(where: \.isLowercase) else { continue }
            for index in range { removed[index] = true }
        }
        for range in matches(restartedWords) where isEditable(range) {
            // «н-над» → «над», «Н-надо» → «Надо», but not «С-СССР» or «к-кПа». A capital letter in the middle
            // of a sentence is a name: «на С-сегменте».
            guard characters[range.upperBound - 1].isLowercase, characters[range.upperBound].isLowercase,
                characters[range.lowerBound].isLowercase || startsSentence(range.lowerBound, in: characters)
            else { continue }
            cuts.formUnion(range.dropFirst())
        }

        // The spelling service is another process: never hold up a dictation for it.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(40))
        for range in matches(drawnOutEndings) where range.count <= 64 && isEditable(range) {
            guard ContinuousClock.now < deadline else { break }
            if let tail = redundantVowels(in: characters[range], isKnownWord: isKnownWord) {
                cuts.formUnion(tail)
            }
        }
        return cuts
    }

    // MARK: - Patterns

    private static let wordStart = #"(?<![-‐‑\p{L}\p{M}\p{N}_])"#
    private static let wordEnd = #"(?![-‐‑\p{L}\p{M}\p{N}_])"#
    private static let consonants = "[бвгджзйклмнпрстфхцчшщ]"

    private static let quotes = regex(
        #""[^"\n]*"|«[^»\n]*»|“[^”\n]*”|‘[^’\n]*’|(?<![\p{L}\p{N}])'[^'\n]*'(?![\p{L}\p{N}])"#)
    /// «э-э-э-э», «а-а», «м-м-м-м»
    private static let repeatedSounds = regex("\(wordStart)([аеёиоуыэюям])\\1*(?:[-‐‑–]\\1+)+\(wordEnd)")
    /// «ввв--», «ш--», and «пр--» when the word starts again: «пр-- просто»
    private static let abandonedStarts = regex(
        "\(wordStart)(?:(\(consonants))\\1{2,}(?:-{2,}|[–—])|\(consonants)-{2,}"
            + "|(\(consonants){2,3})-{2,}(?=[ \\t]+\\2[а-яё]))\(wordEnd)")
    /// «н-н» of «н-над». «Х-хромосома» and «т-тест» are real words.
    private static let restartedWords = regex(
        "\(wordStart)(?!х[-‐‑]хромосом|т[-‐‑]тест)([а-яё])(?:\\1*[-‐‑]\\1)+(?=[а-яё])")
    /// Only endings: doubled vowels inside words occur in compounds («зооотдел»).
    private static let drawnOutEndings = regex(
        "\(wordStart)(?:[а-яё]+[-‐‑])*[а-яё]*([аеёиоуыэюя])\\1+\(wordEnd)")

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants, so a failure here is a programming error.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    // MARK: - Rules

    /// Whether a repeated sound is a drawn-out one-letter word («у-у меня») and not a hesitation («э-э»).
    private static func isWord(_ sound: Character, endsPhrase: Bool) -> Bool {
        switch sound.lowercased() {
        case "у", "я": return true
        case "а", "и", "о": return !endsPhrase
        default: return false
        }
    }

    private static func endsPhrase(_ index: Int, in characters: [Character]) -> Bool {
        guard let next = characters[index...].first(where: { $0.isNewline || !$0.isWhitespace }) else { return true }
        return next.isNewline || ",.!?…;:".contains(next)
    }

    private static func startsSentence(_ index: Int, in characters: [Character]) -> Bool {
        guard let previous = characters[..<index].last(where: { $0.isNewline || !$0.isWhitespace }) else { return true }
        return previous.isNewline || ".!?…".contains(previous)
    }

    private static func redundantVowels(
        in word: ArraySlice<Character>, isKnownWord: (String) -> Bool
    ) -> Range<Int>? {
        guard word.contains(where: \.isLowercase), let vowel = word.last?.lowercased() else { return nil }
        let count = word.reversed().prefix(while: { $0.lowercased() == vowel }).count
        if count == word.count {
            // «ии» can be an uncapitalized «ИИ».
            return vowel == "и" && count > 2 ? (word.startIndex + 1)..<word.endIndex : nil
        }
        guard !isKnownWord(String(word)) else { return nil }
        // The longest valid spelling wins: «змеее» → «змее», «гдеее» → «где».
        for kept in (1...min(2, count - 1)).reversed() {
            let end = word.endIndex - count + kept
            if isKnownWord(String(word[..<end])) { return end..<word.endIndex }
        }
        return nil
    }

    private static func isSpelledInRussian(_ word: String) -> Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            let checker = NSSpellChecker.shared
            guard checker.availableLanguages.contains("ru") else { return false }
            return checker.checkSpelling(
                of: word, startingAt: 0, language: "ru", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
            ).location == NSNotFound
        }
    }
}
