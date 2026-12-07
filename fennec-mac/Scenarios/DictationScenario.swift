import XCTest

/// Dictating after Setup, then the Fennec window: Setup's quick path (Pick your models), Home, each dictation from the
/// menu bar through listening, transcribing, review and Paste, the first tried again with context, one cancelled while
/// listening, then Dictations, Models and Settings with what the dictations left there.
@MainActor
final class DictationScenario: Scenario {
    /// The Fennec window and the dictation panel.
    private lazy var window = app.windows["Fennec"]
    private lazy var panel = app.dialogs["Fennec dictation"]

    func testDictation() throws {
        let dictations = Int(environment["FENNEC_PHRASES"] ?? "") ?? 3
        launch()
        pickModels()
        step("your-model")
        app.buttons["Continue"].click()
        XCTAssert(app.buttons["Finish"].waitForExistence(timeout: 10))
        step("setup-done")
        app.buttons["Finish"].click()

        // A test run never pastes and copies to its own clipboard; Fennec's window is in front for the screenshots.
        menu("Open Fennec")
        XCTAssert(window.waitForExistence(timeout: 10), "Open Fennec didn't open the Fennec window.")
        step("home", of: window)

        for dictation in 1...dictations {
            try dictate("dictation-\(dictation)", walk: dictation == 1, withContext: dictation == 1)
            if dictation == 1 { try cancelWhileListening() }
        }

        window.click()
        window.typeKey("1", modifierFlags: .command)
        step("home-after", of: window)
        window.typeKey("2", modifierFlags: .command)
        XCTAssert(text("Dictations").waitForExistence(timeout: 5))
        step("dictations", of: window)
        XCTAssert(text("Copied").exists, "Dictations shows no copied dictation.")
        text("Copied").click()
        step("dictation-detail", of: window)
        let edit = window.buttons["Edit the text"]
        if edit.waitForExistence(timeout: 5) {
            edit.click()
            step("dictation-editing", of: window)
            window.typeKey(.escape, modifierFlags: [])
        }
        window.typeKey("3", modifierFlags: .command)
        XCTAssert(text("Then combined into one text").waitForExistence(timeout: 10), "Models has no combining row.")
        step("models", of: window)
        app.radioButtons["Chart"].click()
        step("models-chart", of: window)
        app.radioButtons["Table"].click()
        window.typeKey("6", modifierFlags: .command)
        XCTAssert(text("Dictating").waitForExistence(timeout: 5))
        step("settings", of: window)
        window.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -2_000)
        step("settings-end", of: window)
    }

    /// One dictation: Start Dictation from the menu, the take heard, Done, the models' chips, review (what each model heard
    /// when walked or when words are marked, then corrected) and Paste.
    private func dictate(_ name: String, walk: Bool, withContext: Bool = false) throws {
        menu("Start Dictation")
        XCTAssert(text("Listening").waitForExistence(timeout: 15), "\(name) never started listening.")
        try listen("\(name)-listening", of: panel)
        panel.buttons["Done"].click()
        if text("Transcribing").waitForExistence(timeout: 5) { step("\(name)-transcribing", of: panel) }
        let paste = panel.buttons["Paste"]
        XCTAssert(paste.waitForExistence(timeout: 120), "\(name) never reached review.")
        step("\(name)-review", of: panel)
        // The test run's synthetic context: Try again with context sends it once, and the new guess is reviewed as usual.
        if withContext {
            let retry = panel.buttons["Try again with context"]
            XCTAssert(retry.exists, "\(name) offers no Try again with context.")
            // The reply comes too soon to screenshot "Combining with context…"; the gallery draws it.
            panel.typeKey("t", modifierFlags: .command)
            XCTAssert(retry.waitForNonExistence(timeout: 120) && !text("Combining with context").exists, "\(name) never came back from Try again with context.")
            step("\(name)-with-context", of: panel)
        }
        let marked = text("worth a look").exists
        if walk || marked {
            panel.typeKey("e", modifierFlags: .command)
            step("\(name)-what-each-model-heard", of: panel)
        }
        // Marked words: Tab walks them, and at each the reading that brings the text closer to what was said is picked
        // (picking selects the next mark), else Tab keeps the word. Whatever still differs is typed as it was said.
        if marked, let said {
            let words = { (text: String) in text.lowercased().split { !$0.isLetter && !$0.isNumber && !"'%".contains($0) }.map(String.init) }
            let wrong = { (text: String) in words(text).difference(from: words(said)).count }
            let field = panel.textViews["What you said"], current = { (field.value as? String) ?? "" }
            panel.typeKey(.tab, modifierFlags: [])
            for _ in 0..<9 {
                let readings = panel.scrollViews.matching(NSPredicate(format: "label BEGINSWITH 'Readings of '")).firstMatch
                guard readings.waitForExistence(timeout: 2) else { break }
                // The pointer resting on a reading would preview it in the text.
                field.hover()
                let now = current(), word = String(readings.label.dropFirst("Readings of ".count))
                // Each reading reads "Command 1, the reading, the models behind it"; Keep comes first.
                let picks = readings.buttons.allElementsBoundByIndex.dropFirst().map { reading in
                    let heard = reading.label.components(separatedBy: ", ").dropFirst().dropLast().joined(separator: ", ")
                    return (reading, now.range(of: word).map { wrong(now.replacingCharacters(in: $0, with: heard)) } ?? .max)
                }
                if let best = picks.min(by: { $0.1 < $1.1 }), best.1 < wrong(now) {
                    step("\(name)-marked-word", of: panel)
                    best.0.click()
                } else { panel.typeKey(.tab, modifierFlags: []) }
            }
            if wrong(current()) > 0 { panel.typeKey("a", modifierFlags: .command); panel.typeText(said) }
            step("\(name)-corrected", of: panel)
        } else if walk { panel.typeKey("e", modifierFlags: .command) }
        paste.click()
        XCTAssert(panel.buttons["Close"].waitForExistence(timeout: 5), "\(name) wasn't copied.")
        step("\(name)-copied", of: panel)
        panel.buttons["Close"].click()
        XCTAssert(panel.waitForNonExistence(timeout: 10), "The panel stayed open after \(name).")
    }
    /// A dictation cancelled while listening: Esc closes the panel and Dictations keeps the recording.
    private func cancelWhileListening() throws {
        menu("Start Dictation")
        XCTAssert(text("Listening").waitForExistence(timeout: 15), "The dictation to cancel never started listening.")
        _ = try nextTake()
        Thread.sleep(forTimeInterval: 1.5)
        step("cancel-listening", of: panel)
        panel.buttons["Cancel"].click()
        XCTAssert(panel.waitForNonExistence(timeout: 10), "Cancel didn't close the panel.")
    }
}
