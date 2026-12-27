import Foundation

// VoiceInk-Free: small dictation fixes picked from other VoiceInk forks.
// Copied into VoiceInk/Features/Recording/Workflows/ by scripts/free/patch.sh at build time; not part
// of upstream.
enum FreeDictationTweaks {
    /// Milliseconds to keep recording after a dictation is stopped, 0 turns it off (default 300).
    static let recordingTailKey = "VoiceInkFree.recordingTailMilliseconds"

    /// Keeps the microphone open briefly so that the last word is not cut. Ends early when the dictation
    /// is canceled. Idea: flexi767/VoiceInk 8e29d8d8e.
    @MainActor
    static func waitForRecordingTail(while isCurrent: () -> Bool) async {
        let saved = UserDefaults.standard.object(forKey: recordingTailKey) as? Int ?? 300
        let end = ContinuousClock.now + .milliseconds(min(max(saved, 0), 2_000))
        while isCurrent(), ContinuousClock.now < end {
            try? await Task.sleep(until: min(end, ContinuousClock.now + .milliseconds(25)), clock: .continuous)
        }
    }

    /// Whether a replacement rule can run a second time over `text`. `results` holds the replacements of all
    /// rules, one per line: a rule that would change any of them would also change text that is already
    /// replaced. «Иван» → «Иван Петров» would give «Иван Петров Петров», and «в общем» → «как правило»
    /// would rewrite the result of «вообще» → «в общем».
    static func keepsResults(
        _ results: String, of text: String, original: String, replacement: String, regex: NSRegularExpression?
    ) -> Bool {
        func apply(to string: String) -> String {
            guard let regex else {
                return string.replacingOccurrences(of: original, with: replacement, options: .caseInsensitive)
            }
            return regex.stringByReplacingMatches(
                in: string, range: NSRange(string.startIndex..., in: string),
                withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
        }
        // Most rules do not occur in the text: skip the longer check for them.
        return apply(to: text) == text || apply(to: results) == results
    }
}
