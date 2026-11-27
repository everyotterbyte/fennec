#if DEBUG
import AVFoundation
import Foundation

/// Synthetic dictations for a debug build's test data folder (`Fennec --seed-dictations <empty folder>`), written as the
/// app writes them: a raw WAV of speech made with `say`, its processed WAV, three models' transcripts with deliberate
/// disagreements, the combined guess and the final, through the store's own calls. Train's integration run and its
/// scenario start from it. Every kind a Fennec server session meets is there: dictations the models agreed on, ones two
/// models misheard (Second look), finals with a wrong word the models got right, To check as rewritten and as recovered
/// (the latter without processed audio yet, as after a crash), one no model answered, Bulgarian text, training speech,
/// one left out and one cancelled.
public enum TestDictations {
    public enum Kind: String, CaseIterable, Sendable { case agreed, secondLook, wrongFinal, rewrote, recovered, failed, bulgarian, trainingSpeech, leftOut, cancelled }
    /// One dictation: what the voice says, the final text, and what the three models heard (nil: that model failed).
    public struct Item: Sendable {
        public let kind: Kind
        public let spoken: String
        public let final: String?
        public let heard: [String?]
    }
    public static let models = ["openrouter:assemblyai/universal-3-5-pro", "openrouter:mai-transcribe-2", "openrouter:elevenlabs/scribe-v2"]

    private static let agreed = [
        "Please send the quarterly report to the finance team.", "The train to Edinburgh leaves at half past nine.",
        "I would like a large coffee with oat milk.", "Remind me to call the dentist on Thursday morning.",
        "The garden needs watering before the weekend.", "Can you move our meeting to three o'clock?",
        "My sister is flying back from Lisbon tomorrow.", "The new printer on the second floor is jammed again.",
        "Let's order pizza for the team lunch on Friday.", "The library closes early during the holidays.",
        "I left my umbrella on the bus this morning.", "Our flight was delayed by almost two hours.",
        "Please add milk, bread and eggs to the shopping list.", "The physiotherapy session went better than last week.",
        "I need a new charger for my wheelchair battery.", "The concert starts at eight, so we should leave by seven.",
        "Could you check whether the parcel has arrived?", "We are painting the kitchen a pale shade of green.",
        "The doctor said to rest my voice for a few days.", "Turn left at the bakery and the office is on your right.",
        "The kids have a swimming lesson after school.", "I finished reading the novel you recommended.",
        "Book a taxi to the airport for six in the morning.", "The heating has stopped working in the bedroom.",
        "Thank you for the flowers, they are beautiful.", "We should renew the car insurance before March.",
        "The museum has a new exhibition about ancient maps.", "My laptop keeps restarting during video calls.",
        "Please water the tomatoes while I am away.", "The bridge on the main road is closed for repairs.",
        "I will bring the salad and a bottle of wine.", "The neighbours are having a party on Saturday night.",
        "Let me know when the plumber can come round.", "The football match was cancelled because of the rain.",
        "Could you lower the volume on the television?", "Our cat refuses to eat the new brand of food.",
        "The quiz night raised over three hundred pounds.", "I am running about ten minutes late, sorry.",
        "Please print two copies of the signed contract.", "The bakery on the corner sells the best croissants."
    ]
    // Invented names two of the three models misheard, as speech models do with names they never saw.
    private static let names: [(String, String)] = [
        ("Zorvex emailed Quillmar before lunch.", "Sore vex emailed Quill mar before lunch."),
        ("Brintaloo visited Kesswick near the station.", "Brent a loo visited Kess wick near the station."),
        ("Thoravin thanked Mallorquin after the meeting.", "Thor a vin thanked Mallor quin after the meeting."),
        ("Vexbridge invited Oonagh to Glenmorrow.", "Vex bridge invited Oona to Glen morrow."),
        ("Ask Quillmar to bring the Brintaloo files.", "Ask Quill mar to bring the Brent a loo files."),
        ("Kesswick paid Thoravin on Tuesday.", "Kess wick paid Thor a vin on Tuesday.")
    ]
    // The models heard it right; the final pasted has a wrong word.
    private static let wrongFinals: [(String, String)] = [
        ("The meeting is at four in the afternoon.", "The meeting is at five in the afternoon."),
        ("Please collect the prescription from the pharmacy.", "Please collect the description from the pharmacy."),
        ("We need twelve chairs for the dinner.", "We need twenty chairs for the dinner."),
        ("The keys are in the blue drawer.", "The keys are in the glue drawer.")
    ]
    // The models agree with each other and not with the pasted text: To check as rewritten.
    private static let rewrites: [(String, String)] = [
        ("Turn off the lights in the hallway please.", "Remind me to renew my passport next month."),
        ("The soup needs a little more salt.", "Send the photos from the wedding to grandma."),
        ("Open the window, it is warm in here.", "Cancel the gym membership before it renews.")
    ]
    // No Bulgarian voice ships with macOS: the voice says a transliteration and the text is Cyrillic.
    private static let bulgarian: [(String, String)] = [
        ("Добро утро, как си днес", "dobro utro, kak si dnes"), ("Ще се видим утре вечерта", "shte se vidim utre vecherta"),
        ("Благодаря за помощта", "blagodarya za pomoshta"), ("Обади ми се по-късно", "obadi mi se po kasno")
    ]

    /// Every dictation in the order it is recorded, oldest first; `perKind` keeps only that many of each kind (for tests).
    public static func items(perKind: Int = .max) -> [Item] {
        func misheard(_ text: String, _ i: Int) -> String {
            // A third of the time the third model drops the second word: a disagreement that leaves no flag.
            guard i % 3 == 0 else { return text }
            var words = text.split(separator: " "); words.remove(at: 1); return words.joined(separator: " ")
        }
        let all: [Item] = agreed.enumerated().map { i, text in Item(kind: .agreed, spoken: text, final: text, heard: [text, text.lowercased().trimmingCharacters(in: .punctuationCharacters), misheard(text, i)]) }
            + names.map { Item(kind: .secondLook, spoken: $0.0, final: $0.0, heard: [$0.0, $0.1, $0.1]) }
            + wrongFinals.map { Item(kind: .wrongFinal, spoken: $0.0, final: $0.1, heard: [$0.0, $0.0, $0.0]) }
            + rewrites.map { Item(kind: .rewrote, spoken: $0.0, final: $0.1, heard: [$0.0, $0.0, $0.0]) }
            + ["Pick up the dry cleaning on the way home.", "The battery on my phone is almost empty."].map { Item(kind: .recovered, spoken: $0, final: nil, heard: []) }
            + [Item(kind: .failed, spoken: "Write down the code for the front door.", final: nil, heard: [nil, nil, nil])]
            + bulgarian.map { Item(kind: .bulgarian, spoken: $0.1, final: $0.0, heard: [$0.1, $0.0, $0.1.capitalized]) }
            + ["A gentle breeze moved through the tall grass.", "She counted seven boats along the harbour wall."].map { Item(kind: .trainingSpeech, spoken: $0, final: $0, heard: []) }
            + [Item(kind: .leftOut, spoken: "This one is only a test, leave it out.", final: "This one is only a test, leave it out.", heard: Array(repeating: "This one is only a test, leave it out.", count: 3))]
            + [Item(kind: .cancelled, spoken: "Actually never mind, cancel that.", final: nil, heard: [])]
        var seen: [Kind: Int] = [:]
        return all.filter { seen[$0.kind, default: 0] += 1; return seen[$0.kind]! <= perKind }
    }

    /// Records `items` into `store` as the app would have, and answers how many of each kind.
    @discardableResult
    public static func fill(_ store: Store, items: [Item] = TestDictations.items(), voice: String = "Samantha") throws -> [Kind: Int] {
        let microphone = Microphone(uid: "fennec-test-say", name: "Test voice (say)")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var counts: [Kind: Int] = [:]
        for (i, item) in items.enumerated() {
            counts[item.kind, default: 0] += 1
            let training = item.kind == .trainingSpeech
            let take = try store.beginRecording(microphone: microphone, targetName: training ? "Fennec" : "Notes", targetBundleID: training ? Store.trainingSpeech : "com.apple.Notes")
            let raw = try store.url(for: take.path)
            // The raw WAV as the recorder writes it, at the voice's own rate; a crash leaves it unfinished.
            let writer = try speak(item.spoken, voice: voice, into: raw, scratch: scratch.appendingPathComponent("\(i).aiff"))
            if item.kind == .recovered { continue }
            let info = try writer.finish()
            switch item.kind {
            case .cancelled: try store.finishRecording(take.id, info: info, status: .cancelled); continue
            case .trainingSpeech: try store.finishRecording(take.id, info: info); try store.keepTrainingTake(take.id, text: item.final ?? ""); continue
            default: try store.finishRecording(take.id, info: info)
            }
            let path = String(take.path.dropLast(4)) + ".processed.\(UUID().uuidString).wav"
            let processed = try store.addProcessed(recordingID: take.id, path: path, result: AudioProcessor.process(raw: raw, destination: store.url(for: path)))
            let ids = try zip(models, item.heard).compactMap { model, text in
                try store.addTranscript(recordingID: take.id, processedID: processed, model: model, text: text, error: text == nil ? "Provider unavailable" : nil,
                                        startedAt: take.createdAt, latency: 1.2 + Double(text?.count ?? 0) / 100)
            }
            guard let final = item.final else { try store.markFailed(take.id, error: "No model answered.", noModelAnswered: true); continue }
            // The combining LLM's guess is what the models heard; the speaker's final is what was pasted.
            let guess = try store.addConsolidation(recordingID: take.id, inputs: ids, method: "openai", version: "consolidation-v2", result: Inference(text: item.heard.first.flatMap(\.self) ?? final, latency: 0.7), error: nil)
            let id = try store.approve(recordingID: take.id, consolidationID: guess, text: final)
            if i % 4 != 3 { try store.markPasted(finalID: id) }
            if item.kind == .leftOut { try store.setUse([take.id], .leftOut) }
        }
        try store.recover()
        return counts
    }

    /// `say` speaks `text` into an AIFF; its samples go to a WAVWriter at `raw`, unfinished until the caller finishes it.
    private static func speak(_ text: String, voice: String, into raw: URL, scratch: URL) throws -> WAVWriter {
        // `say` now and then never returns; a stuck one is stopped and asked again.
        for _ in 1...3 {
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", voice, "-o", scratch.path, text]
            try say.run()
            let deadline = Date().addingTimeInterval(30)
            while say.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if say.isRunning { say.terminate(); say.waitUntilExit(); continue }
            guard say.terminationStatus == 0 else { throw FennecError("say could not speak with the voice \(voice).") }
            break
        }
        let file = try AVAudioFile(forReading: scratch)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw FennecError("say made no audio.") }
        try file.read(into: buffer)
        let writer = try WAVWriter(destination: raw, sampleRate: file.processingFormat.sampleRate)
        // Half a second of room noise either side, as a microphone hears before and after speech.
        let quiet = (0..<Int(file.processingFormat.sampleRate / 2)).map { Float(($0 * 7_919) % 200 - 100) / 1_000_000 }
        try writer.append(quiet + Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))) + quiet)
        return writer
    }
}
#endif
