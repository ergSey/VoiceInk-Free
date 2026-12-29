#!/usr/bin/env bash
# VoiceInk-Free build patches.
#
# Applies the small set of changes that turn an upstream `make local` build into a
# VoiceInk-Free build, and restores the original files afterwards so the working
# tree (and future upstream merges) stay untouched.
#
#   scripts/free/patch.sh apply   <backup-dir>
#   scripts/free/patch.sh restore <backup-dir>
#   scripts/free/patch.sh verify  <VoiceInk.app>
#
# Patches:
#   1. VoiceInk/Info.plist      SUEnableAutomaticChecks = false, SUFeedURL -> empty VoiceInk-Free feed.
#   2. AppDefaults.swift        "Show Announcements" off by default.
#   3. LocalBuild.xcconfig      ARCHS = arm64 (Apple Silicon only).
#   4. UpdaterViewModel.swift   "Check for Updates" opens the VoiceInk-Free Releases page instead of Sparkle
#                               and stays enabled (v2.31 disables it in LOCAL_BUILD).
#   5. Fresh-install defaults   scripts/free/FreeDefaultsPreset.swift is copied into the app sources;
#                               VoiceInk.swift calls it at launch and when the main window appears;
#                               onboarding keeps the seeded Left Option shortcut instead of clearing it.
#   6. VoiceInk Refine Mini     onboarding downloads it together with the transcription model (shown on
#                               the model step, Continue waits for both).
#   7. GigaAM Multilingual      onboarding downloads it instead of Parakeet Ultra, and it takes
#                               Parakeet Ultra's place in the recommended models.
#   8. Recording tail           the microphone stays open 300 ms after a dictation is stopped.
#   9. Word replacements        also run on the AI enhancement result, except rules that would change replaced text.
#  10. Russian cleanup          drops «э-э», drawn-out endings and restarts (scripts/free/FreeRussianCleanup.swift).
#  11. Trailing period         "Remove Trailing Period" setting, off by default (scripts/free/FreeTrailingPeriod.swift).
#  12. Command templates       press Cmd+V by key code, so that they also paste with a Russian keyboard layout;
#                              "Remove Trailing Period and Paste" keeps the periods of all paragraphs but the last.
#
# Patches 8 and 9 use scripts/free/FreeDictationTweaks.swift.
#
# The patches match upstream v2.30 and later. To rebuild an older tag, use scripts/free
# from a commit made for that version.
#
# Environment overrides:
#   FREE_FEED_URL       Sparkle feed, only used if the user turns automatic checks on
#                       (default: empty appcast in this repo).
#   FREE_RELEASES_URL   page opened by "Check for Updates" (default: Releases of this repo).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FREE_FEED_URL="${FREE_FEED_URL:-https://raw.githubusercontent.com/ergSey/VoiceInk-Free/main/appcast-free.xml}"
FREE_RELEASES_URL="${FREE_RELEASES_URL:-https://github.com/ergSey/VoiceInk-Free/releases}"
PLIST_BUDDY=/usr/libexec/PlistBuddy

INFO_PLIST="VoiceInk/Info.plist"
APP_DEFAULTS="VoiceInk/App/Configuration/AppDefaults.swift"
LOCAL_XCCONFIG="LocalBuild.xcconfig"
UPDATER_VM="VoiceInk/App/Updates/UpdaterViewModel.swift"
APP_ENTRY="VoiceInk/App/VoiceInk.swift"
ONBOARDING_STEPS="VoiceInk/Features/Onboarding/Models/OnboardingExperienceModels.swift"
ONBOARDING_STEP_TEXTS="VoiceInk/Features/Onboarding/State/OnboardingPermissionModels.swift"
ONBOARDING_COORDINATOR="VoiceInk/Features/Onboarding/State/OnboardingCoordinator.swift"
STARTER_MODES="VoiceInk/Features/Modes/Templates/StarterModeFactory.swift"
ONBOARDING_FLOW="VoiceInk/Features/Onboarding/State/OnboardingFlowController.swift"
ONBOARDING_SETUP_CARD="VoiceInk/Features/Onboarding/Components/OnboardingTranscriptionSetupCard.swift"
ONBOARDING_MODEL_SCREEN="VoiceInk/Features/Onboarding/Views/OnboardingModelScreen.swift"
ONBOARDING_VIEW="VoiceInk/Features/Onboarding/Views/OnboardingView.swift"
ONBOARDING_DOWNLOAD_CARD="VoiceInk/Features/Onboarding/Components/TranscriptionModelDownloadCard.swift"
MODEL_CATALOG="VoiceInk/Features/ModelLibrary/State/ModelCatalog.swift"
MODEL_REGISTRY="VoiceInk/Features/ModelLibrary/Models/TranscriptionModelRegistry.swift"
VOICEINK_ENGINE="VoiceInk/Features/Recording/Workflows/VoiceInkEngine.swift"
AI_ENHANCEMENT="VoiceInk/Features/Enhancement/Workflows/AIEnhancementService.swift"
WORD_REPLACEMENT="VoiceInk/Features/Dictionary/Workflows/WordReplacementService.swift"
FILLER_WORDS="VoiceInk/Features/Enhancement/State/FillerWordManager.swift"
OUTPUT_FILTER="VoiceInk/Features/Recording/Processing/TranscriptionOutputFilter.swift"
CURSOR_PASTER="VoiceInk/Infrastructure/SystemIntegration/Paste/CursorPaster.swift"
SETTINGS_VIEW="VoiceInk/Features/Settings/Views/SettingsView.swift"
SEARCH_ANCHORS="VoiceInk/App/Navigation/Search/SearchHighlight.swift"
APP_SEARCH="VoiceInk/App/Navigation/Search/AppSearch.swift"
COMMAND_TEMPLATES="VoiceInk/Features/Modes/Models/CustomCommandTemplate.swift"
# Onboarding files typed for FluidAudio (Parakeet) models, switched to transcribe.cpp (GigaAM) ones.
ONBOARDING_MODEL_FILES=("$ONBOARDING_COORDINATOR" "$ONBOARDING_FLOW" "$ONBOARDING_VIEW"
    "$ONBOARDING_MODEL_SCREEN" "$ONBOARDING_SETUP_CARD" "$ONBOARDING_DOWNLOAD_CARD")
PATCHED_FILES=("$INFO_PLIST" "$APP_DEFAULTS" "$LOCAL_XCCONFIG" "$UPDATER_VM" "$APP_ENTRY" "$ONBOARDING_STEPS"
    "$ONBOARDING_STEP_TEXTS" "$STARTER_MODES" "$MODEL_CATALOG" "${ONBOARDING_MODEL_FILES[@]}"
    "$VOICEINK_ENGINE" "$AI_ENHANCEMENT" "$WORD_REPLACEMENT" "$FILLER_WORDS" "$OUTPUT_FILTER"
    "$CURSOR_PASTER" "$SETTINGS_VIEW" "$SEARCH_ANCHORS" "$APP_SEARCH" "$COMMAND_TEMPLATES")
TRANSCRIPTION_MODEL="gigaam-multilingual-v2"
PRESET_SRC="scripts/free/FreeDefaultsPreset.swift"
PRESET_DST="VoiceInk/App/Configuration/FreeDefaultsPreset.swift"
# Other files added to the app sources: "source|destination".
ADDED_SOURCES=(
    "scripts/free/FreeDictationTweaks.swift|VoiceInk/Features/Recording/Workflows/FreeDictationTweaks.swift"
    "scripts/free/FreeRussianCleanup.swift|VoiceInk/Features/Recording/Processing/FreeRussianCleanup.swift"
    "scripts/free/FreeTrailingPeriod.swift|VoiceInk/Infrastructure/SystemIntegration/Paste/FreeTrailingPeriod.swift"
)
PRESET_MARKER="VoiceInkFree.defaultsPresetPending"
# Texts that only the patched onboarding has; verify looks for them in the binary.
GIGAAM_MARKER="GigaAM Multilingual is not available."
REFINE_MARKER="Local AI enhancement for the Enhancement and Email modes."
TAIL_MARKER="VoiceInkFree.recordingTailMilliseconds"
# From the restart pattern in FreeRussianCleanup.swift.
RUSSIAN_MARKER="хромосом"
PERIOD_MARKER="VoiceInkFree.removeTrailingPeriod"
# From the patched "Remove Trailing Period and Paste" template.
TEMPLATE_MARKER="perl -CS -0777 -pe"

log() { printf '[patch] %s\n' "$*"; }
fail() { printf '[patch] error: %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,41p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 2
}

backup() {
    local backup_dir="$1" f
    [[ ! -e "$backup_dir/.complete" ]] || fail "backup already exists in $backup_dir; run restore first"
    mkdir -p "$backup_dir"
    for f in "${PATCHED_FILES[@]}"; do
        [[ -f "$REPO_ROOT/$f" ]] || fail "missing $f (upstream layout changed?)"
        mkdir -p "$backup_dir/$(dirname "$f")"
        cp -p "$REPO_ROOT/$f" "$backup_dir/$f"
    done
    [[ ! -e "$REPO_ROOT/$PRESET_DST" ]] || fail "$PRESET_DST already exists (upstream added it?)"
    for f in "${ADDED_SOURCES[@]}"; do
        [[ -f "$REPO_ROOT/${f%%|*}" ]] || fail "missing ${f%%|*}"
        [[ ! -e "$REPO_ROOT/${f#*|}" ]] || fail "${f#*|} already exists (upstream added it?)"
    done
    touch "$backup_dir/.complete"
}

apply_patches() {
    local backup_dir="$1" f
    backup "$backup_dir"

    local plist="$REPO_ROOT/$INFO_PLIST"
    log "Info.plist: SUEnableAutomaticChecks=false, SUFeedURL=$FREE_FEED_URL"
    "$PLIST_BUDDY" -c "Set :SUEnableAutomaticChecks false" "$plist" 2>/dev/null \
        || "$PLIST_BUDDY" -c "Add :SUEnableAutomaticChecks bool false" "$plist"
    "$PLIST_BUDDY" -c "Set :SUFeedURL $FREE_FEED_URL" "$plist" 2>/dev/null \
        || "$PLIST_BUDDY" -c "Add :SUFeedURL string $FREE_FEED_URL" "$plist"

    local defaults="$REPO_ROOT/$APP_DEFAULTS"
    log "AppDefaults.swift: enableAnnouncements=false"
    grep -q '"enableAnnouncements": true,' "$defaults" \
        || fail "enableAnnouncements default not found in $APP_DEFAULTS (upstream changed?)"
    sed -i '' 's/"enableAnnouncements": true,/"enableAnnouncements": false,/' "$defaults"

    local xcconfig="$REPO_ROOT/$LOCAL_XCCONFIG"
    log "LocalBuild.xcconfig: ARCHS=arm64"
    printf '\n// VoiceInk-Free: Apple Silicon only\nARCHS = arm64\nONLY_ACTIVE_ARCH = NO\n' >> "$xcconfig"

    local updater="$REPO_ROOT/$UPDATER_VM"
    log "UpdaterViewModel.swift: Check for Updates opens $FREE_RELEASES_URL"
    grep -q '^        updaterController.checkForUpdates(nil)$' "$updater" \
        || fail "manual update check call not found in $UPDATER_VM (upstream changed?)"
    grep -q '^import SwiftUI$' "$updater" \
        || fail "import SwiftUI not found in $UPDATER_VM (upstream changed?)"
    [[ "$(grep -c '^    @Published private(set) var canCheckForUpdates = false$' "$updater")" == 1 ]] \
        || fail "canCheckForUpdates not found once in $UPDATER_VM (upstream changed?)"
    sed -i '' \
        -e 's|^    @Published private(set) var canCheckForUpdates = false$|    @Published private(set) var canCheckForUpdates = true // VoiceInk-Free|' \
        -e 's/^import SwiftUI$/import AppKit\
import SwiftUI/' \
        -e "s|^        updaterController.checkForUpdates(nil)\$|        NSWorkspace.shared.open(URL(string: \"$FREE_RELEASES_URL\")!) // VoiceInk-Free|" \
        "$updater"

    log "fresh-install defaults: modes with local models, Left Option to record, Escape to cancel"
    cp "$REPO_ROOT/$PRESET_SRC" "$REPO_ROOT/$PRESET_DST"
    local entry="$REPO_ROOT/$APP_ENTRY"
    [[ "$(grep -c '^        AppDefaults.registerDefaults()$' "$entry")" == 1 ]] \
        || fail "AppDefaults.registerDefaults() call not found once in $APP_ENTRY (upstream changed?)"
    [[ "$(grep -c '^                            if enableAnnouncements {$' "$entry")" == 1 ]] \
        || fail "main window onAppear anchor not found once in $APP_ENTRY (upstream changed?)"
    sed -i '' \
        -e 's/^        AppDefaults.registerDefaults()$/&\
        FreeDefaultsPreset.prepareFreshInstall() \/\/ VoiceInk-Free/' \
        -e 's/^                            if enableAnnouncements {$/                            FreeDefaultsPreset.applyModesIfPending(enhancementService: enhancementService) \/\/ VoiceInk-Free\
&/' \
        "$entry"
    local steps="$REPO_ROOT/$ONBOARDING_STEPS"
    [[ "$(grep -c '^                clearsOnIntro: true$' "$steps")" == 1 ]] \
        || fail "dictation step clearsOnIntro not found once in $ONBOARDING_STEPS (upstream changed?)"
    sed -i '' 's/^                clearsOnIntro: true$/                clearsOnIntro: false \/\/ VoiceInk-Free: keep the seeded shortcut/' "$steps"

    patch_refine_download
    patch_transcription_model
    for f in "${ADDED_SOURCES[@]}"; do
        cp "$REPO_ROOT/${f%%|*}" "$REPO_ROOT/${f#*|}"
    done
    patch_recording
    patch_enhanced_replacements
    patch_russian_cleanup
    patch_trailing_period
    patch_command_templates
}

# Replaces the exact line $2 with $3 in file $1; fails unless it occurs exactly once.
replace_line() {
    local file="$1" old="$2" new="$3" count
    count="$(grep -cxF -- "$old" "$REPO_ROOT/$file" || true)"
    [[ "$count" == 1 ]] || fail "expected once in $file, found $count times (upstream changed?): $old"
    OLD="$old" NEW="$new" awk '$0 == ENVIRON["OLD"] { print ENVIRON["NEW"]; next } { print }' \
        "$REPO_ROOT/$file" > "$REPO_ROOT/$file.free"
    mv "$REPO_ROOT/$file.free" "$REPO_ROOT/$file"
}

patch_refine_download() {
    log "onboarding: downloads VoiceInk Refine Mini together with the transcription model"
    local flow="$REPO_ROOT/$ONBOARDING_FLOW"
    [[ "$(grep -c '^    func downloadTranscriptionModel($' "$flow")" == 1 ]] \
        || fail "downloadTranscriptionModel not found once in $ONBOARDING_FLOW (upstream changed?)"
    # The first line of the function body: one click starts both downloads.
    awk '
        /^    func downloadTranscriptionModel\($/ { in_fn = 1 }
        { print }
        in_fn && /^    \) \{$/ {
            print "        FreeDefaultsPreset.startRefineDownload() // VoiceInk-Free"
            in_fn = 0; hooked = 1
        }
        END { if (!hooked) exit 1 }
    ' "$flow" > "$flow.free" || fail "could not hook downloadTranscriptionModel in $ONBOARDING_FLOW"
    mv "$flow.free" "$flow"

    local setup_card="$REPO_ROOT/$ONBOARDING_SETUP_CARD"
    [[ "$(grep -c '^            TranscriptionModelDownloadCard($' "$setup_card")" == 1 ]] \
        || fail "TranscriptionModelDownloadCard not found once in $ONBOARDING_SETUP_CARD (upstream changed?)"
    awk '
        /^            TranscriptionModelDownloadCard\($/ { in_card = 1 }
        { print }
        in_card && /^            \)$/ {
            print "            FreeRefineDownloadCard() // VoiceInk-Free"
            in_card = 0; hooked = 1
        }
        END { if (!hooked) exit 1 }
    ' "$setup_card" > "$setup_card.free" || fail "could not add the Refine card to $ONBOARDING_SETUP_CARD"
    mv "$setup_card.free" "$setup_card"

    replace_line "$ONBOARDING_MODEL_SCREEN" \
        'struct OnboardingModelScreen: View {' \
        'struct OnboardingModelScreen: View {
    @ObservedObject var freeRefine = FreeDefaultsPreset.refineService // VoiceInk-Free'
    replace_line "$ONBOARDING_MODEL_SCREEN" \
        '                isPrimaryEnabled: isSetupReady && !(setupKind == .local && isLocalDownloading),' \
        '                isPrimaryEnabled: isSetupReady && !(setupKind == .local && (isLocalDownloading || (FreeDefaultsPreset.isFreshInstallOnboarding && freeRefine.isDownloading))), // VoiceInk-Free'
}

patch_transcription_model() {
    local f
    log "onboarding and recommended models: $TRANSCRIPTION_MODEL instead of parakeet-ultra"
    grep -qF "name: \"$TRANSCRIPTION_MODEL\"," "$REPO_ROOT/$MODEL_REGISTRY" \
        || fail "$TRANSCRIPTION_MODEL not found in $MODEL_REGISTRY (upstream changed?)"

    replace_line "$STARTER_MODES" \
        '    static let defaultTranscriptionModelName = "parakeet-ultra"' \
        "    static let defaultTranscriptionModelName = \"$TRANSCRIPTION_MODEL\" // VoiceInk-Free"
    grep -qF '.first { $0.name == StarterModeFactory.defaultTranscriptionModelName }' "$REPO_ROOT/$ONBOARDING_COORDINATOR" \
        || fail "onboarding transcription model lookup not found in $ONBOARDING_COORDINATOR (upstream changed?)"

    replace_line "$MODEL_CATALOG" '        "parakeet-ultra",' "        \"$TRANSCRIPTION_MODEL\", // VoiceInk-Free"
    replace_line "$MODEL_CATALOG" \
        '    static let sealed: Set<String> = ["parakeet-ultra", "cohere-transcribe-2.0-nano", "cohere-transcribe-2.0"]' \
        "    static let sealed: Set<String> = [\"$TRANSCRIPTION_MODEL\", \"cohere-transcribe-2.0-nano\", \"cohere-transcribe-2.0\"] // VoiceInk-Free"

    # Both managers have the same download API, so switching the types is enough.
    replace_line "$ONBOARDING_VIEW" \
        '    @EnvironmentObject var fluidAudioModelManager: FluidAudioModelManager' \
        '    @ObservedObject var fluidAudioModelManager = TranscribeCppModelManager.shared // VoiceInk-Free'
    for f in "${ONBOARDING_MODEL_FILES[@]}"; do
        grep -qi 'FluidAudio' "$REPO_ROOT/$f" || fail "no FluidAudio types in $f (upstream changed?)"
        sed -i '' \
            -e 's/isFluidAudioModelDownload/isModelDownload/g' \
            -e 's/FluidAudioModel/TranscribeCppModel/g' \
            -e 's/FluidAudioDownloadStatus/TranscribeCppDownloadStatus/g' \
            "$REPO_ROOT/$f"
    done

    replace_line "$ONBOARDING_SETUP_CARD" \
        '            Text("Parakeet Ultra is not available.")' \
        "            Text(verbatim: \"$GIGAAM_MARKER\") // VoiceInk-Free"
    replace_line "$ONBOARDING_STEP_TEXTS" \
        "            return String(localized: \"Use NVIDIA's Parakeet model locally, or connect a cloud transcription provider.\")" \
        '            return "Use the GigaAM model locally, or connect a cloud transcription provider." // VoiceInk-Free'
    replace_line "$ONBOARDING_DOWNLOAD_CARD" '        Image("nvidia-logo")' '        Image("provider-sber") // VoiceInk-Free'
    replace_line "$ONBOARDING_DOWNLOAD_CARD" \
        '            .accessibilityLabel(Text(verbatim: "NVIDIA"))' \
        '            .accessibilityLabel(Text(verbatim: "Sber")) // VoiceInk-Free'
    replace_line "$ONBOARDING_DOWNLOAD_CARD" \
        '            localizedMetadataPill("25+ languages")' \
        '            metadataPill("21 languages") // VoiceInk-Free'
}

patch_recording() {
    log "recording: 300 ms tail after stop"
    # A canceled dictation can be replaced by a new recording during the tail: never stop that one.
    replace_line "$VOICEINK_ENGINE" \
        '            await recorder.stopRecording()' \
        '            await FreeDictationTweaks.waitForRecordingTail { recordedFile == audioURL && !shouldCancelRecording } // VoiceInk-Free
            if recordedFile == audioURL { await recorder.stopRecording() } // VoiceInk-Free'
}

patch_enhanced_replacements() {
    log "word replacements: also after AI enhancement"
    replace_line "$AI_ENHANCEMENT" \
        '                text: requestResult.text,' \
        '                text: WordReplacementService.shared.applyReplacements(to: requestResult.text, using: modelContext, onlyRepeatable: true), // VoiceInk-Free'
    replace_line "$WORD_REPLACEMENT" \
        '    func applyReplacements(to text: String, using context: ModelContext) -> String {' \
        '    func applyReplacements(to text: String, using context: ModelContext, onlyRepeatable: Bool = false) -> String { // VoiceInk-Free'
    replace_line "$WORD_REPLACEMENT" \
        '        for rule in rules {' \
        '        let results = onlyRepeatable ? rules.map(\.replacement).joined(separator: "\n") : "" // VoiceInk-Free
        for rule in rules where !onlyRepeatable || FreeDictationTweaks.keepsResults(results, of: modifiedText, original: rule.original, replacement: rule.replacement, regex: rule.regex) { // VoiceInk-Free'
}

patch_russian_cleanup() {
    log "transcripts: Russian fillers, drawn-out endings and restarts"
    replace_line "$FILLER_WORDS" \
        '    static let defaultFillerWords = [' \
        '    static let defaultFillerWords = FreeRussianCleanup.fillers + [ // VoiceInk-Free'
    replace_line "$OUTPUT_FILTER" \
        '            guard let regex = try? NSRegularExpression(pattern: "\\b\(phrase)\\b", options: .caseInsensitive) else { continue }' \
        '            guard let regex = try? NSRegularExpression(pattern: FreeRussianCleanup.fillerPattern(phrase, for: filler), options: .caseInsensitive) else { continue } // VoiceInk-Free'
    replace_line "$OUTPUT_FILTER" \
        '        guard removed.contains(true) else { return text }' \
        '        let freeCuts = FreeRussianCleanup.mark( // VoiceInk-Free
            in: text, characters: characters, protected: protected, offsets: offsets, fillers: fillers, removed: &removed)
        guard removed.contains(true) || !freeCuts.isEmpty else { return text }'
    replace_line "$OUTPUT_FILTER" \
        '            guard removed[index] else {' \
        '            if freeCuts.contains(index) { index += 1; continue } // VoiceInk-Free
            guard removed[index] else {'
}

patch_trailing_period() {
    log "pasting: Remove Trailing Period setting"
    replace_line "$CURSOR_PASTER" \
        '                text, sendKey: sendKey, requestedAt: requestedAt, requestNumber: requestNumber)' \
        '                FreeTrailingPeriod.removedIfEnabled(from: text), // VoiceInk-Free
                sendKey: sendKey, requestedAt: requestedAt, requestNumber: requestNumber)'
    replace_line "$SETTINGS_VIEW" \
        '                .searchAnchor(.smartPunctuation)' \
        '                .searchAnchor(.smartPunctuation)

                FreeTrailingPeriodToggle() // VoiceInk-Free
                    .searchAnchor(.freeTrailingPeriod)'
    replace_line "$SEARCH_ANCHORS" \
        '    static let smartPunctuation = SearchAnchor("smartPunctuation")' \
        '    static let smartPunctuation = SearchAnchor("smartPunctuation")
    static let freeTrailingPeriod = SearchAnchor("freeTrailingPeriod") // VoiceInk-Free'
    replace_line "$APP_SEARCH" \
        '            Entry(String(localized: "Smart Punctuation"), pasting, .settings, "punctuation quotes dashes", anchor: .smartPunctuation),' \
        '            Entry(String(localized: "Smart Punctuation"), pasting, .settings, "punctuation quotes dashes", anchor: .smartPunctuation),
            Entry("Remove Trailing Period", pasting, .settings, "punctuation full stop dot end sentence", anchor: .freeTrailingPeriod), // VoiceInk-Free'
}

patch_command_templates() {
    log "command templates: Cmd+V by key code"
    # 9 is the key code that the default paste method uses.
    local templates="$REPO_ROOT/$COMMAND_TEMPLATES"
    [[ "$(grep -c '^                    keystroke "v" using command down$' "$templates")" == 3 ]] \
        || fail "expected 3 paste keystrokes in $COMMAND_TEMPLATES (upstream changed?)"
    sed -i '' 's/^                    keystroke "v" using command down$/                    key code 9 using command down/' "$templates"
    replace_line "$COMMAND_TEMPLATES" \
        "                printf \"%s\" \"\$VOICEINK_TRANSCRIPT\" | perl -CS -pe 's/(?<!\\\\.)\\\\.(\\\\s*)\$/\$1/' | pbcopy" \
        "                printf \"%s\" \"\$VOICEINK_TRANSCRIPT\" | perl -CS -0777 -pe 's/(?<!\\\\.)\\\\.(\\\\s*)\\\\z/\$1/' | pbcopy"
}

restore_patches() {
    local backup_dir="$1" f
    [[ -e "$backup_dir/.complete" ]] || { log "nothing to restore in $backup_dir"; return 0; }
    for f in "${PATCHED_FILES[@]}"; do
        cp -p "$backup_dir/$f" "$REPO_ROOT/$f"
        rm -f "$REPO_ROOT/$f.free"
    done
    rm -f "$REPO_ROOT/$PRESET_DST"
    for f in "${ADDED_SOURCES[@]}"; do
        rm -f "$REPO_ROOT/${f#*|}"
    done
    rm -rf "$backup_dir"
    log "original files restored"
}

verify_app() {
    local app="$1" plist value archs
    plist="$app/Contents/Info.plist"
    [[ -f "$plist" ]] || fail "no Info.plist in $app"

    value="$("$PLIST_BUDDY" -c "Print :SUEnableAutomaticChecks" "$plist")"
    [[ "$value" == "false" ]] || fail "SUEnableAutomaticChecks is '$value', expected false"

    value="$("$PLIST_BUDDY" -c "Print :SUFeedURL" "$plist")"
    [[ "$value" == "$FREE_FEED_URL" ]] || fail "SUFeedURL is '$value', expected $FREE_FEED_URL"

    grep -aqF "$FREE_RELEASES_URL" "$app/Contents/MacOS/VoiceInk" \
        || fail "Releases URL not found in the binary, Check for Updates patch missing"

    grep -aqF "$PRESET_MARKER" "$app/Contents/MacOS/VoiceInk" \
        || fail "fresh-install defaults not found in the binary, preset patch missing"

    grep -aqF "$GIGAAM_MARKER" "$app/Contents/MacOS/VoiceInk" \
        || fail "GigaAM onboarding not found in the binary, transcription model patch missing"

    grep -aqF "$REFINE_MARKER" "$app/Contents/MacOS/VoiceInk" \
        || fail "Refine Mini card not found in the binary, onboarding download patch missing"

    for value in "$TAIL_MARKER" "$RUSSIAN_MARKER" "$PERIOD_MARKER" "$TEMPLATE_MARKER"; do
        # In a UTF-8 locale grep does not find Cyrillic text next to the NUL bytes of a binary.
        LC_ALL=C grep -aqF "$value" "$app/Contents/MacOS/VoiceInk" \
            || fail "'$value' not found in the binary, a dictation patch is missing"
    done

    archs="$(lipo -archs "$app/Contents/MacOS/VoiceInk")"
    [[ "$archs" == "arm64" ]] || fail "binary architectures are '$archs', expected arm64"

    codesign --verify --deep --strict "$app" || fail "code signature is invalid"
    log "verified: automatic checks off, feed $FREE_FEED_URL, Check for Updates -> $FREE_RELEASES_URL, fresh-install defaults, onboarding downloads GigaAM and Refine Mini, dictation patches, arch $archs, signature valid"
}

[[ $# -eq 2 ]] || usage
case "$1" in
    apply) apply_patches "$2" ;;
    restore) restore_patches "$2" ;;
    verify) verify_app "$2" ;;
    *) usage ;;
esac
