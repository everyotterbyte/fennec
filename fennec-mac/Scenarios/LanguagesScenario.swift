import XCTest

/// Dictating in two languages after Setup's quick path: Bulgarian added in Settings, then four takes from the audio folder
/// (English, Bulgarian, mixed, English) set through each way in: the default, hearing it again in Review, a click while
/// listening, the menu's Dictate In, and a hearing again stopped with Esc; then Dictations and Models.
@MainActor
final class LanguagesScenario: Scenario {
    private lazy var window = app.windows["Fennec"]
    private lazy var panel = app.dialogs["Fennec dictation"]

    func testLanguages() throws {
        launch()
        pickModels()
        app.buttons["Continue"].click()
        XCTAssert(app.buttons["Finish"].waitForExistence(timeout: 10))
        app.buttons["Finish"].click()

        menu("Open Fennec")
        XCTAssert(window.waitForExistence(timeout: 10), "Open Fennec didn't open the Fennec window.")
        window.typeKey("7", modifierFlags: .command)
        XCTAssert(text("Dictating").waitForExistence(timeout: 5))
        step("settings-english-only", of: window)
        let add = window.menuButtons["Add a language…"].exists ? window.menuButtons["Add a language…"] : window.popUpButtons["Add a language…"]
        XCTAssert(add.waitForExistence(timeout: 5), "Settings has no Add a language….")
        add.click()
        choose("Bulgarian")
        // Adding a language opens New tune… with it; Cancel, and back to Settings.
        XCTAssert(text("New tune").waitForExistence(timeout: 5), "Adding Bulgarian didn't open New tune….")
        window.typeKey(.escape, modifierFlags: [])
        window.typeKey("7", modifierFlags: .command)
        XCTAssert(window.buttons["Remove Bulgarian"].waitForExistence(timeout: 5), "Bulgarian wasn't added.")
        step("settings-bulgarian", of: window)

        // English, as English: the control shows, the request is English's.
        try dictate("english")
        // Bulgarian heard as English, then heard again as Bulgarian, which becomes the dictation language.
        try dictate("bulgarian", again: "Bulgarian")
        // Mixed: a click while listening moves from Bulgarian to Mixed.
        try dictate("mixed", click: "Mixed")
        // Back to English from the menu, then a hearing again as Bulgarian stopped with Esc.
        let status = app.statusItems.firstMatch
        status.click()
        status.menuItems["Dictate In"].hover()
        let english = status.menuItems["Dictate In"].menuItems["English"]
        XCTAssert(english.waitForExistence(timeout: 5), "The menu has no Dictate In › English.")
        english.click()
        try dictate("english-stopped", again: "Bulgarian", stop: true)

        window.click()
        window.typeKey("2", modifierFlags: .command)
        XCTAssert(text("Dictations").waitForExistence(timeout: 5))
        step("dictations", of: window)
        XCTAssert(text("For training later").exists, "No dictation reads For training later.")
        window.typeKey("3", modifierFlags: .command)
        XCTAssert(text("Then combined into one text").waitForExistence(timeout: 10))
        step("models", of: window)
    }

    /// One dictation from the menu: a click on `click` while listening, the take heard, Done, review; when `again`, ⌘L and
    /// that language, waited for or, with `stop`, stopped with Esc; then Paste and Close.
    private func dictate(_ name: String, click: String? = nil, again: String? = nil, stop: Bool = false) throws {
        menu("Start Dictation")
        XCTAssert(text("Listening").waitForExistence(timeout: 15), "\(name) never started listening.")
        if let click { panel.radioButtons[click].click() }
        try listen("\(name)-listening", of: panel)
        panel.buttons["Done"].click()
        let paste = panel.buttons["Paste"]
        XCTAssert(paste.waitForExistence(timeout: 120), "\(name) never reached review.")
        step("\(name)-review", of: panel)
        if let again {
            panel.typeKey("l", modifierFlags: .command)
            Thread.sleep(forTimeInterval: 0.5)
            step("\(name)-heard-as", of: panel)
            choose(again)
            XCTAssert(text("Transcribing").waitForExistence(timeout: 10), "\(name) wasn't heard again.")
            step("\(name)-heard-again", of: panel)
            if stop { panel.typeKey(.escape, modifierFlags: []) }
            XCTAssert(text("Transcribing").waitForNonExistence(timeout: 120), "\(name) never came back to review.")
            XCTAssert(paste.waitForExistence(timeout: 30), "\(name) has no review after hearing it again.")
            step(stop ? "\(name)-stopped" : "\(name)-review-\(again.lowercased())", of: panel)
        }
        paste.click()
        XCTAssert(panel.buttons["Close"].waitForExistence(timeout: 5), "\(name) wasn't copied.")
        panel.buttons["Close"].click()
        XCTAssert(panel.waitForNonExistence(timeout: 10), "The panel stayed open after \(name).")
    }
    /// The open menu's item: a pop-up's, not the menu bar menu's hidden Dictate In.
    private func choose(_ item: String) {
        let items = app.menuItems.matching(NSPredicate(format: "title == %@", item))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let entry = items.allElementsBoundByIndex.first(where: \.isHittable) { entry.click(); return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTFail("The open menu has no \(item).")
    }
}
