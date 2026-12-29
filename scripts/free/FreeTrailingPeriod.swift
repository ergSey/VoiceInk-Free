import Foundation
import SwiftUI

// VoiceInk-Free: "Remove Trailing Period" in Settings → Pasting, off by default.
// Copied into VoiceInk/Infrastructure/SystemIntegration/Paste/ by scripts/free/patch.sh at build time; not
// part of upstream. Changes only the pasted text: the saved transcript keeps its period.
enum FreeTrailingPeriod {
    static let settingsKey = "VoiceInkFree.removeTrailingPeriod"

    static func removedIfEnabled(from text: String) -> String {
        UserDefaults.standard.bool(forKey: settingsKey) ? removed(from: text) : text
    }

    /// Drops one period at the very end and keeps the whitespace after it, such as the space from
    /// "Add space after paste". An ellipsis, other marks and periods inside the text stay.
    static func removed(from text: String) -> String {
        let end = text.lastIndex { !$0.isWhitespace }
        guard let end, text[end] == "." else { return text }
        let body = text[..<end]
        guard body.contains(where: { !$0.isWhitespace }), body.last != "." else { return text }
        return String(body) + text[text.index(after: end)...]
    }
}

struct FreeTrailingPeriodToggle: View {
    @AppStorage(FreeTrailingPeriod.settingsKey) private var isEnabled = false

    var body: some View {
        Toggle(isOn: $isEnabled) {
            HStack(spacing: 4) {
                Text(verbatim: "Remove Trailing Period")
                InfoTip(LocalizedStringKey("Paste text without the period at the very end. Question marks, exclamation marks and ellipses are kept."))
            }
        }
    }
}
