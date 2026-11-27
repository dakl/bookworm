import Foundation

/// What speaks. `rawValue` is its name in the engine.
enum VoiceModel: String, CaseIterable {
    case kokoro, pocket

    var name: String { self == .kokoro ? "Kokoro" : "Pocket TTS" }

    var detail: String {
        switch self {
        case .kokoro: "Small and steady. Reads numbers by rule."
        case .pocket: "A more natural voice. Needs help with numbers and symbols."
        }
    }

    var defaultVoice: String { self == .kokoro ? "bm_george" : "peter_yearsley" }

    /// Each model keeps its own voice. Kokoro's key is from before there was a choice.
    private var voiceKey: String { self == .kokoro ? "voice" : "pocketVoice" }
    var savedVoice: String { UserDefaults.standard.string(forKey: voiceKey) ?? defaultVoice }
    func save(voice: String) { UserDefaults.standard.set(voice, forKey: voiceKey) }

    static var saved: VoiceModel {
        UserDefaults.standard.string(forKey: "model").flatMap(VoiceModel.init) ?? .kokoro
    }

    /// "bm_george" is a British man: "George (UK)". "peter_yearsley" is "Peter Yearsley".
    func voiceName(_ id: String) -> String {
        switch self {
        case .kokoro: id.dropFirst(3).capitalized + (id.hasPrefix("b") ? " (UK)" : " (US)")
        case .pocket: id.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
