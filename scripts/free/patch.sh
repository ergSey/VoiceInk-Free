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
# Onboarding files typed for FluidAudio (Parakeet) models, switched to transcribe.cpp (GigaAM) ones.
ONBOARDING_MODEL_FILES=("$ONBOARDING_COORDINATOR" "$ONBOARDING_FLOW" "$ONBOARDING_VIEW"
    "$ONBOARDING_MODEL_SCREEN" "$ONBOARDING_SETUP_CARD" "$ONBOARDING_DOWNLOAD_CARD")
PATCHED_FILES=("$INFO_PLIST" "$APP_DEFAULTS" "$LOCAL_XCCONFIG" "$UPDATER_VM" "$APP_ENTRY" "$ONBOARDING_STEPS"
    "$ONBOARDING_STEP_TEXTS" "$STARTER_MODES" "$MODEL_CATALOG" "${ONBOARDING_MODEL_FILES[@]}")
TRANSCRIPTION_MODEL="gigaam-multilingual-v2"
PRESET_SRC="scripts/free/FreeDefaultsPreset.swift"
PRESET_DST="VoiceInk/App/Configuration/FreeDefaultsPreset.swift"
PRESET_MARKER="VoiceInkFree.defaultsPresetPending"
# Texts that only the patched onboarding has; verify looks for them in the binary.
GIGAAM_MARKER="GigaAM Multilingual is not available."
REFINE_MARKER="Local AI enhancement for the Enhancement and Email modes."

log() { printf '[patch] %s\n' "$*"; }
fail() { printf '[patch] error: %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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
    touch "$backup_dir/.complete"
}

apply_patches() {
    local backup_dir="$1"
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

restore_patches() {
    local backup_dir="$1" f
    [[ -e "$backup_dir/.complete" ]] || { log "nothing to restore in $backup_dir"; return 0; }
    for f in "${PATCHED_FILES[@]}"; do
        cp -p "$backup_dir/$f" "$REPO_ROOT/$f"
    done
    rm -f "$REPO_ROOT/$PRESET_DST"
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

    archs="$(lipo -archs "$app/Contents/MacOS/VoiceInk")"
    [[ "$archs" == "arm64" ]] || fail "binary architectures are '$archs', expected arm64"

    codesign --verify --deep --strict "$app" || fail "code signature is invalid"
    log "verified: automatic checks off, feed $FREE_FEED_URL, Check for Updates -> $FREE_RELEASES_URL, fresh-install defaults, onboarding downloads GigaAM and Refine Mini, arch $archs, signature valid"
}

[[ $# -eq 2 ]] || usage
case "$1" in
    apply) apply_patches "$2" ;;
    restore) restore_patches "$2" ;;
    verify) verify_app "$2" ;;
    *) usage ;;
esac
