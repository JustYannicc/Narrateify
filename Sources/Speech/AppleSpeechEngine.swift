import Foundation
import AVFoundation

/// macOS's built-in voices as a `SpeechEngine`: zero install, zero extra RAM,
/// always available — the end of every fallback chain. Uses the marker
/// callback to get real word timings for highlighting.
final class AppleSpeechEngine: SpeechEngine {
    let kind: SpeechEngineKind = .apple

    func supports(_ language: ReadingLanguage) -> Bool {
        !Self.installed(for: language).isEmpty
    }

    func voices(for language: ReadingLanguage) async -> [VoiceOption] {
        Self.installed(for: language)
            .sorted { lhs, rhs in
                // Exact locale and better quality first.
                let l = (lhs.language == language.code ? 0 : 1, -lhs.quality.rawValue)
                let r = (rhs.language == language.code ? 0 : 1, -rhs.quality.rawValue)
                return l != r ? l < r : lhs.name < rhs.name
            }
            .map(Self.option(for:))
    }

    static func option(for v: AVSpeechSynthesisVoice) -> VoiceOption {
        let tier = v.quality == .premium ? " ✦" : v.quality == .enhanced ? " +" : ""
        return VoiceOption(id: v.identifier, name: "\(v.name)\(tier) (\(v.language))", languages: [v.language])
    }

    // `speechVoices()` is slow-ish and called per section and per settings
    // render, so cache the filtered list per language until voices change.
    private static let cacheLock = NSLock()
    private static var cache: [String: [AVSpeechSynthesisVoice]] = [:]
    private static let invalidator: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil
    ) { _ in cacheLock.withLock { cache.removeAll() } }

    private static func installed(for language: ReadingLanguage) -> [AVSpeechSynthesisVoice] {
        _ = invalidator
        return cacheLock.withLock {
            if let hit = cache[language.code] { return hit }
            let voices = AVSpeechSynthesisVoice.speechVoices().filter { matches($0, language) }
            cache[language.code] = voices
            return voices
        }
    }

    /// Best installed voice for `language` — used when a route has no voice.
    static func defaultVoice(for language: ReadingLanguage) -> String? {
        let all = installed(for: language)
        let exact = all.filter { $0.language == language.code }
        return (exact.max { $0.quality.rawValue < $1.quality.rawValue }
                ?? all.max { $0.quality.rawValue < $1.quality.rawValue })?.identifier
    }

    func synthesize(_ text: String, language: ReadingLanguage, voiceID: String) async throws -> SynthesizedSpeech {
        let utterance = AVSpeechUtterance(string: text)
        let voice = AVSpeechSynthesisVoice(identifier: voiceID)
            ?? Self.defaultVoice(for: language).flatMap(AVSpeechSynthesisVoice.init(identifier:))
        guard let voice else { throw SpeechEngineError.unsupportedLanguage(language.code) }
        utterance.voice = voice

        let synth = AVSpeechSynthesizer()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("narrateify-apple-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        // Keep the synthesizer alive until completion, including when the
        // framework drops its callbacks without delivering a final buffer.
        defer { withExtendedLifetime(synth) {} }
        return try await withCheckedThrowingContinuation { continuation in
            let writer = AppleSpeechWriter(url: url, continuation: continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { writer.timeout() }
            synth.write(utterance, toBufferCallback: writer.write, toMarkerCallback: writer.mark)
        }
    }

    private static func matches(_ voice: AVSpeechSynthesisVoice, _ language: ReadingLanguage) -> Bool {
        // Skip novelty (Bells, Bad News…) and Eloquence (Grandma, Eddy…) voices —
        // nobody wants to read an article in them.
        let id = voice.identifier
        guard !id.contains("speech.synthesis.voice"), !id.hasPrefix("com.apple.eloquence") else { return false }
        return language.matches(localeTag: voice.language)
    }
}

/// Audio, marker and timeout callbacks can arrive on different queues.
/// Only the first terminal event may close the file and resume the reader.
private final class AppleSpeechWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var continuation: CheckedContinuation<SynthesizedSpeech, Error>?
    private var file: AVAudioFile?
    private var marks: [(range: NSRange, byte: Int)] = []
    private var bytesPerSecond: Double = 0

    init(url: URL, continuation: CheckedContinuation<SynthesizedSpeech, Error>) {
        self.url = url
        self.continuation = continuation
    }

    func mark(_ markers: [AVSpeechSynthesisMarker]) {
        lock.withLock {
            guard continuation != nil else { return }
            for m in markers where m.mark == .word {
                marks.append((m.textRange, m.byteSampleOffset))
            }
        }
    }

    func timeout() {
        lock.withLock { fail("Apple speech timed out. Try another voice in Settings → Reading.") }
    }

    func write(_ buffer: AVAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard continuation != nil else { return }
        guard let pcm = buffer as? AVAudioPCMBuffer else { return fail("Unexpected Apple audio format") }
        do {
            // macOS 27 sends a single frame at the end, older versions send zero.
            if pcm.frameLength <= 1 {
                guard file != nil else { return fail("Apple returned no audio") }
                file = nil
                let data = try Data(contentsOf: url)
                guard !data.isEmpty else { return fail("Apple returned no audio") }
                continuation?.resume(returning: SynthesizedSpeech(audio: data, fileExtension: "wav", words: words))
                continuation = nil
                return
            }
            if file == nil {
                bytesPerSecond = pcm.format.sampleRate * Double(pcm.format.streamDescription.pointee.mBytesPerFrame)
                file = try AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                       commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
            }
            try file?.write(from: pcm)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func fail(_ message: String) {
        file = nil
        continuation?.resume(throwing: SpeechEngineError.synthesisFailed(message))
        continuation = nil
    }

    // Marker offsets are bytes into the PCM stream.
    private var words: [WordTiming] {
        marks.enumerated().map { i, m in
            let start = Double(m.byte) / bytesPerSecond
            let end = i + 1 < marks.count ? Double(marks[i + 1].byte) / bytesPerSecond : start + 0.3
            return WordTiming(range: m.range, start: start, duration: max(0.05, end - start))
        }
    }
}
