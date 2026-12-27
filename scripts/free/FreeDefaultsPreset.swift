import Carbon.HIToolbox
import Foundation

// VoiceInk-Free: default setup for fresh installs.
// Copied into VoiceInk/App/Configuration/ by scripts/free/patch.sh at build time; not part of upstream.
//
// - Primary recording shortcut: Left Option, seeded before onboarding (onboarding can still change it).
// - Cancel recording: Escape, the built-in default (left unset on purpose).
// - Onboarding downloads GigaAM Multilingual instead of Parakeet Ultra (switched by patch.sh) and
//   nothing else: VoiceInk Refine is not downloaded.
// - Once, after onboarding finishes: Dictation, Enhancement and Email modes with GigaAM Multilingual
//   transcription, Russian for Dictation and Enhancement, auto-detect for Email, Dictation as the
//   default mode.
// - Enhancement and Email use the AI provider connected during onboarding. Without one they point to
//   VoiceInk Refine Mini and paste the plain transcript until it is downloaded in AI Models.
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
            modelName: aiProvider == nil ? VoiceInkRefineService.mini.modelName : aiMode?.selectedAIModel,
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
