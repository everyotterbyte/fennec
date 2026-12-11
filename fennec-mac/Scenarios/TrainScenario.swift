import XCTest

/// A training session against a real Fennec server (fennec-server's Docker setup): from a store of synthetic
/// dictations (`Fennec --seed-dictations`), Training not connected, Fennec Service's Connect typed, Start training on
/// your server with Fennec killed and launched again part-way, two texts changed in Fennec and one dictation deleted
/// after sending, the hand-off to the session's page, then the card: the fixes (two replacing the texts edited in
/// Fennec), the model downloaded and imported, Finish, and the card a past one; then Disconnect, and Training not
/// connected again.
///
/// The web half runs beside it (`fennec-server/scripts/scenario-web.ts`, Playwright): it opens the page the hand-off
/// made, reviews, trains and checks Fennec collected everything. The two take turns through `FENNEC_SYNC`, which only
/// run.sh and the web half write (a UI test can't): the app's one-time page link, `store-stopped` while run.sh holds the
/// file store, `web-1` (reviewed and trained) and `web-2` (Fennec collected everything, which it sees on the server).
/// With `FENNEC_TRAINER=real` the model is a real one: its download is stopped and continued, and after Finish it is
/// turned on and transcribes the dictation no model answered.
@MainActor
final class TrainScenario: Scenario {
    private lazy var window = app.windows["Fennec"]
    private lazy var sync = URL(fileURLWithPath: environment["FENNEC_SYNC"] ?? "", isDirectory: true)
    private var real: Bool { environment["FENNEC_TRAINER"] == "real" }

    func testTrain() throws {
        // Setup is done; the store is the seeded one, with recovered recordings To check, so Dictations opens first.
        app.launchArguments += ["-hasLaunched", "YES", "-onboardingStarted", "YES", "-onboardingCompleted", "YES"]
        launch()
        XCTAssert(window.waitForExistence(timeout: 30), "Fennec didn't open Dictations for the recovered recordings.")
        step("dictations-to-check", of: window)
        window.typeKey("5", modifierFlags: .command)
        XCTAssert(text("Not connected").waitForExistence(timeout: 10), "Training doesn't say it isn't connected.")
        step("training-not-connected", of: window)
        window.buttons["Connect…"].click()
        connect()

        // Start, then Fennec is killed part-way and launched again: it carries on where it stopped.
        openTraining()
        let start = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Start training on your server")).firstMatch
        XCTAssert(start.waitForExistence(timeout: 10) && start.isEnabled, "Training can't start a session.")
        step("ready", of: window)
        start.click()
        // run.sh stops the server's file store once some takes arrived, and starts it again once Fennec is gone.
        XCTAssert(wait(120) { self.done("store-stopped") }, "The file store was never stopped part-way.")
        Thread.sleep(forTimeInterval: 2)
        step("sending", of: window)
        let before = serverSession()?.takes
        app.terminate()
        header["killed_at"] = before.map { "\($0.arrived) of \($0.sent)" } ?? "no session yet"
        XCTAssert(wait(60) { !self.done("store-stopped") }, "The file store wasn't started again.")
        // A test run keeps keys in memory: the next launch is given the server as the Keychain would keep it.
        for name in ["FENNEC_SERVER_URL", "FENNEC_SERVER_KEY"] { app.launchEnvironment[name] = environment[name] }
        app.launch()
        XCTAssert(window.waitForExistence(timeout: 30))
        openTraining()
        XCTAssert(text("dictations sent").waitForExistence(timeout: 180), "Sending didn't finish after Fennec was launched again.")
        step("sent", of: window)
        let sent = serverSession()?.takes
        XCTAssert(sent != nil && sent!.arrived == sent!.sent, "The server has \(sent.map { "\($0.arrived) of \($0.sent)" } ?? "no session").")
        header["sent"] = sent.map { "\($0.arrived) of \($0.sent)" }

        // After sending: two texts changed in Fennec (the web fixes them too, and its fixes win) and one deleted.
        edit("glue drawer", to: "The keys are in the blue drawer, top left.")
        edit("twenty chairs", to: "We need twelve chairs and two tables for the dinner.")
        delete("quiz night")
        XCTAssert(wait(30) { self.serverSession()?.takes.sent == sent!.sent - 1 }, "The deleted dictation wasn't withdrawn from the server.")

        // The hand-off: the page opens signed in (the web half's browser), reviews and trains.
        openTraining()
        window.typeKey("o", modifierFlags: .command)
        step("hand-off", of: window)
        XCTAssert(wait(900) { self.done("web-1") }, "The web half didn't finish reviewing and training.")

        // The card: the fixes come in as they are pulled, two of them over texts edited in Fennec, and the model.
        openTraining()
        // The count of fixes that replaced an edit is behind the sent row's ⓘ.
        XCTAssert(text("fixes from the web").waitForExistence(timeout: 60), "The card doesn't count the fixes.")
        let replaced = window.buttons["Fixes that replaced your edits"]
        XCTAssert(replaced.waitForExistence(timeout: 60), "The card doesn't say a fix replaced an edit.")
        replaced.click()
        XCTAssert(text("replaced a text you edited in Fennec").waitForExistence(timeout: 10), "The ⓘ doesn't count the fixes that replaced an edit.")
        window.typeKey(.escape, modifierFlags: [])
        let download = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Download")).firstMatch
        XCTAssert(download.waitForExistence(timeout: 60), "The card lists no model to download.")
        step("on-the-web", of: window)
        // The model: downloaded (a real one is stopped part-way and continued), checked and imported.
        download.click()
        if real {
            XCTAssert(text(" of ").waitForExistence(timeout: 120), "The download never started.")
            Thread.sleep(forTimeInterval: 20)
            step("downloading", of: window)
            window.buttons["Cancel"].click()
            XCTAssert(text("Stopped").waitForExistence(timeout: 10), "Cancel didn't stop the download.")
            step("download-stopped", of: window)
            window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Download")).firstMatch.click()
        }
        let turnOn = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Turn on")).firstMatch
        XCTAssert(turnOn.waitForExistence(timeout: real ? 2_400 : 60), "The model wasn't imported.")
        step("imported", of: window)
        XCTAssert(wait(300) { self.done("web-2") }, "The web half didn't see Fennec collect everything.")

        // Finish: the server deletes the session once Fennec has everything; the card is a past one.
        openTraining()
        let more = window.menuButtons["More for this session"].exists ? window.menuButtons["More for this session"] : window.popUpButtons["More for this session"]
        XCTAssert(more.waitForExistence(timeout: 10), "The session's card has no ⋯ menu.")
        more.click()
        let finish = app.menuItems.matching(NSPredicate(format: "title == %@", "Finish…")).firstMatch
        XCTAssert(finish.waitForExistence(timeout: 5), "The ⋯ menu has no Finish….")
        finish.click()
        let confirm = window.sheets.buttons["Finish"]
        XCTAssert(confirm.waitForExistence(timeout: 10), "Finish… didn't ask.")
        step("finish", of: window)
        confirm.click()
        XCTAssert(text("Finished ·").waitForExistence(timeout: 120), "The card didn't become a past one after Finish.")
        step("finished", of: window)
        if real {
            // The model on: it transcribes the dictation no model answered (Dictations › To check › Run the models and review).
            window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Turn on")).firstMatch.click()
            try yourModelHears()
        }
        disconnect()
    }

    /// Fennec Service › Disconnect… (nothing is left behind, so it doesn't ask), then Training not connected again.
    private func disconnect() {
        menu("Open Fennec")
        XCTAssert(window.waitForExistence(timeout: 10))
        window.typeKey("6", modifierFlags: .command)
        let button = window.buttons["Disconnect…"]
        XCTAssert(button.waitForExistence(timeout: 10), "Fennec Service has no Disconnect….")
        step("connected-after-done", of: window)
        button.click()
        XCTAssert(text("Server address").waitForExistence(timeout: 10), "Disconnect didn't disconnect.")
        step("disconnected", of: window)
        window.typeKey("5", modifierFlags: .command)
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

    /// Training in the Fennec window, in front: a headed run's browser may still cover it.
    private func openTraining() {
        app.activate()
        menu("Open Fennec")
        XCTAssert(window.waitForExistence(timeout: 10))
        window.typeKey("5", modifierFlags: .command)
        XCTAssert(text("On your Fennec server").waitForExistence(timeout: 10), "Training didn't open.")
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
