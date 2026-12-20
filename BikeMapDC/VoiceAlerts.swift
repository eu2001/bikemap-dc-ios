import AVFoundation
import SwiftUI

// MARK: - Avisos por voz
//
// Speaks safety alerts in Portuguese while recording a ride or following a
// planned route ("Atenção: via proibida para bicicleta", "entrando em área
// crítica"...). Works with the phone locked: the app is already running in
// the background for GPS, and "audio" is in UIBackgroundModes. Other audio
// (music, podcasts) is lowered while it speaks and comes back after.

let voiceAlertsKey = "voiceAlertsEnabled"

@MainActor
final class VoiceAlerts: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = VoiceAlerts()

    private let synth = AVSpeechSynthesizer()
    private var lastText = ""
    private var lastAt = Date.distantPast

    override init() {
        super.init()
        synth.delegate = self
    }

    var enabled: Bool {
        UserDefaults.standard.object(forKey: voiceAlertsKey) as? Bool ?? true
    }

    func say(_ text: String) {
        guard enabled else { return }
        // Don't repeat the same sentence within 20 s.
        if text == lastText, Date().timeIntervalSince(lastAt) < 20 { return }
        lastText = text; lastAt = Date()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt,
                                 options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: AppLanguage.isSpanish ? "es-US" : "en-US")
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        synth.speak(u)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            guard !self.synth.isSpeaking else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

// MARK: - Settings toggle (Perfil, next to "Avisar perto de pontos críticos")

struct VoiceAlertsToggle: View {
    @AppStorage(voiceAlertsKey) private var enabled = true
    var body: some View {
        Toggle(isOn: $enabled) {
            Label(L("Spoken alerts", "Avisos por voz"), systemImage: "speaker.wave.2.fill")
        }
    }
}
