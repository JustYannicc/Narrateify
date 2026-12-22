import Foundation

/// Reads ElevenLabs settings on demand so changes apply immediately.
final class ElevenLabsSpeechEngine: SpeechEngine {
    let kind: SpeechEngineKind = .elevenLabs

    struct Config {
        var apiKey: String
        var modelId: String
        var settings: ElevenLabsClient.VoiceSettings
        var voices: [ElevenLabsClient.Voice]
        /// Used when a route has no voice picked yet.
        var defaultVoice: String
        /// Fetches `voices` when Settings → Cloud hasn't yet.
        var loadVoices: @MainActor () async -> [ElevenLabsClient.Voice]
    }
    private let config: @MainActor () -> Config

    init(config: @escaping @MainActor () -> Config) { self.config = config }

    // The multilingual/flash models cover both of our languages and many more.
    func supports(_ language: ReadingLanguage) -> Bool { true }
    // Only read from the main actor (router, settings UI).
    var unavailableReason: String? {
        MainActor.assumeIsolated { config().apiKey.isEmpty } ? "Add an API key in Settings → Cloud" : nil
    }

    /// Loads the list on demand, so picking ElevenLabs for a language works
    /// without visiting Settings → Cloud first.
    @MainActor
    func voices(for language: ReadingLanguage) async -> [VoiceOption] {
        let c = config()
        let list = c.voices.isEmpty && !c.apiKey.isEmpty ? await c.loadVoices() : c.voices
        return list.map { VoiceOption(id: $0.voiceId, name: $0.name, languages: ["*"]) }
    }

    func synthesize(_ text: String, language: ReadingLanguage, voiceID: String) async throws -> SynthesizedSpeech {
        let c = await MainActor.run { config() }
        guard !c.apiKey.isEmpty else { throw SpeechEngineError.notInstalled("ElevenLabs API key missing") }
        var settings = c.settings
        settings.speed = 1.0   // playback applies speed
        let client = ElevenLabsClient(apiKey: c.apiKey, voiceId: voiceID.isEmpty ? c.defaultVoice : voiceID, modelId: c.modelId, settings: settings)
        return try await cloudCall { SynthesizedSpeech(audio: try await client.synthesize(text: text),
                                                       fileExtension: "mp3", words: []) }
    }
}

/// Network failures and 5xx/429 bench the engine; other HTTP errors (bad key,
/// bad voice) are configuration problems that still fall through the chain.
/// A cancelled request is the reader skipping ahead, not an outage.
private func cloudCall(_ body: () async throws -> SynthesizedSpeech) async throws -> SynthesizedSpeech {
    do {
        return try await body()
    } catch is CancellationError {
        throw CancellationError()
    } catch let error as URLError {
        if error.code == .cancelled { throw CancellationError() }
        throw SpeechEngineError.serviceUnavailable(error.localizedDescription)
    } catch {
        if let code = httpStatus(of: error), code == 429 || code >= 500 {
            throw SpeechEngineError.serviceUnavailable(error.localizedDescription)
        }
        throw SpeechEngineError.synthesisFailed(error.localizedDescription)
    }
}

private func httpStatus(of error: Error) -> Int? {
    switch error {
    case ElevenLabsClient.ClientError.http(let code, _): return code
    default: return nil
    }
}
