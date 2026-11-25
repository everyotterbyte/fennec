import AVFoundation
import Foundation
import Speech

public actor AppleTranscriber {
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?

    public init() {}

    public func assetsInstalled() async -> Bool {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else { return false }
        return await AssetInventory.status(forModules: [SpeechTranscriber(locale: locale, preset: .transcription)]) == .installed
    }

    public func prepare() async throws {
        if analyzer != nil { return }
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw FennecError("Apple SpeechTranscriber is unavailable for English on this Mac.")
        }
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        try await AssetInventory.reserve(locale: locale)
        if await AssetInventory.status(forModules: [module]) != .installed {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
            guard await AssetInventory.status(forModules: [module]) == .installed else {
                throw FennecError("Apple’s English speech assets are not installed. Check your connection and retry in Models.")
            }
        }
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        try await analyzer.prepareToAnalyze(in: nil)
        self.transcriber = module
        self.analyzer = analyzer
    }

    public func transcribe(_ url: URL) async throws -> (text: String, latency: Double) {
        try await prepare()
        guard let transcriber, let analyzer else { throw FennecError("Apple SpeechTranscriber is not ready.") }
        self.transcriber = nil; self.analyzer = nil
        let file = try AVAudioFile(forReading: url)
        let start = ContinuousClock.now
        let results = Task {
            var segments: [String] = []
            for try await result in transcriber.results {
                if result.isFinal {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { segments.append(text) }
                }
            }
            return segments.joined(separator: " ")
        }
        do {
            // File input performs format conversion and feeds bounded buffers.
            _ = try await analyzer.analyzeSequence(from: file)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            let text = try await results.value
            let elapsed = start.duration(to: .now)
            return (text, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        } catch {
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
