import AppKit
import ApplicationServices
import Combine
import Darwin
import FennecKit
import QuartzCore
import Sparkle
import SwiftUI

@main
enum FennecApp {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--check-installation") {
            do {
                let entries = try Models.bundled()
                for entry in entries {
                    if let download = entry.download { guard download.bytes > 0, download.sha256.count == 64, URL(string: download.url)?.scheme == "https" else { throw FennecError("A model download is invalid.") } }
                }
                guard let prompt = Bundle.module.url(forResource: "consolidation-v2", withExtension: "md"), !(try String(contentsOf: prompt, encoding: .utf8)).isEmpty else { throw FennecError("The bundled prompt is missing.") }
                guard let phrases = Bundle.module.url(forResource: "test-set", withExtension: "json") else { throw FennecError("The voice test phrases are missing.") }
                let count = try TestPhrase.read(Data(contentsOf: phrases)).count
                _ = try RubyArtwork.load(seated: false); _ = try RubyArtwork.load(seated: true)
                guard let explainer = Bundle.module.url(forResource: "Explainer", withExtension: nil),
                      ["index.html", "ds/bundle.js", "vendor/react.production.min.js", "vendor/react-dom.production.min.js"].allSatisfy({ FileManager.default.fileExists(atPath: explainer.appendingPathComponent($0).path) }) else { throw FennecError("The explainer is missing.") }
                print("Fennec installation verified: \(entries.count) models, the combining prompt, \(count) voice test phrases, Ruby v3 artwork, explainer, native libraries loaded.")
                return
            } catch { fputs("Fennec installation check failed: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        #if DEBUG
        if let index = CommandLine.arguments.firstIndex(of: "--gallery") {
            guard index + 1 < CommandLine.arguments.count else { fputs("Usage: Fennec --gallery <output-dir>\n", stderr); exit(1) }
            do { try Gallery.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])); return }
            catch { fputs("Fennec gallery failed: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        // `--seed-dictations <empty folder>`: synthetic dictations for a test data folder (FENNEC_TEST_HOME), never the real one.
        if let index = CommandLine.arguments.firstIndex(of: "--seed-dictations") {
            do {
                guard index + 1 < CommandLine.arguments.count, CommandLine.arguments[index + 1].hasPrefix("/") else { throw FennecError("Usage: Fennec --seed-dictations <empty absolute folder>") }
                let root = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
                guard root.standardizedFileURL != Store.defaultRoot.standardizedFileURL, !FileManager.default.fileExists(atPath: root.appendingPathComponent("fennec.db").path) else {
                    throw FennecError("The folder already holds Fennec’s data; give an empty one.")
                }
                let counts = try TestDictations.fill(Store(root: root))
                print(TestDictations.Kind.allCases.map { "\($0.rawValue) \(counts[$0] ?? 0)" }.joined(separator: ", "))
                return
            } catch { fputs("Fennec seed failed: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        #endif
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var dictation: Dictation!
    private var status: NSStatusItem!
    private var shortcut: GlobalShortcut?
    private var panel: DictationPanel?
    private var library: NSWindow?
    private var setupWindow: NSWindow?
    private var setup: Setup?
    private var setupVoiceTest: VoiceTest?
    private var setupTitle: AnyCancellable?
    /// Record training speech's own window, opened from Training, and its session, which Setup's Your model shares.
    private var trainingWindow: NSWindow?
    private var training: VoiceTest?
    private var tuneWindow: NSWindow?
    private var tune: Tune?
    private var tuneResultsWindow: NSWindow?
    /// The voice test in each other language, its window and session kept for as long as Fennec runs.
    private var voiceTests: [String: (window: NSWindow, test: VoiceTest)] = [:]
    private var train: Train?
    private var observation: AnyCancellable?
    private var panelFrame: CGRect?
    private var panelTargetFrame: CGRect?
    private var panelAnimation = 0
    private var shortcutObservation: AnyCancellable?
    private var lastStatus: String?
    private var explainer: NSWindow?
    /// Sparkle, only in a release build: `release.sh` writes its public key into Info.plist.
    private var updater: SPUStandardUpdaterController?
    private var channelObservation: AnyCancellable?
    /// A scheduled update Sparkle would show behind other windows waits in the menu instead.
    private var updateWaiting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            guard (try? Models.bundled())?.first?.id == "apple:speech-transcriber" else {
                throw FennecError("Fennec’s bundled model catalog is missing or invalid. Rebuild the app.")
            }
            var dataRoot = Store.defaultRoot
            #if DEBUG
            // UI verification and scenarios use an isolated data folder, keys in memory and their own preferences.
            if let path = TestMode.home {
                guard path.hasPrefix("/") else { throw FennecError("FENNEC_TEST_HOME must be an absolute path.") }
                guard Bundle.main.bundleIdentifier != "app.fennec.dictation" else { throw FennecError("FENNEC_TEST_HOME needs the debug app, whose preferences are its own: sh build.sh debug.") }
                dataRoot = URL(fileURLWithPath: path, isDirectory: true)
            }
            #endif
            dictation = try Dictation(store: Store(root: dataRoot))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Fennec could not start"
            alert.informativeText = "\(error.localizedDescription) Existing data was kept."
            alert.addButton(withTitle: "Quit")
            alert.runModal(); NSApp.terminate(nil); return
        }
        installApplicationMenu()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.toolTip = "Fennec · \(GlobalShortcut.label) to dictate"
        dictation.showPanel = { [weak self] frame in self?.showPanel(frame: frame) }
        dictation.hidePanel = { [weak self] in self?.hidePanel() }
        // Its voice test closes, and the mix's, which no longer matches.
        dictation.languageRemoved = { [weak self] in self?.voiceTests[$0]?.window.close(); self?.voiceTests[Language.mixed]?.window.close() }
        observation = dictation.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatus(); self?.resizePanel() }
        }
        var testRun = false
        #if DEBUG
        // The installed Fennec keeps its shortcut during a test run.
        testRun = TestMode.home != nil
        // A scenario's video holds only Fennec.
        if testRun { NSApp.hideOtherApplications(nil) }
        #endif
        #if DEBUG
        // A test run's server, saved as Connect saves it.
        if let url = TestMode.serverURL, let key = TestMode.serverKey {
            UserDefaults.standard.set(url, forKey: DefaultsKey.serverURL); try? Keys.set(Train.keyAccount, value: key)
        }
        #endif
        // Train sends what is left of a session, pulls fixes and watches its expiry while Fennec runs and is connected;
        // made before the Fennec window, which shows it.
        let train = Train(dictation: dictation)
        #if DEBUG
        if let file = TestMode.pageLinks {
            train.openURL = { FileManager.default.createFile(atPath: file, contents: Data($0.absoluteString.utf8), attributes: [.posixPermissions: 0o600]) }
        }
        #endif
        self.train = train
        if !testRun {
            if Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil {
                updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
                channelChanged(check: false)
                channelObservation = NotificationCenter.default.publisher(for: .updateChannelChanged).sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.channelChanged(check: true) }
                }
            }
            do { shortcut = try GlobalShortcut { [weak self] in self?.shortcutPressed() } }
            catch { dictation.message = error.localizedDescription; openLibrary(section: .settings) }
        }
        shortcutObservation = NotificationCenter.default.publisher(for: .shortcutChanged).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.lastStatus = nil; self?.installApplicationMenu(); self?.updateStatus() }
        }
        updateStatus(); dictation.checkKey()
        train.start()
        // Setup opens on a fresh install and on later launches until it is finished.
        let defaults = UserDefaults.standard
        if dictation.history.contains(where: { $0.toCheck == .recovered }) { openLibrary(section: .toCheck) }
        else if !defaults.bool(forKey: DefaultsKey.hasLaunched) {
            defaults.set(true, forKey: DefaultsKey.hasLaunched); defaults.set(true, forKey: DefaultsKey.onboardingStarted)
            openSetup()
        } else if defaults.bool(forKey: DefaultsKey.onboardingStarted), !defaults.bool(forKey: DefaultsKey.onboardingCompleted) { openSetup() }
    }

    private func installApplicationMenu() {
        let menu = NSMenu()
        let app = NSMenuItem(); app.submenu = NSMenu()
        let start = app.submenu!.addItem(withTitle: "Start dictation", action: #selector(toggle), keyEquivalent: GlobalShortcut.key)
        start.keyEquivalentModifierMask = GlobalShortcut.flags
        start.target = self
        app.submenu?.addItem(.separator())
        let open = app.submenu!.addItem(withTitle: "Open Fennec", action: #selector(openFennec), keyEquivalent: "")
        open.target = self
        let settings = app.submenu!.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        app.submenu?.addItem(.separator())
        app.submenu?.addItem(withTitle: "Quit Fennec", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(app)
        let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        edit.submenu = NSMenu(title: "Edit")
        for (title, selector, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select all", "selectAll:", "a")] {
            edit.submenu?.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        let redo = NSMenuItem(title: "Redo", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.submenu?.insertItem(redo, at: 1)
        menu.addItem(edit); NSApp.mainMenu = menu
    }

    /// The menu bar icon and its menu (spec › Menu bar): the badge only for a problem, never for a suggestion.
    private func updateStatus() {
        guard status != nil else { return }
        let phase = dictation.phase, needs = Need.all(dictation), next = dictation.suggestions.next?.item
        let choices = dictation.languageChoices.count > 1 ? dictation.languageChoices : []
        let key = "\(phase)|\(needs)|\(String(describing: next))|\(updateWaiting)|\(GlobalShortcut.label)|\(choices)|\(dictation.language)"
        guard key != lastStatus else { return }
        lastStatus = key
        let working = phase == .transcribing || phase == .combining
        status.button?.image = foxIcon(state: phase == .listening ? .listening : working ? .working : needs.isEmpty ? .idle : .attention)
        status.button?.setAccessibilityLabel("Fennec, \(phase == .listening ? "listening" : working ? "working" : needs.isEmpty ? "idle" : "needs you")")
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector?, key: String = "", modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers; item.target = self
            return item
        }
        let dictating = phase == .starting || phase == .listening
        let finishSetup = phase == .idle && !Need.setupFinished
        let title = finishSetup ? "Finish Setup…" : phase == .idle ? "Start Dictation" : dictating ? "Finish Dictation" : "Show Dictation"
        // Finish Setup… opens Setup even while one of its takes owns the shortcut.
        let action = finishSetup ? #selector(finishSetupChosen) : #selector(toggle)
        if let first = NSApp.mainMenu?.items.first?.submenu?.items.first { first.title = title; first.action = action }
        _ = add(title, action, key: GlobalShortcut.key, modifiers: GlobalShortcut.flags)
        if phase != .idle { _ = add("Cancel Dictation", #selector(cancelDictation), key: "\u{1b}", modifiers: []) }
        else { _ = add("Copy Last Dictation", #selector(copyLast), key: "c", modifiers: [.control, .command]).isEnabled = lastText != nil }
        // Only when there is more than one choice: the choices, the dictation language ticked.
        if !choices.isEmpty {
            let languages = NSMenu()
            for code in choices {
                let item = languages.addItem(withTitle: Language.name(code), action: #selector(dictateIn(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = code; item.state = code == dictation.language ? .on : .off
            }
            add("Dictate In", nil).submenu = languages
        }
        // Unfinished Setup is already the first item while idle, so Needs you leaves it out then.
        let listed = finishSetup ? needs.filter { $0 != .setup } : needs
        if !listed.isEmpty {
            menu.addItem(.separator()); menu.addItem(.sectionHeader(title: "Needs you"))
            for need in listed { add(need.item, #selector(fix(_:))).representedObject = need }
        }
        // A waiting update shows even beside a problem; Home's suggestion only when nothing needs you.
        let suggestion = needs.isEmpty ? next : nil
        if updateWaiting || suggestion != nil {
            menu.addItem(.separator()); menu.addItem(.sectionHeader(title: "Worth doing next"))
            if updateWaiting { _ = add("Update Fennec…", #selector(showUpdate)) }
            if let suggestion { _ = add(suggestion, #selector(doNext)) }
        }
        menu.addItem(.separator())
        _ = add("Open Fennec", #selector(openFennec))
        _ = add("Dictations", #selector(openDictations))
        _ = add("Tuning", #selector(openTuning))
        _ = add("Settings…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        _ = add("Report a Problem…", #selector(reportProblem))
        _ = add("Suggest an Idea…", #selector(suggestIdea))
        menu.addItem(.separator())
        if let updater, !updateWaiting { menu.addItem(withTitle: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "").target = updater }
        menu.addItem(withTitle: "Quit Fennec", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }
    /// The newest final text, for a paste that went to the wrong place.
    private var lastText: String? { dictation.history.first { $0.finalText != nil && !$0.isTrainingSpeech && $0.status == .approved }?.finalText }

    @objc private func toggle() { shortcutPressed() }
    @objc private func finishSetupChosen() { openSetup() }
    @objc private func cancelDictation() { dictation.cancel() }
    @objc private func dictateIn(_ item: NSMenuItem) { if let code = item.representedObject as? String { dictation.language = code } }
    @objc private func copyLast() {
        guard let text = lastText else { return }
        PasteTarget.clipboard.clearContents(); PasteTarget.clipboard.setString(text, forType: .string)
    }
    @objc private func fix(_ item: NSMenuItem) { (item.representedObject as? Need)?.open() }
    @objc private func doNext() {
        guard let next = dictation.suggestions.next else { return }
        next.run(dictation)
    }
    @objc private func showUpdate() { updater?.checkForUpdates(nil) }
    /// Nightly builds are looked for every hour, Sparkle's shortest interval; releases once a day.
    private func channelChanged(check: Bool) {
        guard let updater = updater?.updater else { return }
        let nightly = UserDefaults.standard.bool(forKey: DefaultsKey.nightlyUpdates)
        updater.updateCheckInterval = nightly ? 3_600 : 86_400
        if check && nightly { updater.checkForUpdatesInBackground() }
    }
    @objc private func openFennec() { openLibrary(section: .home) }
    @objc private func openDictations() { openLibrary(section: .dictations) }
    @objc private func openTuning() { openLibrary(section: .tuning) }
    @objc private func openSettings() { openLibrary(section: .settings) }
    @objc private func reportProblem() { Feedback.open(.problem, dictation: dictation, serverConnected: train?.client != nil) }
    @objc private func suggestIdea() { Feedback.open(.idea, dictation: dictation, serverConnected: train?.client != nil) }
    /// Where `Navigate.to` goes.
    func open(_ destination: Navigate.Destination) {
        switch destination {
        case .startTune(let language, let source, let newTakes):
            pauseTunes()
            if source == .dictations { tuneEngine.startNew(); openTune() } else { openVoiceTest(language, newTakes: newTakes, fresh: true) }
        case .continueTune(let id):
            guard let record = dictation.tunes.first(where: { $0.id == id }) else { return }
            pauseTunes(except: id)
            if record.source == .dictations { tuneEngine.resume(id); openTune() }
            // Setup's voice test continues in Setup until Setup is finished.
            else if record.language == Language.english && !UserDefaults.standard.bool(forKey: DefaultsKey.onboardingCompleted) { openSetup() }
            else { openVoiceTest(record.language, tune: record) }
        case .endTune(let id):
            guard let record = dictation.tunes.first(where: { $0.id == id }) else { return }
            Task {
                // The engine that holds it, or one of its own, so the tune running elsewhere is left alone.
                if record.source == .dictations { await (tune?.tuneID == id ? tuneEngine : Tune(dictation: dictation)).end(id); return }
                let open = (voiceTests.values.map(\.test) + [setupVoiceTest].compactMap(\.self)).first { $0.tuneID == id }
                guard let test = open ?? (try? voiceTestEngine(tune: record)), test.tuneID == id else { return }
                await test.end()
            }
        case .tuneResults(let id): openTuneResults(id)
        case .rerunTune(let id):
            guard let record = dictation.tunes.first(where: { $0.id == id }) else { return }
            pauseTunes()
            if record.source == .dictations { tuneEngine.rerun(id); openTune(); return }
            // A voice test runs its set's kept takes again in its own window, from the introduction.
            let ready = Set(Setup.speechModels(dictation.models.catalog).filter { dictation.models.isReady($0) }.map(\.id))
            guard let new = try? dictation.store.rerunTune(id, models: record.models.filter(ready.contains)) else { return }
            dictation.refreshTunes()
            openVoiceTest(record.language, tune: dictation.tunes.first { $0.id == new })
        case .setup: openSetup()
        case .setupAgain: openSetup(again: true)
        case .recordTraining: openTraining()
        case .collect: train?.collect(); train?.showCard = true; openLibrary(section: .training)
        case .download:
            if let id = dictation.serverSession.ready?.id, let model = train?.models.first(where: { $0.id == id }) { train?.choose(model) }
            train?.showCard = true; openLibrary(section: .training)
        case .explainer: openExplainer()
        default: openLibrary(section: destination)
        }
    }

    /// Setup; "again" starts it from the explainer.
    @objc private func openSetup(again: Bool = false) {
        if again { UserDefaults.standard.set(Setup.Step.explainer.rawValue, forKey: DefaultsKey.setupStep); setup?.step = .explainer }
        if setupWindow == nil {
            // One engine on English's set at a time: Setup's.
            voiceTests[Language.english]?.window.close(); voiceTests[Language.english] = nil
            let setup = Setup(dictation: dictation), voiceTest: VoiceTest, training: VoiceTest
            do { voiceTest = try VoiceTest(dictation: dictation); training = try trainingSpeech() } catch {
                let alert = NSAlert(); alert.messageText = "Setup could not open"; alert.informativeText = error.localizedDescription; alert.runModal(); return
            }
            // Setup's voice test ranks the speech models the key can use.
            voiceTest.speechModels = { [weak setup] in setup?.speechModels ?? [] }; voiceTest.refreshResults()
            setup.onFinish = { [weak self] in self?.setupWindow?.close(); self?.dictation.tuned(); self?.lastStatus = nil; self?.updateStatus() }
            let window = focusedWindow(title: "Fennec Setup", content: SetupView(setup: setup, voiceTest: voiceTest, training: training, dictation: dictation),
                                       focused: { [weak voiceTest, weak training] in voiceTest?.active = $0; training?.active = $0 },
                                       closed: { [weak voiceTest, weak training] in voiceTest?.close(); training?.close() })
            setupTitle = setup.$step.sink { [weak window] in window?.title = $0 == .explainer ? "Welcome to Fennec" : "Fennec Setup" }
            setupWindow = window; self.setup = setup; setupVoiceTest = voiceTest
        }
        setupWindow?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    /// How Fennec works, on its own: the explainer's last button closes it.
    private func openExplainer() {
        if explainer == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "How Fennec works"; window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ExplainerView { [weak window] in window?.close() })
            window.center(); explainer = window
        }
        explainer?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    /// Dictation is offered once Setup is finished; until then ⌃R opens Setup, or records the voice test it is running.
    private func shortcutPressed() {
        if Need.setupFinished || dictation.shortcutOwner != nil || dictation.phase != .idle { dictation.toggle() } else { openSetup() }
    }

    /// Record training speech, one session whichever window shows it: Setup's Your model or its own window.
    private func trainingSpeech() throws -> VoiceTest {
        if let training { return training }
        let training = try VoiceTest(dictation: dictation, training: true)
        self.training = training
        return training
    }
    /// Record training speech in its own window, from Training. The shortcut records in it only while its window is
    /// focused or a take is recording.
    private func openTraining() {
        if trainingWindow == nil {
            do {
                let voiceTest = try trainingSpeech()
                let close: () -> Void = { [weak self] in self?.trainingWindow?.close() }
                trainingWindow = focusedWindow(title: "Record training speech",
                                               content: RecordTrainingView(voiceTest: voiceTest, dictation: dictation, steps: [], current: 0, back: close, done: close),
                                               focused: { [weak voiceTest] in voiceTest?.active = $0 }, closed: { [weak voiceTest] in voiceTest?.close() })
            } catch {
                let alert = NSAlert(); alert.messageText = "Record training speech could not open"; alert.informativeText = error.localizedDescription; alert.runModal(); return
            }
        }
        trainingWindow?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    /// The voice test in another language, from Settings: it ranks the speech models the key can use that hear it, and
    /// opens where it was. The shortcut records in it only while its window is focused or a take is recording.
    /// A tune with a voice test in a language or the mix of the speaker's languages, on earlier takes or `newTakes`.
    /// A voice test ranking the speech models the key can use: a given tune's, or the language's current set.
    private func voiceTestEngine(language: String = Language.english, tune: TuneRecord? = nil) throws -> VoiceTest {
        let dictation: Dictation = dictation, test = try VoiceTest(dictation: dictation, language: language, tune: tune)
        test.speechModels = { [unowned dictation] in Setup.speechModels(dictation.models.catalog) }
        test.opensResults = true
        test.refreshResults()
        return test
    }
    /// A tune with a voice test: a given one (`tune`), or New tune…'s (`fresh`), on earlier takes or `newTakes`. While
    /// Setup is open, English's is Setup's.
    private func openVoiceTest(_ language: String, newTakes: Bool = false, fresh: Bool = false, tune record: TuneRecord? = nil) {
        guard !Language.unspaced.contains(language) else { return }
        if language == Language.english, setupWindow != nil { return openSetup() }
        // A window is for one set, and a mix's for the languages it opened with.
        let mix = record?.languages ?? (language == Language.mixed ? dictation.languages : [])
        let set = record?.set ?? dictation.currentSet(language, languages: mix)
        if let open = voiceTests[language], open.test.languages != mix || set != nil && open.test.setID != set || record.map({ !$0.finished && $0.id != open.test.tuneID }) == true {
            open.window.close(); voiceTests[language] = nil
        }
        if voiceTests[language] == nil {
            do {
                let test = try voiceTestEngine(language: language, tune: record)
                let close: () -> Void = { [weak self] in self?.voiceTests[language]?.window.close() }
                let window = focusedWindow(title: "Voice test" + test.inLanguage, content: VoiceTestStep(voiceTest: test, dictation: dictation, close: close),
                                           focused: { [weak test] in test?.active = $0 }, closed: { [weak test] in test?.close() })
                voiceTests[language] = (window, test)
            } catch {
                let alert = NSAlert(); alert.messageText = "The voice test could not open"; alert.informativeText = error.localizedDescription; alert.runModal(); return
            }
        }
        // New tune… makes a new tune: one paused on this set stays on its card.
        if fresh { voiceTests[language]?.test.leaveResults() }
        if newTakes { voiceTests[language]?.test.newTakes() }
        voiceTests[language]?.test.refreshResults()
        voiceTests[language]?.window.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    /// Tune's engine, one for as long as Fennec runs.
    private var tuneEngine: Tune {
        if let tune { return tune }
        let tune = Tune(dictation: dictation); self.tune = tune
        return tune
    }
    /// One tune runs at a time: starting or continuing one pauses the one comparing.
    private func pauseTunes(except id: String? = nil) {
        if let tune, tune.screen == .comparing, tune.tuneID != id { tune.pause() }
        for test in voiceTests.values.map(\.test) + [setupVoiceTest].compactMap(\.self) where test.session && test.tuneID != id { test.pause() }
    }
    /// A finished tune's Results, as it finished: Use these models takes its recommendation.
    private func openTuneResults(_ id: String) {
        guard let record = dictation.tunes.first(where: { $0.id == id }), record.standing != nil else { return }
        tuneResultsWindow?.close()
        let close: () -> Void = { [weak self] in self?.tuneResultsWindow?.close() }
        tuneResultsWindow = focusedWindow(title: "Tune", content: StoredResults(dictation: dictation, tune: record, close: close), focused: { _ in }, closed: {})
        tuneResultsWindow?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    /// Tune, one for as long as Fennec runs: closing its window while it compares pauses it, and it opens where it was.
    private func openTune() {
        if tuneWindow == nil {
            let tune = tuneEngine
            tune.close = { [weak self] in self?.tuneWindow?.close() }
            tuneWindow = focusedWindow(title: "Tune", content: TuneView(tune: tune, dictation: dictation), focused: { _ in },
                                       closed: { [weak tune] in if tune?.screen == .comparing { tune?.pause() } })
            self.tune = tune
        }
        tune?.load()
        tuneWindow?.makeKeyAndOrderFront(nil); NSApp.activate()
    }

    /// A Setup-sized window in Fennec's theme that reports keyboard focus and closing to its model.
    private func focusedWindow(title: String, content: some View, focused: @escaping @MainActor (Bool) -> Void, closed: @escaping @MainActor () -> Void) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title; window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 820, height: 660)
        window.contentView = NSHostingView(rootView: content.frame(minWidth: 820, minHeight: 660).background(Color(nsColor: .windowBackgroundColor)).modifier(FennecTheme()))
        for (name, value) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in MainActor.assumeIsolated { focused(value) } }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in MainActor.assumeIsolated { closed() } }
        window.center()
        return window
    }

    private func openLibrary(section: Navigate.Destination) {
        if library == nil {
            // The split view lays its toolbar over the content itself: without a full-size content view it covers the top of each section.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 680),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Fennec"; window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 1_000, height: 600)
            window.contentView = NSHostingView(rootView: LibraryView(dictation: dictation, train: train))
            window.center(); library = window
        }
        dictation.refreshHistory()
        library?.makeKeyAndOrderFront(nil); NSApp.activate()
        // Drawn first, so the window's view is there to hear which section to show.
        library?.displayIfNeeded()
        Navigate.show(section)
    }

    private func showPanel(frame: CGRect?) {
        if panel == nil {
            let panel = DictationPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Fennec dictation"
            panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
            panel.isMovableByWindowBackground = true; panel.becomesKeyOnlyIfNeeded = false
            panel.contentView = NSHostingView(rootView: PanelView(dictation: dictation))
            panel.onCancel = { [weak self] in self?.dictation.escape() }
            self.panel = panel
        }
        panelFrame = frame ?? NSScreen.main?.visibleFrame
        resizePanel()
        guard let panel else { return }
        panelAnimation += 1
        let opening = !panel.isVisible
        if opening {
            panel.alphaValue = 0
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let content = panel.contentView {
                content.wantsLayer = true
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 0.98; scale.toValue = 1; scale.duration = 0.18
                scale.timingFunction = CAMediaTimingFunction(name: .easeOut)
                content.layer?.add(scale, forKey: "panelOpenScale")
            }
        }
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18; context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    private func hidePanel() {
        guard let panel else { return }
        panelAnimation += 1; let animation = panelAnimation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: { @Sendable [weak self, weak panel] in
            Task { @MainActor in
                guard let self, self.panelAnimation == animation else { return }
                panel?.orderOut(nil)
            }
        }
    }

    private func resizePanel() {
        guard let panel, let content = panel.contentView, let screen = panelFrame else { return }
        let height = min(screen.height * 0.7, max(180, content.fittingSize.height))
        let frame = NSRect(x: screen.midX - 340, y: screen.maxY - screen.height * 0.22 - height, width: 680, height: height)
        guard panelTargetFrame != frame else { return }
        panelTargetFrame = frame
        if panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25; context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else { panel.setFrame(frame, display: true) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard dictation != nil else { return .terminateNow }
        setupVoiceTest?.close(); training?.close(); tune?.pause(); voiceTests.values.forEach { $0.test.close() }
        if dictation.approving { return .terminateCancel }
        if dictation.phase != .idle {
            dictation.cancel()
            // Cancelling a dictation heard again returns to its review, which a second cancel ends like any review.
            if dictation.phase == .review { dictation.cancel() }
            if dictation.phase != .idle { return .terminateCancel }
        }
        return .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openLibrary(section: .home) }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) { updateStatus() }
}

private final class DictationPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Where screens send the person.
@MainActor enum Navigate {
    /// A section of the Fennec window (To check is Dictations' filter, Keys a group of Settings), Tuning with New tune…
    /// open (`newTune`), a tune started from New tune…, continued, ended or opened at its Results, Setup (`setupAgain`
    /// from its first step), Record training speech, Training after Collect now (`collect`) or after starting the ready
    /// model's download (`download`), the explainer, or How Fennec works.
    enum Destination: Hashable {
        case home, dictations, toCheck, models, tuning, training, service, settings, keys, setup, setupAgain, recordTraining, collect, download, explainer
        case newTune(String, TuneRecord.Source), startTune(String, TuneRecord.Source, newTakes: Bool), continueTune(String), endTune(String), tuneResults(String), rerunTune(String)
    }
    /// Opens the destination's window and brings Fennec forward.
    static func to(_ destination: Destination) { (NSApp?.delegate as? AppDelegate)?.open(destination) }
    /// Shows a section in the Fennec window, if it is there, without opening or raising it.
    static func show(_ section: Destination) { NotificationCenter.default.post(name: .fennecSection, object: section) }
}
extension Notification.Name { static let fennecSection = Notification.Name("FennecSection") }

/// The preference keys in `UserDefaults`. The strings are stored, so they never change.
enum DefaultsKey {
    static let enabledModels = "enabledModels", combining = "combining", combiningPromptVersion = "combiningPromptVersion"
    static let soundCues = "soundCues", textSize = "textSize", microphoneUID = "microphoneUID"
    static let shortcutCode = "shortcutCode", shortcutFlags = "shortcutFlags", shortcutCharacter = "shortcutCharacter", shortcutLabel = "shortcutLabel"
    static let hasLaunched = "hasLaunched", onboardingStarted = "onboardingStarted", onboardingCompleted = "onboardingCompleted"
    /// Design 2.0's own key: the earlier Setup's `setupStep` is ignored, so an install part-way through it starts at the explainer.
    static let setupStep = "setup2Step"
    /// The OpenRouter model IDs the key could use at its last check, for leaving the others out of the voice test.
    static let openRouterKeyModels = "openRouterKeyModels"
    static let onboardingTestSet = "onboardingTestSet", trainingRound = "trainingRound"
    static let tunedAt = "tunedAt", tuneNotNow = "tuneNotNow", trainNotNow = "trainNotNow", turnOnNotNow = "turnOnNotNow", downloadNotNow = "downloadNotNow"
    /// Fennec server's address (its key is in the Keychain), the session Fennec sent to it until the server deletes it, and
    /// the `client_id` of that send.
    static let serverURL = "serverURL", serverSession = "serverSession", serverClient = "serverClient"
    /// Settings › Fennec › Updates: the feed's nightly items are offered too.
    static let nightlyUpdates = "nightlyUpdates"
    /// The speaker's languages besides English, in the order added, and the dictation language (spec › Languages).
    static let languages = "languages", dictationLanguage = "dictationLanguage"
    /// Each other language's cloud models, once its voice test chose them: language code → model IDs.
    static let languageModels = "languageModels"
}

/// Sparkle's gentle reminders: Fennec has no Dock icon, so a scheduled update shows at once only in focus, otherwise as Update Fennec… in the menu.
extension AppDelegate: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { immediateFocus }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        updateWaiting = !handleShowingUpdate; updateStatus()
    }
    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { updateWaiting = false; updateStatus() }
    func standardUserDriverWillFinishUpdateSession() { updateWaiting = false; updateStatus() }
}

/// The feed holds the newest release and the newest nightly build; Sparkle offers the newer of those it is allowed.
extension AppDelegate: @preconcurrency SPUUpdaterDelegate {
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UserDefaults.standard.bool(forKey: DefaultsKey.nightlyUpdates) ? ["nightly"] : []
    }
}

extension Notification.Name { static let updateChannelChanged = Notification.Name("FennecUpdateChannelChanged") }
