import AVFoundation
import Darwin
import Foundation

public struct WAVInfo: Sendable {
    public let sampleRate: UInt32
    public let frames: UInt64
    public let peakDB: Double
    public let rmsDB: Double
    public let clipped: Bool
    public var duration: Double { Double(frames) / Double(sampleRate) }
    public init(sampleRate: UInt32, frames: UInt64, peakDB: Double, rmsDB: Double, clipped: Bool) {
        self.sampleRate = sampleRate; self.frames = frames; self.peakDB = peakDB; self.rmsDB = rmsDB; self.clipped = clipped
    }

    public static func read(_ url: URL) throws -> WAVInfo {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let header = try file.read(upToCount: 80) ?? Data()
        let rate = try validate(header)
        var frames: UInt64 = 0
        var peak = 0.0, energy = 0.0
        var clipped = false
        while let data = try file.read(upToCount: 65_536), !data.isEmpty {
            guard data.count.isMultiple(of: 2) else { throw FennecError("The WAV ends with an incomplete sample.") }
            for offset in stride(from: 0, to: data.count, by: 2) {
                let sample = Int16(bitPattern: UInt16(data[offset]) | UInt16(data[offset + 1]) << 8)
                let value = Double(sample) / 32768
                peak = max(peak, abs(value)); energy += value * value
                clipped = clipped || abs(Int(sample)) >= 32_760
            }
            frames += UInt64(data.count / 2)
        }
        return WAVInfo(sampleRate: rate, frames: frames, peakDB: db(peak), rmsDB: db(sqrt(energy / Double(max(1, frames)))), clipped: clipped)
    }

    fileprivate static func validate(_ header: Data) throws -> UInt32 {
        guard header.count == 80, ["RIFF", "RF64"].contains(String(data: header[0..<4], encoding: .ascii) ?? ""),
              String(data: header[8..<12], encoding: .ascii) == "WAVE",
              ["JUNK", "ds64"].contains(String(data: header[12..<16], encoding: .ascii) ?? ""), header.uint32(16) == 28,
              String(data: header[48..<52], encoding: .ascii) == "fmt ", header.uint32(52) == 16,
              header.uint16(56) == 1, header.uint16(58) == 1, header.uint16(70) == 16,
              String(data: header[72..<76], encoding: .ascii) == "data",
              (8_000...384_000).contains(header.uint32(60)) else {
            throw FennecError("This is not a Fennec mono 16-bit WAV. The file was kept.")
        }
        return header.uint32(60)
    }

    fileprivate static func db(_ amplitude: Double) -> Double { 20 * log10(max(amplitude, 0.000001)) }
}

// A serialized disk writer. The audio tap owns writes; stop waits for any write
// in progress. Exclusive creation and rename never replace an earlier take.
public final class WAVWriter: @unchecked Sendable {
    public let temporary: URL
    private let destination: URL
    private let rate: UInt32
    private let lock = NSLock()
    private var file: FileHandle?
    private var bytes: UInt64 = 0

    public init(destination: URL, sampleRate: Double) throws {
        guard sampleRate.isFinite, (8_000...384_000).contains(sampleRate) else { throw FennecError("The microphone’s sample rate is invalid.") }
        self.destination = destination
        self.temporary = destination.appendingPathExtension("tmp")
        self.rate = UInt32(sampleRate.rounded())
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw FennecError("A recording already exists at this path.") }
        let descriptor = open(temporary.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        self.file = handle
        try handle.write(contentsOf: Self.header(rate: rate, bytes: 0))
        try handle.synchronize()
    }

    public func append(_ samples: [Float]) throws {
        lock.lock(); defer { lock.unlock() }
        guard let file else { return } // A tap already in flight after stop.
        let addedBytes = UInt64(samples.count) * 2
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let value = sample.isFinite ? min(1, max(-1, sample)) : 0
            let pcm = Int16(max(-32768, min(32767, Int((value * 32768).rounded()))))
            data.appendLE(UInt16(bitPattern: pcm))
        }
        try file.seekToEnd()
        try file.write(contentsOf: data)
        bytes += addedBytes
        try file.seek(toOffset: 0)
        try file.write(contentsOf: Self.header(rate: rate, bytes: bytes))
        try file.synchronize()
    }

    public func finish() throws -> WAVInfo {
        lock.lock(); defer { lock.unlock() }
        if let file {
            // A failed append may have written samples before its header write
            // failed. Finalize from the actual file, preserving those samples.
            let size = try file.seekToEnd()
            let completeBytes = (size - 80) / 2 * 2
            try file.truncate(atOffset: 80 + completeBytes)
            try file.seek(toOffset: 0)
            try file.write(contentsOf: Self.header(rate: rate, bytes: completeBytes))
            try file.synchronize()
            try file.close()
            self.file = nil
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        return try WAVInfo.read(destination)
    }

    public static func recover(temporary: URL, destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw FennecError("Both the recording and its temporary file exist. Both files were kept.")
        }
        let file = try FileHandle(forUpdating: temporary)
        defer { try? file.close() }
        let rate = try WAVInfo.validate(try file.read(upToCount: 80) ?? Data())
        let size = try file.seekToEnd()
        guard size >= 80 else { throw FennecError("The interrupted WAV has an invalid size. The file was kept.") }
        let bytes = (size - 80) / 2 * 2
        // An interrupted two-byte sample is not audio; keep every complete one.
        try file.truncate(atOffset: 80 + bytes)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header(rate: rate, bytes: bytes))
        try file.synchronize()
        try file.close()
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    // Reserve ds64's space from the first block so crossing 4 GiB can promote
    // RIFF to RF64 in place, without stopping capture or moving any samples.
    // Format: https://tech.ebu.ch/files/live/sites/tech/files/shared/tech/tech3306v1_1.pdf
    static func header(rate: UInt32, bytes: UInt64) -> Data {
        let large = bytes > UInt64(UInt32.max) - 72
        var data = Data((large ? "RF64" : "RIFF").utf8)
        data.appendLE(large ? UInt32.max : UInt32(bytes + 72)); data.append(Data("WAVE".utf8))
        data.append(Data((large ? "ds64" : "JUNK").utf8)); data.appendLE(UInt32(28))
        data.appendLE(large ? bytes + 72 : UInt64(0)); data.appendLE(large ? bytes : UInt64(0))
        data.appendLE(large ? bytes / 2 : UInt64(0)); data.appendLE(UInt32(0))
        data.append(Data("fmt ".utf8))
        data.appendLE(UInt32(16)); data.appendLE(UInt16(1)); data.appendLE(UInt16(1))
        data.appendLE(rate); data.appendLE(rate * 2); data.appendLE(UInt16(2)); data.appendLE(UInt16(16))
        data.append(Data("data".utf8)); data.appendLE(large ? UInt32.max : UInt32(bytes))
        return data
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
    func uint16(_ offset: Int) -> UInt16 { UInt16(self[offset]) | UInt16(self[offset + 1]) << 8 }
    func uint32(_ offset: Int) -> UInt32 { UInt32(uint16(offset)) | UInt32(uint16(offset + 2)) << 16 }
}

public struct ProcessedAudio: Sendable {
    public let duration: Double
    public let pausesShortened: Int
    public let noSpeech: Bool
    public init(duration: Double, pausesShortened: Int, noSpeech: Bool) { self.duration = duration; self.pausesShortened = pausesShortened; self.noSpeech = noSpeech }
    public static let params = """
    {"algorithm":"energy_vad_v1","sample_rate":16000,"frame_ms":20,"noise_floor_percentile":20,"on_threshold_db":12,"off_threshold_db":6,"min_speech_ms":40,"pad_ms":200,"pause_threshold_ms":1100,"target_gap_ms":700}
    """
}

public enum AudioProcessor {
    public static func process(raw: URL, destination: URL) throws -> ProcessedAudio {
        let samples = try resample(raw)
        let (cut, pauses, noSpeech) = cutPauses(samples)
        let writer = try WAVWriter(destination: destination, sampleRate: 16_000)
        // Updating the header per block also makes a processing interruption safe.
        for offset in stride(from: 0, to: cut.count, by: 16_000) {
            try writer.append(Array(cut[offset..<min(cut.count, offset + 16_000)]))
        }
        let info = try writer.finish()
        return ProcessedAudio(duration: info.duration, pausesShortened: pauses, noSpeech: noSpeech)
    }

    private static func resample(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: format),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 8_192),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else {
            throw FennecError("Could not convert the recording to 16 kHz mono.")
        }
        var samples: [Float] = []
        var readError: Error?
        while true {
            var conversionError: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &conversionError) { count, status in
                do {
                    guard file.framePosition < file.length else { status.pointee = .endOfStream; return nil }
                    let remaining = AVAudioFrameCount(min(Int64(input.frameCapacity), file.length - file.framePosition))
                    try file.read(into: input, frameCount: min(count, remaining))
                    status.pointee = input.frameLength == 0 ? .endOfStream : .haveData
                    return input.frameLength == 0 ? nil : input
                } catch {
                    readError = error; status.pointee = .endOfStream; return nil
                }
            }
            if let readError { throw readError }
            if let conversionError { throw conversionError }
            if let channel = output.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }
            if status == .endOfStream { break }
            guard status == .haveData else { throw FennecError("Audio conversion stopped before the recording ended.") }
        }
        return samples
    }

    // At 16 kHz each frame is 320 samples. Keeping this pure makes boundary
    // behavior testable without a microphone or any downloaded speech assets.
    static func cutPauses(_ samples: [Float]) -> ([Float], Int, Bool) {
        guard !samples.isEmpty else { return (samples, 0, true) }
        let frame = 320
        let levels = stride(from: 0, to: samples.count, by: frame).map { start -> Double in
            let end = min(samples.count, start + frame)
            let energy = samples[start..<end].reduce(0.0) { $0 + Double($1) * Double($1) }
            return WAVInfo.db(sqrt(energy / Double(end - start)))
        }
        let sorted = levels.sorted()
        let position = Double(sorted.count - 1) * 0.2
        let lower = Int(position), upper = min(sorted.count - 1, Int(position) + 1)
        let floor = sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
        var segments: [Range<Int>] = []
        var start: Int?
        for (index, level) in levels.enumerated() {
            if start == nil && level >= floor + 12 { start = index }
            if let first = start, level < floor + 6 {
                if index - first >= 2 { segments.append(first * frame..<min(samples.count, index * frame)) }
                start = nil
            }
        }
        if let start, levels.count - start >= 2 { segments.append(start * frame..<samples.count) }
        guard let first = segments.first, let last = segments.last else { return (samples, 0, true) }
        var output: [Float] = []
        var cursor = max(0, first.lowerBound - 3_200)
        var pauses = 0
        for index in 1..<segments.count {
            let previous = segments[index - 1].upperBound, next = segments[index].lowerBound
            if next - previous > 17_600 {
                output.append(contentsOf: samples[cursor..<previous + 5_600])
                cursor = next - 5_600
                pauses += 1
            }
        }
        output.append(contentsOf: samples[cursor..<min(samples.count, last.upperBound + 3_200)])
        return (output, pauses, false)
    }
}
