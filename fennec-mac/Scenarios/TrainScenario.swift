import XCTest

/// Train your own model against a real Fennec server (fennec-server's Docker setup): from a store of synthetic
/// dictations (`Fennec --seed-dictations`), Training not connected, Fennec Service's Connect typed, Send with Fennec killed and launched again part-way, two
/// texts changed in Fennec and one dictation deleted after sending, the hand-off to the session's page, then Collect:
/// the fixes, Which text is right? answered each way, the model downloaded and imported, Finish and Done; then Disconnect,
/// and Training not connected again.
///
/// The web half runs beside it (`fennec-server/scripts/scenario-web.ts`, Playwright): it opens the page the hand-off
/// made, reviews, trains and checks what Fennec sent back. The two take turns through `FENNEC_SYNC`, which only run.sh
/// and the web half write (a UI test can't): the app's one-time page link, `store-stopped` while run.sh holds the file
/// store, `web-1` (reviewed and trained) and `web-2` (the page shows what Fennec collected, which it sees on the server).
/// With `FENNEC_TRAINER=real` the model is a real one: its download is stopped and continued, and after Done it is
/// turned on and transcribes the dictation no model answered.
@MainActor
final class TrainScenario: Scenario {
    private lazy var window = app.windows["Fennec"]
    private lazy var train = app.windows["Train your own model"]
    private lazy var sync = URL(fileURLWithPath: environment["FENNEC_SYNC"] ?? "", isDirectory: true)
    private var real: Bool { environment["FENNEC_TRAINER"] == "real" }

    func testTrain() throws {
        // Setup is done; the store is the seeded one, with recovered recordings To check, so Dictations opens first.
        app.launchArguments += ["-hasLaunched", "YES", "-onboardingStarted", "YES", "-onboardingCompleted", "YES"]
        launch()
        XCTAssert(window.waitForExistence(timeout: 30), "Fennec didn't open Dictations for the recovered recordings.")
        step("dictations-to-check", of: window)
        window.typeKey("4", modifierFlags: .command)
        XCTAssert(text("Not connected").waitForExistence(timeout: 10), "Training doesn't say it isn't connected.")
        step("training-not-connected", of: window)
        window.buttons["Connect…"].click()
        connect()
        openTrain()

        // Send, then Fennec is killed part-way and launched again: it carries on where it stopped.
        XCTAssert(text("Send your dictations").waitForExistence(timeout: 10), "Train didn't open at Send.")
        step("send", of: train)
        train.buttons["Send"].click()
        // run.sh stops the server's file store once some takes arrived, and starts it again once Fennec is gone.
        XCTAssert(wait(120) { self.done("store-stopped") }, "The file store was never stopped part-way.")
        Thread.sleep(forTimeInterval: 2)
        step("sending", of: train)
        let before = serverSession()?.takes
        app.terminate()
        header["killed_at"] = before.map { "\($0.arrived) of \($0.sent)" } ?? "no session yet"
        XCTAssert(wait(60) { !self.done("store-stopped") }, "The file store wasn't started again.")
        // A test run keeps keys in memory: the next launch is given the server as the Keychain would keep it.
        for name in ["FENNEC_SERVER_URL", "FENNEC_SERVER_KEY"] { app.launchEnvironment[name] = environment[name] }
        app.launch()
        XCTAssert(window.waitForExistence(timeout: 30))
        openTrain()
        XCTAssert(text("Review and train on the web").waitForExistence(timeout: 180), "Sending didn't finish after Fennec was launched again.")
        step("sent", of: train)
        let sent = serverSession()?.takes
        XCTAssert(sent != nil && sent!.arrived == sent!.sent, "The server has \(sent.map { "\($0.arrived) of \($0.sent)" } ?? "no session").")
        header["sent"] = sent.map { "\($0.arrived) of \($0.sent)" }

        // After sending: two texts changed in Fennec (the web fixes them too: Which text is right?) and one deleted.
        edit("glue drawer", to: "The keys are in the blue drawer, top left.")
        edit("twenty chairs", to: "We need twelve chairs and two tables for the dinner.")
        delete("quiz night")
        XCTAssert(wait(30) { self.serverSession()?.takes.sent == sent!.sent - 1 }, "The deleted dictation wasn't withdrawn from the server.")

        // The hand-off: the page opens signed in (the web half's browser), reviews and trains.
        openTrain()
        train.buttons["Open the page"].click()
        step("hand-off", of: train)
        XCTAssert(wait(900) { self.done("web-1") }, "The web half didn't finish reviewing and training.")

        // Collect: the fixes come in, two of them changed in Fennec since.
        openTrain()
        train.typeKey("]", modifierFlags: .command)
        XCTAssert(text("changed in Fennec since you sent them").waitForExistence(timeout: 60), "Collect shows no text to choose.")
        XCTAssert(text("Whisper large-v3-turbo").waitForExistence(timeout: 60), "Collect lists no model.")
        step("collect", of: train)
        train.typeKey("k", modifierFlags: .command)
        XCTAssert(text("Which text is right?").waitForExistence(timeout: 10))
        step("which-text-1", of: train)
        train.typeKey("1", modifierFlags: .command)
        XCTAssert(text("2 of 2").waitForExistence(timeout: 5) || text("1 of 1").waitForExistence(timeout: 5), "Which text is right? didn't go on.")
        step("which-text-2", of: train)
        // A click: a key's action can still be the first question's for a moment (it then changes nothing).
        train.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixed on the web")).firstMatch.click()
        XCTAssert(text("Collect").waitForExistence(timeout: 10))

        // The model: downloaded (a real one is stopped part-way and continued), checked and imported.
        // The model's row has the window's only checkbox.
        let tick = train.checkBoxes.firstMatch
        XCTAssert(tick.waitForExistence(timeout: 10), "Collect has no model to tick.")
        tick.click()
        if real {
            XCTAssert(text(" of ").waitForExistence(timeout: 120), "The download never started.")
            Thread.sleep(forTimeInterval: 20)
            step("downloading", of: train)
            tick.click()
            step("download-stopped", of: train)
            Thread.sleep(forTimeInterval: 3)
            tick.click()
        }
        XCTAssert(text("Imported").waitForExistence(timeout: real ? 2_400 : 60), "The model wasn't imported.")
        step("collected", of: train)
        XCTAssert(wait(300) { self.done("web-2") }, "The web half didn't check what Fennec sent back.")

        // Finish: the server deletes the session once Fennec has everything; Done.
        openTrain()
        train.typeKey("]", modifierFlags: .command)
        train.buttons["Finish…"].click()
        let confirm = train.sheets.buttons["Finish"]
        XCTAssert(confirm.waitForExistence(timeout: 10), "Finish… didn't ask.")
        step("finish", of: train)
        confirm.click()
        XCTAssert(text("All collected").waitForExistence(timeout: 120), "Done didn't show after Finish.")
        step("done", of: train)
        if real {
            // The model on: it transcribes the dictation no model answered (Dictations › To check › Run the models and review).
            train.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Turn on")).firstMatch.click()
            try yourModelHears()
        } else { train.buttons["Done"].click() }
        disconnect()
    }

    /// Fennec Service › Disconnect… (nothing is left behind, so it doesn't ask), then Training not connected again.
    private func disconnect() {
        menu("Open Fennec")
        XCTAssert(window.waitForExistence(timeout: 10))
        window.typeKey("5", modifierFlags: .command)
        let button = window.buttons["Disconnect…"]
        XCTAssert(button.waitForExistence(timeout: 10), "Fennec Service has no Disconnect….")
        step("connected-after-done", of: window)
        button.click()
        XCTAssert(text("Server address").waitForExistence(timeout: 10), "Disconnect didn't disconnect.")
        step("disconnected", of: window)
        window.typeKey("4", modifierFlags: .command)
        XCTAssert(text("Not connected").waitForExistence(timeout: 10), "Training still shows the server.")
        step("training-disconnected", of: window)
    }

    /// Runs the dictation no model answered through the models turned on (only the speaker's own, loaded once it is
    /// turned on) and shows what it heard.
    private func yourModelHears() throws {
        XCTAssert(window.waitForExistence(timeout: 10), "The Fennec window is gone.")
        window.click()
        window.typeKey("2", modifierFlags: .command)
        // Dictations keeps the last search: cleared.
        let search = window.textFields["Search dictations"]
        search.click(); search.typeKey("a", modifierFlags: .command); search.typeKey(.delete, modifierFlags: [])
        window.radioButtons.matching(NSPredicate(format: "label BEGINSWITH %@", "To check")).firstMatch.click()
        let panel = app.dialogs["Fennec dictation"]
        let run = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Run the models and review")).firstMatch
        // Turning a model on loads it (whisper.cpp, 1.6 GB); until then no model is ready.
        XCTAssert(wait(300) {
            guard run.waitForExistence(timeout: 5), run.isEnabled else { return false }
            run.click()
            if panel.buttons["Paste"].waitForExistence(timeout: 120) { return true }
            if panel.buttons["Close"].exists { panel.buttons["Close"].click() }
            Thread.sleep(forTimeInterval: 5)
            return false
        }, "Your model never transcribed the dictation.")
        step("transcribed-by-your-model", of: panel)
        panel.typeKey("e", modifierFlags: .command)
        step("what-your-model-heard", of: panel)
    }

    /// Training › Train your own model…, or the window brought forward.
    private func openTrain() {
        // Fennec in front: a headed run's browser may still cover it.
        app.activate()
        if !train.exists {
            menu("Open Fennec")
            XCTAssert(window.waitForExistence(timeout: 10))
            window.typeKey("4", modifierFlags: .command)
            let button = window.buttons["Train your own model…"]
            XCTAssert(button.waitForExistence(timeout: 10), "Training has no Train your own model….")
            button.click()
        }
        XCTAssert(train.waitForExistence(timeout: 10), "Train your own model didn't open.")
        train.click()
    }
    /// Fennec Service, opened from Training's Connect…: the address and key typed, checked, Connect.
    private func connect() {
        XCTAssert(text("Your server").waitForExistence(timeout: 10), "Connect… didn't open Fennec Service.")
        step("connect", of: window)
        let address = window.textFields.firstMatch
        address.click()
        // The field starts with this Mac's address: replaced, not added to.
        address.typeKey("a", modifierFlags: .command)
        // XCUITest's typeText drops ":" here; it is typed as the key it is.
        for (i, part) in (environment["FENNEC_SERVER_URL"] ?? "").split(separator: ":", omittingEmptySubsequences: false).enumerated() {
            if i > 0 { address.typeKey(";", modifierFlags: .shift) }
            address.typeText(String(part))
        }
        window.secureTextFields.firstMatch.click()
        window.secureTextFields.firstMatch.typeText(environment["FENNEC_SERVER_KEY"] ?? "")
        XCTAssert(text("Your server accepts this key.").waitForExistence(timeout: 20), "The server and key weren't accepted.")
        window.buttons["Connect"].click()
        XCTAssert(text("Connected to").waitForExistence(timeout: 20), "Connect didn't connect.")
        step("connected", of: window)
    }
    /// Dictations: the dictation whose text has `words`, its text edited and saved.
    private func edit(_ words: String, to text: String) {
        find(words)
        window.buttons["Edit the text"].click()
        let editor = window.textViews["What you said"]
        XCTAssert(editor.waitForExistence(timeout: 5), "Edit the text opened no editor.")
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(text)
        step("edited-\(words.replacingOccurrences(of: " ", with: "-"))", of: window)
        window.typeKey(.return, modifierFlags: .command)
    }
    private func delete(_ words: String) {
        find(words)
        window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Delete…")).firstMatch.click()
        XCTAssert(app.buttons["Delete"].waitForExistence(timeout: 5), "Delete… didn't ask.")
        step("delete", of: window)
        app.typeKey("d", modifierFlags: .command)
    }
    /// Dictations, All, searched for `words`, and its one row chosen.
    private func find(_ words: String) {
        menu("Dictations")
        XCTAssert(window.waitForExistence(timeout: 10))
        window.radioButtons["All"].click()
        let search = window.textFields["Search dictations"]
        search.click(); search.typeKey("a", modifierFlags: .command); search.typeText(words)
        let row = text(words)
        XCTAssert(row.waitForExistence(timeout: 10), "Dictations has no \(words).")
        row.click()
    }

    private func done(_ name: String) -> Bool { FileManager.default.fileExists(atPath: sync.appendingPathComponent(name).path) }
    private func wait(_ seconds: TimeInterval, _ ready: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ready() { return true }; Thread.sleep(forTimeInterval: 1) }
        return ready()
    }
    /// The session as the server reports it to Fennec.
    private func serverSession() -> (id: String, takes: (sent: Int, arrived: Int))? {
        guard let base = environment["FENNEC_SERVER_URL"], let url = URL(string: base + "/api/v1/session") else { return nil }
        var request = URLRequest(url: url); request.setValue("Bearer \(environment["FENNEC_SERVER_KEY"] ?? "")", forHTTPHeaderField: "Authorization")
        nonisolated(unsafe) var body: [String: Any]?
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data { body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
            done.signal()
        }.resume()
        done.wait()
        guard let body, let id = body["id"] as? String, let takes = body["takes"] as? [String: Any] else { return nil }
        return (id, (takes["sent"] as? Int ?? 0, takes["arrived"] as? Int ?? 0))
    }
}
