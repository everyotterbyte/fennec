import AVFoundation
import AudioToolbox
import CoreAudio
import FennecKit
import Foundation

enum InputDevice {
    static func devices() -> [(AudioDeviceID, Microphone)] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size)/MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0, let mic = try? describe(id) else { return nil }
            return (id, mic)
        }
    }
    static func selectedID() throws -> AudioDeviceID {
        if let uid = UserDefaults.standard.string(forKey: DefaultsKey.microphoneUID), !uid.isEmpty {
            guard let found = devices().first(where: { $0.1.uid == uid }) else { throw FennecError("The selected microphone is disconnected. Choose another in Settings.") }
            return found.0
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else {
            throw FennecError("No microphone is available. Connect one and try again.")
        }
        return device
    }
    static func current() throws -> Microphone { try describe(selectedID()) }
    private static func describe(_ device: AudioDeviceID) throws -> Microphone {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32
        func string(_ selector: AudioObjectPropertySelector) -> String {
            var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return "" }
            return value?.takeRetainedValue() as String? ?? ""
        }
        address.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport)
        let uid = string(kAudioDevicePropertyDeviceUID)
        guard !uid.isEmpty else { throw FennecError("Could not identify the microphone. Try reconnecting it.") }
        return Microphone(uid: uid, name: string(kAudioObjectPropertyName), manufacturer: string(kAudioObjectPropertyManufacturer), transport: String(transport))
    }
}

struct CaptureLevel: Sendable {
    let db: Double
    let elapsed: Double
}

// The input queue opens a device by UID without replacing AVAudioEngine's
// private aggregate of the system input and output devices.
@MainActor
protocol AudioCapture {
    func requestAccess() async -> Bool
    func microphone() throws -> Microphone
    func start(destination: URL, inputUID: String, onLevel: @escaping @Sendable (CaptureLevel) -> Void, onError: @escaping @Sendable (String) -> Void) throws
    func stop() throws -> WAVInfo?
}

@MainActor
final class Recorder: AudioCapture {
    /// The microphone, or in a debug test run the file-fed one.
    static func capture() -> any AudioCapture {
        #if DEBUG
        if TestMode.audio != nil { return FileCapture.shared }
        #endif
        return Recorder()
    }
    /// The microphone permission; a test run's file-fed microphone needs none.
    nonisolated static var access: AVAuthorizationStatus {
        #if DEBUG
        if TestMode.audio != nil { return .authorized }
        #endif
        return AVCaptureDevice.authorizationStatus(for: .audio)
    }
    func requestAccess() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }
    func microphone() throws -> Microphone { try InputDevice.current() }
    private var queue: AudioQueueRef?
    private var capture: CaptureState?
    private let callbackQueue = DispatchQueue(label: "app.fennec.capture")

    func start(destination: URL, inputUID: String, onLevel: @escaping @Sendable (CaptureLevel) -> Void,
               onError: @escaping @Sendable (String) -> Void) throws {
        guard queue == nil else { throw FennecError("A recording is already running.") }
        guard let device = InputDevice.devices().first(where: { $0.1.uid == inputUID })?.0 else { throw FennecError("The microphone disconnected before capture started.") }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0, size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr,
              rate.isFinite, (8_000...384_000).contains(rate) else { throw FennecError("Could not read a valid microphone sample rate.") }
        let writer = try WAVWriter(destination: destination, sampleRate: rate)
        let state = CaptureState(writer: writer, rate: rate, onLevel: onLevel, onError: onError)
        capture = state
        // Ask Core Audio for mono Float32 at the hardware rate. It mixes
        // multichannel inputs; WAVWriter stores the native-rate mono PCM16.
        var format = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        do {
            try check(AudioQueueNewInputWithDispatchQueue(&queue, &format, 0, callbackQueue) { @Sendable queue, buffer, _, _, _ in
                state.receive(queue: queue, buffer: buffer)
            })
            guard let queue else { throw FennecError("Could not create the microphone input queue.") }
            let uid = inputUID as CFString
            try withUnsafePointer(to: uid) {
                try check(AudioQueueSetProperty(queue, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString>.size)))
            }
            let pointer = Unmanaged.passUnretained(state).toOpaque()
            for property in [kAudioQueueProperty_IsRunning, kAudioQueueDeviceProperty_SampleRate, kAudioQueueProperty_CurrentDevice] {
                try check(AudioQueueAddPropertyListener(queue, property, capturePropertyChanged, pointer))
            }
            for _ in 0..<3 {
                var buffer: AudioQueueBufferRef?
                try check(AudioQueueAllocateBuffer(queue, UInt32(ceil(rate / 50)) * 4, &buffer))
                guard let buffer else { throw FennecError("Could not allocate a microphone buffer.") }
                try check(AudioQueueEnqueueBuffer(queue, buffer, 0, nil))
            }
            try check(AudioQueueStart(queue, nil))
        } catch { _ = try? stop(); throw error }
    }

    func stop() throws -> WAVInfo? {
        let state = capture
        state?.deactivate()
        if let queue {
            if let state {
                let pointer = Unmanaged.passUnretained(state).toOpaque()
                for property in [kAudioQueueProperty_IsRunning, kAudioQueueDeviceProperty_SampleRate, kAudioQueueProperty_CurrentDevice] {
                    AudioQueueRemovePropertyListener(queue, property, capturePropertyChanged, pointer)
                }
            }
            AudioQueueStop(queue, true)
            AudioQueueDispose(queue, true)
        }
        queue = nil; capture = nil
        return try state?.writer.finish()
    }
    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw FennecError("Could not open the selected microphone (Core Audio \(status)).") }
    }
}

#if DEBUG
/// A test run's microphone: each recording plays the next WAV in `FENNEC_TEST_AUDIO`, in filename order, at real-time
/// pace in 20 ms buffers, then hears silence until it is stopped; stopping early keeps what was heard so far.
@MainActor
final class FileCapture: AudioCapture {
    static let shared = FileCapture()
    private var next = 0
    private var capture: CaptureState?
    private var playback: Task<Void, Never>?
    func requestAccess() async -> Bool { true }
    func microphone() throws -> Microphone { Microphone(uid: "fennec-test-audio", name: "Test audio", manufacturer: "Fennec", transport: "0") }
    func start(destination: URL, inputUID: String, onLevel: @escaping @Sendable (CaptureLevel) -> Void, onError: @escaping @Sendable (String) -> Void) throws {
        guard capture == nil else { throw FennecError("A recording is already running.") }
        let folder = URL(fileURLWithPath: TestMode.audio ?? "", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard next < files.count else { throw FennecError("The test audio folder has no recording left.") }
        let file = try AVAudioFile(forReading: files[next]); next += 1
        guard file.processingFormat.channelCount == 1, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw FennecError("Test audio must be mono.") }
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let rate = file.processingFormat.sampleRate, chunk = Int(rate / 50)
        let state = CaptureState(writer: try WAVWriter(destination: destination, sampleRate: rate), rate: rate, onLevel: onLevel, onError: onError)
        capture = state
        playback = Task {
            let start = ContinuousClock.now
            var offset = 0
            while !Task.isCancelled {
                let end = offset + chunk, heard = offset < samples.count
                let part = heard ? Array(samples[offset..<min(end, samples.count)]) : [Float](repeating: 0, count: chunk)
                do { try state.receive(samples: part, write: heard) } catch { state.fail(error.localizedDescription); return }
                offset = end
                try? await Task.sleep(until: start + .seconds(Double(offset) / rate))
            }
        }
    }
    func stop() throws -> WAVInfo? {
        playback?.cancel(); playback = nil
        let state = capture; capture = nil
        state?.deactivate()
        return try state?.writer.finish()
    }
}
#endif

private let capturePropertyChanged: AudioQueuePropertyListenerProc = { pointer, queue, property in
    guard let pointer else { return }
    let state = Unmanaged<CaptureState>.fromOpaque(pointer).takeUnretainedValue()
    if property == kAudioQueueProperty_IsRunning {
        var running: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        if AudioQueueGetProperty(queue, property, &running, &size) != noErr || running == 0 {
            state.fail("The microphone stopped or disconnected.")
        }
    } else if property == kAudioQueueDeviceProperty_SampleRate {
        var rate = 0.0, size = UInt32(MemoryLayout<Double>.size)
        if AudioQueueGetProperty(queue, property, &rate, &size) != noErr || rate != state.rate {
            state.fail("The microphone's sample rate changed.")
        }
    } else { state.fail("The microphone changed or disconnected.") }
}

final class CaptureState: @unchecked Sendable {
    let writer: WAVWriter
    let rate: Double
    private let onLevel: @Sendable (CaptureLevel) -> Void
    private let onError: @Sendable (String) -> Void
    private let lock = NSLock()
    private var active = true
    private var frames: UInt64 = 0
    private var nextLevelFrame = 0.0
    private var energy = 0.0
    private var levelFrames = 0
    init(writer: WAVWriter, rate: Double, onLevel: @escaping @Sendable (CaptureLevel) -> Void, onError: @escaping @Sendable (String) -> Void) {
        self.writer = writer; self.rate = rate; self.onLevel = onLevel; self.onError = onError
    }
    func deactivate() { lock.lock(); active = false; lock.unlock() }
    func fail(_ reason: String) {
        lock.lock(); let report = active; active = false; lock.unlock()
        if report { onError(reason) }
    }
    func receive(queue: AudioQueueRef, buffer: AudioQueueBufferRef) {
        let count = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { return }
        let samples = Array(UnsafeBufferPointer(start: buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self), count: count))
        do {
            try receive(samples: samples)
            // Stop flushes pending buffers too. Keep their audio, but do not
            // requeue them; Dispose waits before the writer is finalized.
            lock.lock(); let active = active; lock.unlock()
            guard active else { return }
            let status = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            if status != noErr { fail("The microphone could not continue recording (Core Audio \(status)).") }
        } catch { fail(error.localizedDescription) }
    }
    /// Writes the samples, unless they are a test run's silence after its file, and reports the level.
    func receive(samples: [Float], write: Bool = true) throws {
        if write { try writer.append(samples) }
        if let level = level(samples: samples) { onLevel(level) }
    }
    func level(samples: [Float]) -> CaptureLevel? {
        lock.lock(); defer { lock.unlock() }
        guard !samples.isEmpty else { return nil }
        frames += UInt64(samples.count)
        for sample in samples {
            let value = sample.isFinite ? Double(sample) : 0
            energy += value * value
        }
        levelFrames += samples.count
        let elapsed = Double(frames) / rate
        guard Double(frames) >= nextLevelFrame else { return nil }
        // Quantize to 50 ms boundaries rather than waiting 50 ms from the
        // last callback: 20 ms input buffers would otherwise drift to 60 ms.
        let period = rate / 20
        nextLevelFrame = (floor(Double(frames) / period) + 1) * period
        let rms = sqrt(energy / Double(levelFrames))
        let result = CaptureLevel(db: 20 * log10(max(0.000001, rms)), elapsed: elapsed)
        energy = 0; levelFrames = 0
        return result
    }
}
