import AVFoundation
import Foundation
import Testing
@testable import FennecKit

@Test func existingAudioCannotBeOverwrittenEvenByRecovery() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let url = fixture.root.appendingPathComponent("original.wav")
    let writer = try WAVWriter(destination: url, sampleRate: 16_000)
    try writer.append([0.5]); _ = try writer.finish()
    let bytes = try Data(contentsOf: url)
    #expect(throws: (any Error).self) { _ = try WAVWriter(destination: url, sampleRate: 16_000) }
    let temporary = url.appendingPathExtension("tmp")
    try bytes.write(to: temporary)
    #expect(throws: (any Error).self) { try WAVWriter.recover(temporary: temporary, destination: url) }
    #expect(try Data(contentsOf: url) == bytes)
    #expect(FileManager.default.fileExists(atPath: temporary.path))
}

@Test func silenceContinuesUntilExplicitFinish() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let take = try fixture.begin(), url = try fixture.store.url(for: take.path)
    let writer = try WAVWriter(destination: url, sampleRate: 16_000)
    let silence = [Float](repeating: 0, count: 160_000)
    for _ in 0..<60 { try writer.append(silence) }
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(try WAVInfo.read(url.appendingPathExtension("tmp")).duration == 600)
    let info = try writer.finish()
    #expect(info.duration == 600)
    #expect(info.rmsDB == -120)
}

@Test func headerPromotesToRF64WithoutChangingAudioOffset() {
    let small = WAVWriter.header(rate: 48_000, bytes: 2)
    let large = WAVWriter.header(rate: 48_000, bytes: UInt64(UInt32.max) + 1)
    #expect(small.count == 80 && large.count == 80)
    #expect(String(data: small[0..<4], encoding: .ascii) == "RIFF")
    #expect(String(data: large[0..<4], encoding: .ascii) == "RF64")
    #expect(String(data: large[12..<16], encoding: .ascii) == "ds64")
    #expect(Array(large[28..<36]) == [0, 0, 0, 0, 1, 0, 0, 0]) // 64-bit data size, little-endian.
    #expect(large[48..<76] == small[48..<76])
}

@Test func nativeAudioReaderAcceptsRF64() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    var header = WAVWriter.header(rate: 16_000, bytes: 6)
    func replace<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
        var value = value.littleEndian
        withUnsafeBytes(of: &value) { header.replaceSubrange(offset..<offset + $0.count, with: $0) }
    }
    header.replaceSubrange(0..<4, with: Array("RF64".utf8))
    header.replaceSubrange(12..<16, with: Array("ds64".utf8))
    replace(4, UInt32.max); replace(20, UInt64(78)); replace(28, UInt64(6)); replace(36, UInt64(3)); replace(76, UInt32.max)
    header.append(contentsOf: [0, 1, 0, 2, 0, 3])
    let url = fixture.root.appendingPathComponent("rf64.wav")
    try header.write(to: url)
    let native = try AVAudioFile(forReading: url)
    #expect(native.length == 3)
    #expect(try WAVInfo.read(url).frames == 3)
}

@Test func pauseCuttingPreservesShortPausesAndPadsSpeech() {
    let tone = [Float](repeating: 0.3, count: 8_000)
    let leading = [Float](repeating: 0, count: 16_000)
    let short = [Float](repeating: 0, count: 14_400) // 900 ms.
    let long = [Float](repeating: 0, count: 32_000) // 2 s.
    let raw = leading + tone + short + tone + long + tone + leading
    let (cut, count, noSpeech) = AudioProcessor.cutPauses(raw)
    #expect(count == 1 && !noSpeech)
    #expect(cut.count == 3_200 + tone.count * 3 + short.count + 11_200 + 3_200)
    #expect(Array(cut[3_200..<11_200]) == tone)
    let threshold = [Float](repeating: 0, count: 17_600) // Exactly 1,100 ms stays intact.
    let (uncut, thresholdCount, _) = AudioProcessor.cutPauses(leading + tone + threshold + tone + leading)
    #expect(thresholdCount == 0)
    #expect(uncut.count == 3_200 + tone.count * 2 + threshold.count + 3_200)
}

@Test func noiseFloorAndNoSpeechRetainQuietAudio() {
    let noise = (0..<16_000).map { Float($0.isMultiple(of: 2) ? 0.002 : -0.002) }
    let tone = (0..<8_000).map { Float(sin(Double($0) * 0.2) * 0.2) }
    let raw = noise + tone + noise + noise + tone + noise
    let (_, count, noSpeech) = AudioProcessor.cutPauses(raw)
    #expect(count == 1 && !noSpeech)
    let (unchanged, zero, silent) = AudioProcessor.cutPauses(noise)
    #expect(unchanged == noise && zero == 0 && silent)
    let click = noise + [Float](repeating: 0.8, count: 320) + noise
    let (noClickCut, _, clickIsNotSpeech) = AudioProcessor.cutPauses(click)
    #expect(clickIsNotSpeech && noClickCut == click)
}

@Test func processingResamplesAndKeepsRawAndEarlierAttempts() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let take = try fixture.begin(), raw = try fixture.store.url(for: take.path)
    let writer = try WAVWriter(destination: raw, sampleRate: 48_000)
    let samples = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 48_000) * 0.2) }
    try writer.append(samples); _ = try writer.finish()
    let original = try Data(contentsOf: raw)
    let processed = fixture.root.appendingPathComponent("processed.wav")
    let result = try AudioProcessor.process(raw: raw, destination: processed)
    let info = try WAVInfo.read(processed)
    #expect(info.sampleRate == 16_000)
    #expect(abs(info.duration - 1) < 0.01)
    #expect(result.noSpeech) // Constant energy: retain the whole signal, conservatively.
    let native = try AVAudioFile(forReading: processed)
    #expect(native.fileFormat.channelCount == 1)
    #expect(native.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
    #expect(try Data(contentsOf: raw) == original)
    let processedBytes = try Data(contentsOf: processed)
    #expect(throws: (any Error).self) { _ = try AudioProcessor.process(raw: raw, destination: processed) }
    #expect(try Data(contentsOf: processed) == processedBytes)
}
