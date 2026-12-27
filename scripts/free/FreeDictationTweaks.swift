import CoreAudio
import Foundation

// VoiceInk-Free: small dictation fixes picked from other VoiceInk forks.
// Copied into VoiceInk/Features/Recording/Workflows/ by scripts/free/patch.sh at build time; not part
// of upstream.
enum FreeDictationTweaks {
    /// Milliseconds to keep recording after a dictation is stopped, 0 turns it off (default 300).
    static let recordingTailKey = "VoiceInkFree.recordingTailMilliseconds"
    /// Set to false to start recording without waiting for a Bluetooth microphone (default true).
    static let bluetoothWaitKey = "VoiceInkFree.waitForBluetoothMicrophone"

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

extension Recorder {
    /// Bluetooth headphones deliver silence while they switch from music to the microphone, so speech in
    /// that moment is lost. Waits for a live signal and gives up after two seconds. The recorder panel shows
    /// "starting" meanwhile; audio is already being written, and canceling works as usual.
    /// Idea: JobJob/VoiceInk 91dda579b.
    func waitForBluetoothMicrophone(while isCurrent: () -> Bool) async {
        guard UserDefaults.standard.object(forKey: FreeDictationTweaks.bluetoothWaitKey) as? Bool ?? true,
            let deviceID = deviceManager.activeRecordingDeviceID, Self.isBluetooth(deviceID)
        else { return }

        let started = ContinuousClock.now
        // One loud buffer can be a click of the switch itself: require a signal that lasts.
        var liveReadings = 0
        while liveReadings < 4, isCurrent() {
            guard ContinuousClock.now - started < .seconds(2) else {
                logger.warning("Bluetooth microphone gave no signal in 2 s, recording anyway")
                return
            }
            // Below -76 dB the samples round to almost nothing in 16-bit audio; a quiet room is louder.
            liveReadings = (recorder?.peakPower ?? -160) > -76 ? liveReadings + 1 : 0
            try? await Task.sleep(for: .milliseconds(25))
        }
        logger.notice("Bluetooth microphone wait: \(String(describing: ContinuousClock.now - started), privacy: .public)")
    }

    private static func isBluetooth(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}
