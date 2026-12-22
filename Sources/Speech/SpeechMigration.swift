import Foundation

/// Read the old wire format before decoding the engine enum. Otherwise a
/// single retired route resets every language and voice in the array.
struct SpeechMigration {
    private struct SavedProfile: Decodable {
        struct Route: Decodable {
            let engine: String
            let voiceID: String
        }
        let language: ReadingLanguage
        let routes: [Route]
    }

    private(set) var profiles: [LanguageProfile]?
    private(set) var replacements: [SpeechEngineKind] = []

    static func localRoute(for language: ReadingLanguage,
                           appleVoice: (ReadingLanguage) -> String? = AppleSpeechEngine.defaultVoice) -> VoiceRoute {
        if let id = appleVoice(language) { return VoiceRoute(engine: .apple, voiceID: id) }
        if SupertonicText.languageSet.contains(language.base) {
            return VoiceRoute(engine: .supertonic, voiceID: SupertonicEngine.defaultVoiceID)
        }
        // macOS can gain voices later through System Settings.
        return VoiceRoute(engine: .apple, voiceID: "")
    }

    init(data: Data?, appleVoice: (ReadingLanguage) -> String? = AppleSpeechEngine.defaultVoice) {
        guard let data, let saved = try? JSONDecoder().decode([SavedProfile].self, from: data) else { return }
        var result: [LanguageProfile] = []
        for profile in saved {
            var routes: [VoiceRoute] = []
            var retiredIndex: Int?
            for route in profile.routes {
                if route.engine == "openAI" {
                    if retiredIndex == nil { retiredIndex = routes.count }
                } else if let engine = SpeechEngineKind(rawValue: route.engine) {
                    routes.append(VoiceRoute(engine: engine, voiceID: route.voiceID))
                } else {
                    return  // Don't rewrite an unrecognized format.
                }
            }
            if let index = retiredIndex {
                let local = Self.localRoute(for: profile.language, appleVoice: appleVoice)
                // Preserve the order of free fallbacks. Ensure there's a
                // local option before a paid route takes the retired slot.
                let paid = routes[index...].firstIndex { $0.engine.isCloudPaid } ?? routes.endIndex
                if let existing = routes.firstIndex(where: { $0.engine == local.engine }) {
                    if existing > paid {
                        // Move the paid route, not the local voice, so
                        // earlier free choices keep their relative order.
                        let fallback = routes.remove(at: paid)
                        routes.insert(fallback, at: existing)
                    }
                } else {
                    routes.insert(local, at: paid)
                }
                replacements.append(local.engine)
            }
            result.append(LanguageProfile(language: profile.language, routes: routes))
        }
        profiles = result
    }
}
