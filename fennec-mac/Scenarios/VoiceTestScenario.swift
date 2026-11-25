import XCTest

/// The first-run voice test, driven against the debug app by `run.sh`: Setup's explainer, the key, the voice test read
/// from the audio folder, the live ranking, Results and Use these models. Each step attaches a screenshot of the window;
/// `steps` lists them with their times, so `run.sh` can place them in the video.
@MainActor
final class VoiceTestScenario: Scenario {
    func testVoiceTest() throws {
        let phrases = Int(environment["FENNEC_PHRASES"] ?? "") ?? 10
        XCTAssertGreaterThanOrEqual(audio.count, phrases, "The audio folder has \(audio.count) WAVs; the run reads \(phrases).")
        launch()
        explainer(screenshots: true)
        key(screenshots: true)

        XCTAssert(app.buttons["Start"].waitForExistence(timeout: 10))
        step("voice-test-introduction")
        app.buttons["Start"].click()

        for phrase in 1...phrases {
            // Phrases 5 to 7 are read as quickly as a speaker might: Return for Record, Done and Keep, and only the kept
            // step's screenshot, so phrases queue for scoring.
            let quick = (5...7).contains(phrase)
            let record = app.buttons["Record"]
            if quick { app.typeKey(.return, modifierFlags: []) } else {
                XCTAssert(record.waitForExistence(timeout: 30) && record.wait(for: \.isEnabled, toEqual: true, timeout: 30), "Phrase \(phrase) never offered Record.")
                step("phrase-\(phrase)-ready")
                record.click()
            }
            XCTAssert(text("Listening").waitForExistence(timeout: 15), "Phrase \(phrase) never started listening.")
            if quick {
                // The whole file is heard before Done, so the take, and the request that sends it, match the cassette.
                Thread.sleep(forTimeInterval: try nextTake() + 0.8)
                app.typeKey(.return, modifierFlags: []); app.typeKey(.return, modifierFlags: [])
            } else {
                try listen("phrase-\(phrase)-listening")
                app.buttons["Done"].click()
                XCTAssert(app.buttons["Keep"].waitForExistence(timeout: 10), "Phrase \(phrase) wasn't recorded.")
                step("phrase-\(phrase)-recorded")
                app.buttons["Keep"].click()
            }
            step("phrase-\(phrase)-kept")
            if let trouble = trouble() { return try stopAtTrouble(trouble) }
        }

        // That's enough opens Results once 10 phrases are scored; Results follows the ranking until every phrase is.
        let enough = app.buttons["That’s enough"]
        let deadline = Date().addingTimeInterval(600)
        while !enough.isEnabled {
            if let trouble = trouble() { return try stopAtTrouble(trouble) }
            XCTAssertLessThan(Date(), deadline, "That’s enough wasn't enabled in ten minutes."); Thread.sleep(forTimeInterval: 0.5)
        }
        step("enough")
        enough.click()
        XCTAssert(app.buttons["Use these models"].waitForExistence(timeout: 10))
        while text("scored yet").exists {
            XCTAssertLessThan(Date(), deadline, "Results still had unscored phrases after ten minutes."); Thread.sleep(forTimeInterval: 0.5)
        }
        step("results")
        header["chosen"] = app.checkBoxes.allElementsBoundByIndex.filter { ($0.value as? Int) == 1 || ($0.value as? Bool) == true }
            .map { String($0.label.prefix { $0 != "," }) }
        app.buttons["Use these models"].click()
        XCTAssert(text("Train your own model?").waitForExistence(timeout: 10), "Use these models didn't go on to Your model.")
        step("your-model")
    }

    /// The ranking's footer when OpenRouter can't be reached (offline, a rejected key, no credit): the ranking waits for
    /// Try again. A model that didn't answer a phrase counts as hearing nothing, and the run goes on.
    private func trouble() -> String? {
        let line = text("OpenRouter")
        return app.buttons["Try again"].exists && line.exists ? (line.value as? String) ?? line.label : nil
    }
    /// With faults injected the trouble is the point: the run ends on it. Otherwise it fails the run.
    private func stopAtTrouble(_ trouble: String) throws {
        step("trouble")
        if (environment["FENNEC_CASSETTE_FAULTS"] ?? "").isEmpty { XCTFail("The ranking showed trouble: \(trouble)") }
    }
}
