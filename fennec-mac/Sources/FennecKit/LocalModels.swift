import AVFoundation
import CTranscribe
import Foundation
import SherpaOnnxC
import whisper

public actor LocalModels {
    private var whispers: [String: OpaquePointer] = [:]
    private var sherpas: [String: OpaquePointer] = [:]
    private var voxtrals: [String: OpaquePointer] = [:]
    /// Models a batch holds loaded, and those to unload once it lets go.
    private var holds: [String: Int] = [:]
    private var unloadLater = Set<String>()
    public init() {}
    isolated deinit { for context in whispers.values { whisper_free(context) }; for recognizer in sherpas.values { SherpaOnnxDestroyOfflineRecognizer(recognizer) }; for session in voxtrals.values { transcribe_session_free(session) } }
    /// Keeps a model loaded for a batch until `release`: an unload asked for meanwhile waits for it.
    public func hold(_ id: String) { holds[id, default: 0] += 1 }
    public func release(_ id: String) {
        holds[id] = (holds[id] ?? 1) - 1
        if holds[id] == 0 { holds[id] = nil; if unloadLater.remove(id) != nil { unload(id) } }
    }
    public func unload(_ id: String) {
        if holds[id] != nil { unloadLater.insert(id); return }
        if let context = whispers.removeValue(forKey: id) { whisper_free(context) }
        if let recognizer = sherpas.removeValue(forKey: id) { SherpaOnnxDestroyOfflineRecognizer(recognizer) }
        if let session = voxtrals.removeValue(forKey: id) { transcribe_session_free(session) }
    }
    public func prepare(_ model: Model, directory: URL) throws {
        unloadLater.remove(model.id)
        if model.engine == .whisper {
            guard whispers[model.id] == nil else { return }
            let file = try ModelInstaller.find("ggml-model.bin", in: directory)
            var params = whisper_context_default_params(); params.use_gpu = true
            guard let context = whisper_init_from_file_with_params(file.path, params) else { throw FennecError("Whisper could not load this model. Check memory and the model package.") }
            whispers[model.id] = context
        } else if model.engine == .transcribe, model.model == "voxtral" {
            guard voxtrals[model.id] == nil else { return }
            let file = try ModelInstaller.find("model.gguf", in: directory)
            var params = transcribe_session_params(); transcribe_session_params_init(&params)
            params.n_threads = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
            // The runtime grows its KV cache to the utterance, keeping the
            // model's full context ceiling without preallocating that maximum.
            var session: OpaquePointer?
            let status = transcribe_open(file.path, nil, &params, &session)
            guard status == TRANSCRIBE_OK, let session else {
                throw FennecError("Voxtral could not load: \(String(cString: transcribe_status_string(Int32(bitPattern: status.rawValue)))). Check memory and the model package.")
            }
            voxtrals[model.id] = session
        } else if model.engine == .sherpa {
            guard sherpas[model.id] == nil else { return }
            guard !model.requiredFiles.isEmpty else { throw FennecError("This Sherpa model family is not supported.") }
            let paths = try model.requiredFiles.map { try ModelInstaller.find($0, in: directory).path } + ["cpu", "greedy_search", "en", "nemo_transducer"]
            // Owned C strings remain alive for the complete create call.
            let strings = paths.map { strdup($0)! }; defer { strings.forEach { free($0) } }
            var config = SherpaOnnxOfflineRecognizerConfig()
            config.feat_config.sample_rate = 16_000; config.feat_config.feature_dim = model.model == "parakeet" ? 128 : 80
            config.model_config.num_threads = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
            let count = model.requiredFiles.count
            config.model_config.tokens = UnsafePointer(strings[count - 1])
            config.model_config.provider = UnsafePointer(strings[count]); config.decoding_method = UnsafePointer(strings[count + 1])
            config.max_active_paths = 4
            switch model.model {
            case "cohere":
                config.model_config.cohere_transcribe.encoder = UnsafePointer(strings[0]); config.model_config.cohere_transcribe.decoder = UnsafePointer(strings[1])
                config.model_config.cohere_transcribe.language = UnsafePointer(strings[count + 2]); config.model_config.cohere_transcribe.use_punct = 1; config.model_config.cohere_transcribe.use_itn = 1
            case "parakeet":
                config.model_config.transducer.encoder = UnsafePointer(strings[0]); config.model_config.transducer.decoder = UnsafePointer(strings[1]); config.model_config.transducer.joiner = UnsafePointer(strings[2]); config.model_config.model_type = UnsafePointer(strings[count + 3])
            case "canary":
                config.model_config.canary.encoder = UnsafePointer(strings[0]); config.model_config.canary.decoder = UnsafePointer(strings[1])
                config.model_config.canary.src_lang = UnsafePointer(strings[count + 2]); config.model_config.canary.tgt_lang = UnsafePointer(strings[count + 2]); config.model_config.canary.use_pnc = 1
            case "moonshine":
                config.model_config.moonshine.encoder = UnsafePointer(strings[0]); config.model_config.moonshine.merged_decoder = UnsafePointer(strings[1])
            case "sensevoice":
                config.model_config.sense_voice.model = UnsafePointer(strings[0]); config.model_config.sense_voice.language = UnsafePointer(strings[count + 2]); config.model_config.sense_voice.use_itn = 1
            default: throw FennecError("This Sherpa model family is not supported.")
            }
            guard let recognizer = SherpaOnnxCreateOfflineRecognizer(&config) else { throw FennecError("Sherpa ONNX could not load this model. Check memory and model files.") }
            sherpas[model.id] = recognizer
        } else { throw FennecError("Unknown local model runtime.") }
    }
    /// `language`: the ISO 639-1 code it is asked in, or nil for none, which Whisper and Voxtral work out themselves;
    /// Parakeet, Moonshine, Canary and SenseVoice are never asked another (spec › Languages).
    public func transcribe(_ model: Model, audio: URL, language: String? = Language.english) throws -> Inference {
        guard whispers[model.id] != nil || sherpas[model.id] != nil || voxtrals[model.id] != nil else { throw FennecError("The model is not loaded. Check its status in Models.") }
        let file = try AVAudioFile(forReading: audio)
        guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1 else { throw FennecError("Local models require processed 16 kHz mono audio.") }
        // Read in blocks. Inference libraries accept contiguous samples; capture
        // itself remains streamed and has no duration limit.
        var samples: [Float] = []
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { throw FennecError("Could not allocate the model audio buffer.") }
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard let data = buffer.floatChannelData?[0] else { throw FennecError("Could not read processed audio.") }
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        }
        guard samples.count <= Int(Int32.max) else { throw FennecError("This recording exceeds the native model’s sample capacity. Audio is kept.") }
        let start = Date()
        let text: String
        if let context = whispers[model.id] {
            var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            params.print_realtime = false; params.print_progress = false; params.print_timestamps = false; params.print_special = false
            params.no_context = true; params.n_threads = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
            let status = (language ?? "auto").withCString { language in params.language = language; return whisper_full(context, params, samples, Int32(samples.count)) }
            guard status == 0 else { throw FennecError("Whisper transcription failed (\(status)).") }
            text = (0..<whisper_full_n_segments(context)).compactMap { whisper_full_get_segment_text(context, $0).map(String.init(cString:)) }.joined()
        } else if let session = voxtrals[model.id] {
            var params = transcribe_run_params(); transcribe_run_params_init(&params)
            // No language: Voxtral works it out. The copy stays alive for the whole run.
            let code = language.flatMap { strdup($0) }; defer { free(code) }
            params.language = UnsafePointer(code)
            let status = transcribe_run(session, samples, Int32(samples.count), &params)
            guard status == TRANSCRIBE_OK else {
                throw FennecError("Voxtral transcription failed: \(String(cString: transcribe_status_string(Int32(bitPattern: status.rawValue)))). Audio is kept.")
            }
            text = transcribe_full_text(session).map(String.init(cString:)) ?? ""
        } else if let recognizer = sherpas[model.id] {
            guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { throw FennecError("Could not create the model’s audio stream.") }
            defer { SherpaOnnxDestroyOfflineStream(stream) }
            if model.model == "cohere", let language { SherpaOnnxOfflineStreamSetOption(stream, "language", language) }
            SherpaOnnxAcceptWaveformOffline(stream, 16_000, samples, Int32(samples.count)); SherpaOnnxDecodeOfflineStream(recognizer, stream)
            guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { throw FennecError("The local model returned no result.") }
            defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
            text = result.pointee.text.map(String.init(cString:)) ?? ""
        } else { throw FennecError("The model is not loaded. Enable it in Models before dictating.") }
        return Inference(text: text.trimmingCharacters(in: .whitespacesAndNewlines), latency: Date().timeIntervalSince(start))
    }
}
