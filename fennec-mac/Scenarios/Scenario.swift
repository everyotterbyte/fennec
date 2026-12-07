import AppKit
import AVFoundation
import XCTest

/// What every scenario shares: launching the debug app as `run.sh` asks, a screenshot per step, the audio folder the
/// microphone plays, and Setup's quick path for scenarios about what comes after it.
@MainActor
class Scenario: XCTestCase {
    let environment = ProcessInfo.processInfo.environment
    lazy var app = XCUIApplication(url: URL(fileURLWithPath: environment["FENNEC_APP"] ?? ""))
    /// Added to the first entry of `steps`, such as the models ticked on Results.
    var header: [String: Any] = [:]
    private var steps: [[String: Any]] = []
    /// The largest window screenshotted: `run.sh` crops the video to it, so nothing behind Fennec's windows is kept.
    private var area = CGRect.zero
    /// The audio folder's WAVs: each recording plays the next one.
    lazy var audio: [URL] = {
        let folder = URL(fileURLWithPath: environment["FENNEC_TEST_AUDIO"] ?? "", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }()
    private var heard = 0
    /// What was said in the take heard last: the test set's phrase its file is named after (`03-m01.wav`).
    var said: String? {
        let id = audio[heard - 1].deletingPathExtension().lastPathComponent.split(separator: "-").last.map(String.init)
        let set = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Sources/Fennec/Resources/test-set.json")
        let phrases = (try? JSONSerialization.jsonObject(with: Data(contentsOf: set))) as? [[String: String]] ?? []
        return phrases.first { $0["id"] == id }?["text"]
    }

    func launch() {
        for name in ["FENNEC_TEST_HOME", "FENNEC_TEST_AUDIO", "FENNEC_CASSETTE", "FENNEC_CASSETTE_MODE", "FENNEC_CASSETTE_SPEED", "FENNEC_CASSETTE_FAULTS", "FENNEC_PAGE_LINKS", "FENNEC_TEST_CONTEXT"] {
            app.launchEnvironment[name] = environment[name]
        }
        continueAfterFailure = false
        // Teardown runs after a failure too, so a failed run still has its steps.
        addTeardownBlock { @MainActor in self.attachSteps(); self.app.terminate() }
        app.launch()
    }

    /// One screenshot of the window (Setup's when none is given) and the time it was taken.
    func step(_ name: String, of window: XCUIElement? = nil) {
        let file = String(format: "%02d-%@", steps.count + 1, name)
        // Fennec is a menu bar app: another app's window could cover it, and must never be in a screenshot.
        app.activate()
        XCTAssert(app.wait(for: .runningForeground, timeout: 10), "Fennec didn't come to the front for \(name).")
        Thread.sleep(forTimeInterval: 0.3)
        let window = window ?? app.windows.firstMatch
        if window.frame.width * window.frame.height > area.width * area.height { area = window.frame }
        let time = Date().timeIntervalSince1970, attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = file; attachment.lifetime = .keepAlways; add(attachment)
        steps.append(["name": name, "screenshot": file + ".png", "time": time])
    }
    private func attachSteps() {
        var header = header
        header["window"] = [area.minX, area.minY, area.width, area.height]
        header["screen"] = [NSScreen.main!.frame.width, NSScreen.main!.frame.height]
        let attachment = XCTAttachment(data: try! JSONSerialization.data(withJSONObject: [header] + steps), uniformTypeIdentifier: "public.json")
        attachment.name = "steps"; attachment.lifetime = .keepAlways; add(attachment)
    }

    /// The length of the WAV the next recording plays, which it then counts as played.
    func nextTake() throws -> TimeInterval {
        XCTAssertLessThan(heard, audio.count, "The audio folder has \(audio.count) WAVs; the scenario needs more.")
        defer { heard += 1 }
        let file = try AVAudioFile(forReading: audio[heard])
        return Double(file.length) / file.fileFormat.sampleRate
    }
    /// Waits out a take playing, with a screenshot part-way through; the whole file is heard, so the request that sends
    /// it matches the cassette.
    func listen(_ name: String, of window: XCUIElement? = nil) throws {
        let length = try nextTake()
        Thread.sleep(forTimeInterval: min(2, length / 2))
        step(name, of: window)
        Thread.sleep(forTimeInterval: length - min(2, length / 2) + 0.8)
    }

    /// Any element whose label, or text's value, contains the text: a status line is one text with its glyph.
    func text(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR (elementType == %d AND value CONTAINS %@)", text, XCUIElement.ElementType.staticText.rawValue, text)).firstMatch
    }
    /// Clicks a menu bar menu item.
    func menu(_ item: String) {
        let status = app.statusItems.firstMatch
        status.click()
        // The app menu has some of the same items.
        let entry = status.menuItems[item]
        XCTAssert(entry.waitForExistence(timeout: 5), "The menu bar menu has no \(item).")
        entry.click()
    }

    /// How Fennec works, every scene, with a screenshot of each when asked.
    func explainer(screenshots: Bool) {
        XCTAssert(app.windows.firstMatch.waitForExistence(timeout: 30), "Setup didn't open on a fresh launch.")
        var scene = 1
        // End goes to the last scene.
        if !screenshots { app.typeKey(.end, modifierFlags: []) }
        while true {
            if screenshots { sleep(3); step("explainer-\(scene)") }
            // A scene's button can come in after its animation.
            let finish = app.webViews.buttons["Set up Fennec"], next = app.webViews.buttons["Continue"]
            let deadline = Date().addingTimeInterval(15)
            while !finish.exists && !next.exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
            if finish.exists { finish.click(); break }
            XCTAssert(next.exists, "Scene \(scene) of the explainer has no Continue.")
            next.click(); scene += 1
            XCTAssertLessThan(scene, 20, "The explainer never offered Set up Fennec.")
        }
    }
    /// Key: typed, the real one only at record time; run.sh keeps it out of the logs it saves.
    func key(screenshots: Bool) {
        XCTAssert(text("Add your OpenRouter key").waitForExistence(timeout: 10))
        if screenshots { step("key") }
        app.typeKey(.escape, modifierFlags: [])
        app.secureTextFields.firstMatch.typeText(environment["FENNEC_KEY"].flatMap { $0.isEmpty ? nil : $0 } ?? "sk-or-v1-scenario-replay-key")
        if screenshots { step("key-checking") }
        XCTAssert(text("Key works").waitForExistence(timeout: 60), "The key check didn't say the key works.")
        if screenshots { step("key-works") }
        app.buttons["Continue"].click()
    }
    /// Setup without the voice test: Pick models myself, the voice test's choice from all 50 phrases, on to Your model.
    func pickModels() {
        explainer(screenshots: false)
        key(screenshots: false)
        let pick = app.buttons["Pick models myself…"]
        XCTAssert(pick.waitForExistence(timeout: 10), "The voice test's introduction has no Pick models myself.")
        pick.click()
        app.buttons["Pick models myself"].click()
        XCTAssert(text("Pick your models").waitForExistence(timeout: 10))
        for model in ["MAI-Transcribe 2", "Universal-3.5 Pro", "Scribe v2", "Whisper 1"] {
            // A row is one checkbox: the model, its lab and its price.
            let tick = app.checkBoxes.matching(NSPredicate(format: "label BEGINSWITH %@", "\(model),")).firstMatch
            XCTAssert(tick.waitForExistence(timeout: 5), "Pick your models has no \(model).")
            tick.click()
        }
        step("pick-your-models")
        app.buttons["Use these models"].click()
        XCTAssert(text("Train your own model?").waitForExistence(timeout: 10), "Use these models didn't go on to Your model.")
    }
}
