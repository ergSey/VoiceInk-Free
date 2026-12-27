import Carbon.HIToolbox
import Foundation
import SwiftUI

// VoiceInk-Free: default setup for fresh installs.
// Copied into VoiceInk/App/Configuration/ by scripts/free/patch.sh at build time; not part of upstream.
//
// - Primary recording shortcut: Left Option, seeded before onboarding (onboarding can still change it).
// - Cancel recording: Escape, the built-in default (left unset on purpose).
// - Onboarding downloads GigaAM Multilingual instead of Parakeet Ultra (switched by patch.sh) together
//   with VoiceInk Refine Mini, shows both downloads on its model step and waits for them to finish.
// - Once, after onboarding finishes: Dictation, Enhancement and Email modes with GigaAM Multilingual
//   transcription, Russian for Dictation and Enhancement, auto-detect for Email, Dictation as the
//   default mode.
// - Enhancement and Email use VoiceInk Refine Mini, or the AI provider connected during onboarding.
//   Refine Mini does not officially support Russian and can change spoken numbers, so Enhancement
//   is only used when picked explicitly.
// - Cloud transcription chosen during onboarding is kept.
//
// Existing installs (any onboarding or mode data already stored) are never touched.
enum FreeDefaultsPreset {
    static let pendingKey = "VoiceInkFree.defaultsPresetPending"

    private static let dictationId = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    private static let enhancementId = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
    private static let emailId = UUID(uuidString: "10000000-0000-0000-0000-000000000003")!

    /// The model onboarding downloads; patch.sh sets it to GigaAM Multilingual.
    private static let transcriptionModelName = StarterModeFactory.defaultTranscriptionModelName

    /// The enhancement model used by the preset modes and downloaded during onboarding.
    static let refineService = VoiceInkRefineService.mini

    private static let freshInstallMarkers = [
        OnboardingSettings.completedV2Key,
        OnboardingSettings.preparedV2Key,
        "hasCompletedOnboarding",
        "modeConfigurationsV2",
        "powerModeConfigurationsV2",
    ]

    /// Call right after `AppDefaults.registerDefaults()`, before `OnboardingV2Migration.prepareIfNeeded()`.
    static func prepareFreshInstall(defaults: UserDefaults = .standard) {
        guard let bundleId = Bundle.main.bundleIdentifier else { return }
        let stored = defaults.persistentDomain(forName: bundleId) ?? [:]
        guard freshInstallMarkers.allSatisfy({ stored[$0] == nil }) else { return }

        defaults.set(true, forKey: pendingKey)

        let primaryKey = ShortcutAction.primaryRecording.userDefaultsKey
        let leftOption = Shortcut.modifierOnly(keyCode: UInt16(kVK_Option), modifierFlags: [.option])
        if stored[primaryKey] == nil, let data = try? JSONEncoder().encode(leftOption) {
            defaults.set(data, forKey: primaryKey)
        }
    }

    /// Whether this is a fresh VoiceInk-Free install whose onboarding should also fetch VoiceInk Refine.
    static var isFreshInstallOnboarding: Bool {
        UserDefaults.standard.bool(forKey: pendingKey)
    }

    /// Call when onboarding starts its transcription model download: VoiceInk Refine downloads alongside.
    @MainActor
    static func startRefineDownload() {
        guard isFreshInstallOnboarding else { return }
        refineService.startDownload()
    }

    /// Call when the main window appears. Does nothing until onboarding is complete, then runs once.
    @MainActor
    static func applyModesIfPending(enhancementService: AIEnhancementService, defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: pendingKey),
            defaults.bool(forKey: OnboardingSettings.completedV2Key)
        else { return }
        defaults.removeObject(forKey: pendingKey)

        let kinds: [StarterModeKind] = [.clean, .enhance, .email]
        let seeded = StarterModePromptSeeder.ensurePrompts(for: kinds, in: enhancementService.customPrompts)
        if seeded.didChange {
            enhancementService.customPrompts = seeded.prompts
        }

        let manager = ModeManager.shared
        // A different model here means cloud transcription was set up, so GigaAM may not be on disk.
        let cloudMode = manager.getConfiguration(with: dictationId).flatMap { mode in
            (mode.selectedTranscriptionModelName ?? transcriptionModelName) == transcriptionModelName ? nil : mode
        }

        // Onboarding adds the Enhancement mode only when an AI provider was connected.
        let aiMode = manager.getConfiguration(with: enhancementId)
        let aiProvider = aiMode?.selectedAIProvider.flatMap(AIProvider.init(rawValue:))

        StarterModeFactory.install(
            kinds: kinds,
            provider: aiProvider ?? .voiceInkRefine,
            modelName: aiProvider == nil ? refineService.modelName : aiMode?.selectedAIModel,
            transcriptionModelName: cloudMode?.selectedTranscriptionModelName ?? transcriptionModelName,
            isRealtimeTranscriptionEnabled: cloudMode?.isRealtimeTranscriptionEnabled ?? false,
            selectedLanguage: cloudMode.map { $0.selectedLanguage ?? "auto" } ?? "ru"
        )

        let updated = manager.configurations.map { config -> ModeConfig in
            var config = config
            if config.id == emailId, cloudMode == nil {
                config.selectedLanguage = "auto"
            }
            return config
        }
        manager.replaceConfigurations(updated)

        for id in [dictationId, enhancementId, emailId] {
            ShortcutStore.removeShortcutStorage(for: .mode(id))
        }

        manager.setAsDefault(configId: dictationId)
        manager.setActiveConfiguration(manager.getConfiguration(with: dictationId))
    }
}

/// VoiceInk-Free: VoiceInk Refine download card for the onboarding model step (fresh installs only).
struct FreeRefineDownloadCard: View {
    @ObservedObject private var refine = FreeDefaultsPreset.refineService

    var body: some View {
        if FreeDefaultsPreset.isFreshInstallOnboarding {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.title2.weight(.semibold))
                            .foregroundColor(AppTheme.Accent.primary)
                            .frame(width: 38, height: 38)

                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: refine.modelName)
                                .font(.title2.weight(.semibold))
                                .foregroundColor(AppTheme.Text.primary)

                            Text(verbatim: "Local AI enhancement for the Enhancement and Email modes.")
                                .font(.callout)
                                .foregroundColor(AppTheme.Text.secondary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)

                    statusControl
                        .fixedSize()
                }

                if let note {
                    Text(verbatim: note)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(AppTheme.Text.secondary)
                }

                if refine.isDownloading {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(verbatim: "Downloading \(downloadSize)...")
                                .lineLimit(1)
                            Spacer()
                            Text(refine.downloadProgress, format: .percent.precision(.fractionLength(0)))
                                .fontDesign(.monospaced)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(AppTheme.Text.secondary)

                        ProgressView(value: refine.downloadProgress)
                            .progressViewStyle(.linear)
                    }
                }
            }
            .padding(20)
            .background(AppGroupedCardBackground())
        }
    }

    private var downloadSize: String {
        ByteCountFormatter.string(fromByteCount: refine.model.totalBytes, countStyle: .file)
    }

    private var note: String? {
        if let unavailable = refine.unavailableDescription {
            return unavailable
        }
        if let error = refine.downloadError {
            return error
        }
        return nil
    }

    @ViewBuilder
    private var statusControl: some View {
        if refine.availability != .available {
            EmptyView()
        } else if refine.isDownloaded, !refine.isDownloading {
            HStack(spacing: 6) {
                OnboardingDoneMark(size: 20)
                Text(verbatim: "Downloaded")
                    .font(.callout.weight(.semibold))
                    .foregroundColor(AppTheme.Text.primary)
            }
        } else {
            Button {
                if refine.isDownloading {
                    refine.cancelDownload()
                } else {
                    refine.startDownload()
                }
            } label: {
                Label {
                    Text(verbatim: refine.isDownloading ? "Cancel" : "Download Model")
                } icon: {
                    Image(systemName: refine.isDownloading ? "xmark" : "arrow.down")
                }
            }
            .glassButton(prominent: !refine.isDownloading, .regular)
        }
    }
}
