import XCTest

/// Record training speech from Setup's Your model: the introduction, a kept take, one recorded again, one discarded,
/// a skipped sentence, Previous and Undo, a break and Continue, That's enough with a take open, then Setup's Done.
/// Nothing is sent to a model; the takes are the audio folder's phrases, not the sentences.
@MainActor
final class TrainingSpeechScenario: Scenario {
    func testTrainingSpeech() throws {
        launch()
        pickModels()
        text("Record training speech now").click()
        step("your-model")
        app.buttons["Record training speech"].click()
        XCTAssert(app.buttons["Start"].waitForExistence(timeout: 10), "Record training speech has no Start.")
        step("introduction")
        app.buttons["Start"].click()

        try take("sentence-1")
        app.buttons["Keep"].click()
        try take("sentence-2")
        app.buttons["Record again"].click()
        try take("sentence-2-again", started: true)
        app.buttons["Keep"].click()
        try take("sentence-3")
        app.buttons["Discard"].click()
        step("sentence-3-discarded")
        app.buttons["Skip"].click()
        step("sentence-4")
        app.buttons["Previous"].click()
        app.buttons["Previous"].click()
        step("previous-kept")
        app.buttons["Remove"].click()
        step("removed")
        app.typeKey("z", modifierFlags: .command)
        step("undone")
        app.buttons["Next"].click()

        try take("before-break")
        app.buttons["Take a break"].click()
        XCTAssert(app.buttons["Continue"].waitForExistence(timeout: 10), "Take a break didn't return to the introduction.")
        step("break")
        app.buttons["Continue"].click()
        step("continued")
        app.buttons["That’s enough"].click()
        XCTAssert(app.buttons["Keep it"].waitForExistence(timeout: 5), "That's enough didn't ask about the open take.")
        step("keep-the-take")
        app.buttons["Keep it"].click()
        XCTAssert(app.buttons["Finish"].waitForExistence(timeout: 10), "That's enough didn't go on to Setup's Done.")
        step("setup-done")
        app.buttons["Finish"].click()
    }

    /// A take: Record (unless Record again started it), the audio heard, Done, and the take to review.
    private func take(_ name: String, started: Bool = false) throws {
        if !started {
            let record = app.buttons["Record"]
            XCTAssert(record.waitForExistence(timeout: 10) && record.wait(for: \.isEnabled, toEqual: true, timeout: 10), "\(name) never offered Record.")
            step("\(name)-ready")
            record.click()
        }
        XCTAssert(app.buttons["Done"].waitForExistence(timeout: 15), "\(name) never started recording.")
        try listen("\(name)-recording")
        app.buttons["Done"].click()
        XCTAssert(app.buttons["Discard"].waitForExistence(timeout: 10), "\(name) wasn't recorded.")
        step("\(name)-recorded")
    }
}
