import XCTest
@testable import Narrateify

@MainActor
final class SpeechMigrationTests: XCTestCase {
    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "speech-migration-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testRetiredModelAloneKeepsVoicesAndNotifiesOnce() throws {
        for model in ["tts-1", "tts-1-hd", "gpt-4o-mini-tts", "gpt-4o-mini-tts-2025-12-15"] {
            let defaults = try isolatedDefaults()
            let original = ReadingSettings(defaults: defaults)
            XCTAssertNil(original.speechNotice)
            original.profiles = [.init(language: .germanDE, routes: [.init(engine: .supertonic, voiceID: "M2")])]
            defaults.set(model, forKey: "openAIModel")
            defaults.set("echo", forKey: "openAIVoice")
            defaults.set(true, forKey: "translateEnabled")
            let next = ReadingSettings(defaults: defaults)
            XCTAssertEqual(next.profiles, original.profiles)
            XCTAssertEqual(next.speechNotice, [])
            XCTAssertNil(defaults.string(forKey: "openAIModel"))
            XCTAssertNil(defaults.string(forKey: "openAIVoice"))
            XCTAssertTrue(defaults.bool(forKey: "translateEnabled"))
            next.dismissSpeechNotice()
            XCTAssertNil(ReadingSettings(defaults: defaults).speechNotice)
        }
    }

    func testDefaultModelWithSavedRouteSurvivesRelaunch() throws {
        let defaults = try isolatedDefaults()
        defaults.set(Data("""
        [{"language":{"code":"en-US"},"routes":[{"engine":"openAI","voiceID":"alloy"}]},
         {"language":{"code":"de-DE"},"routes":[{"engine":"edge","voiceID":"custom"},
             {"engine":"openAI","voiceID":"nova"},{"engine":"elevenLabs","voiceID":"saved"},
             {"engine":"apple","voiceID":"chosen"}]},
         {"language":{"code":"fr-FR"},"routes":[{"engine":"supertonic","voiceID":"F3"}]}]
        """.utf8), forKey: "readingProfiles.v1")
        let migrated = ReadingSettings(defaults: defaults)
        XCTAssertEqual(migrated.languages.map(\.code), ["en-US", "de-DE", "fr-FR"])
        XCTAssertEqual(migrated.profile(for: .englishUS).routes.map(\.engine), [.apple])
        XCTAssertEqual(migrated.profile(for: .germanDE).routes.map(\.id), ["edge:custom", "apple:chosen", "elevenLabs:saved"])
        XCTAssertEqual(migrated.profiles.last?.routes.map(\.id), ["supertonic:F3"])
        let relaunched = ReadingSettings(defaults: defaults)
        XCTAssertEqual(relaunched.profiles, migrated.profiles)
        XCTAssertEqual(relaunched.speechNotice, [.apple])
        relaunched.dismissSpeechNotice()
        XCTAssertNil(ReadingSettings(defaults: defaults).speechNotice)
    }

    func testLegacyProviderAloneGetsLocalVoicesOnce() throws {
        let defaults = try isolatedDefaults()
        defaults.set("openAI", forKey: "ttsProvider")
        let settings = ReadingSettings(defaults: defaults)
        XCTAssertNotNil(settings.speechNotice)
        XCTAssertFalse(settings.profiles.isEmpty)
        XCTAssertTrue(settings.profiles.allSatisfy { $0.routes.count == 1 && $0.routes[0].engine.isLocal })
        XCTAssertNil(defaults.string(forKey: "ttsProvider"))
        settings.dismissSpeechNotice()
        let relaunched = ReadingSettings(defaults: defaults)
        XCTAssertEqual(relaunched.profiles, settings.profiles)
        XCTAssertNil(relaunched.speechNotice)
    }

    func testKeepsFreeFallbackOrderAndVoiceChoices() {
        let data = Data("""
        [{"language":{"code":"en-US"},"routes":[{"engine":"openAI","voiceID":"alloy"},
          {"engine":"edge","voiceID":"custom"},{"engine":"supertonic","voiceID":"F2"},
          {"engine":"apple","voiceID":"saved"}]}]
        """.utf8)
        let result = SpeechMigration(data: data, appleVoice: { _ in "default" })
        XCTAssertEqual(result.profiles?.first?.routes.map(\.id), ["edge:custom", "supertonic:F2", "apple:saved"])
    }

    func testStaleV1ProviderDoesNotReplaceV2Defaults() throws {
        let defaults = try isolatedDefaults()
        defaults.set("openAI", forKey: "ttsProvider")
        defaults.set(true, forKey: "migratedToPlainEdgeVoices")
        let settings = ReadingSettings(defaults: defaults)
        XCTAssertEqual(settings.profiles, ReadingSettings.initialLanguages().map(ReadingSettings.defaultProfile))
        XCTAssertNil(defaults.data(forKey: "readingProfiles.v1"))
        XCTAssertNil(defaults.string(forKey: "ttsProvider"))
    }

    func testPaidFallbackDefersToLocalWithoutReorderingFreeVoices() {
        let data = Data("""
        [{"language":{"code":"en-US"},"routes":[{"engine":"openAI","voiceID":"alloy"},
          {"engine":"elevenLabs","voiceID":"paid"},{"engine":"edge","voiceID":"custom"},
          {"engine":"supertonic","voiceID":"F2"},{"engine":"apple","voiceID":"saved"}]}]
        """.utf8)
        let result = SpeechMigration(data: data, appleVoice: { _ in "default" })
        XCTAssertEqual(result.profiles?.first?.routes.map(\.id),
                       ["edge:custom", "supertonic:F2", "apple:saved", "elevenLabs:paid"])
    }

    func testMissingAppleLanguageUsesLocalModelWithoutAddingCloud() throws {
        let data = Data("""
        [{"language":{"code":"et-EE"},"routes":[{"engine":"openAI","voiceID":"nova"}]}]
        """.utf8)
        let result = SpeechMigration(data: data, appleVoice: { _ in nil })
        XCTAssertEqual(result.profiles?.first?.routes.map(\.id), ["supertonic:F1"])
        XCTAssertEqual(result.replacements, [.supertonic])
    }

    func testMigratedVoiceProducesAudioOffline() async throws {
        let data = Data("""
        [{"language":{"code":"en-US"},"routes":[{"engine":"openAI","voiceID":"alloy"}]}]
        """.utf8)
        let profile = try XCTUnwrap(SpeechMigration(data: data).profiles?.first)
        try XCTSkipUnless(AppleSpeechEngine().supports(.englishUS), "No English system voice installed")
        let section = ReadingSection(id: 0, text: "A short reading test. Here is another sentence.", language: .englishUS)
        let result = try await SpeechRouter(engines: [AppleSpeechEngine()]).synthesize(section, profile: profile)
        let audio = try SectionDecoder.decode(result.speech, section: section)
        XCTAssertGreaterThan(audio.duration, 1)
        let lastWord = (section.text as NSString).range(of: "sentence")
        XCTAssertTrue(result.speech.words.contains { NSIntersectionRange($0.range, lastWord).length > 0 })
        let samples = try XCTUnwrap(audio.buffer.floatChannelData?[0])
        XCTAssertTrue((0..<Int(audio.buffer.frameLength)).contains { abs(samples[$0]) > 0.001 })
    }

    func testRetiredAPISelectionFailsBeforeSynthesis() throws {
        XCTAssertThrowsError(try LocalAPI.shared.engineKind("Open-AI")) { error in
            XCTAssertEqual((error as? LocalAPI.APIError)?.status, 400)
            XCTAssertTrue((error as? LocalAPI.APIError)?.message.contains("retired") == true)
        }
        XCTAssertFalse(SpeechEngineKind.allCases.map(\.rawValue).contains("openAI"))
        XCTAssertEqual(try LocalAPI.shared.engineKind("apple"), .apple)
    }
}
