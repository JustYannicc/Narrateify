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
                let voice = appleVoice(profile.language)
                let kind: SpeechEngineKind = voice == nil && SupertonicText.languageSet.contains(profile.language.base)
                    ? .supertonic : .apple
                replacements.append(kind)
                // Keep an existing local voice at the earlier of the two
                // positions. Never promote a paid or new online provider.
                if let existing = routes.firstIndex(where: { $0.engine == kind }) {
                    if existing > index {
                        let route = routes.remove(at: existing)
                        routes.insert(route, at: index)
                    }
                } else {
                    let id = kind == .apple ? (voice ?? "") : SupertonicEngine.defaultVoiceID
                    routes.insert(VoiceRoute(engine: kind, voiceID: id), at: index)
                }
            }
            result.append(LanguageProfile(language: profile.language, routes: routes))
        }
        profiles = result
    }
}
