import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Fennec
@testable import FennecKit

extension SetupFixture {
    /// A Setup whose Keychain and OpenRouter are stand-ins.
    func setup(key: String? = nil, saved: Box<[String: String]> = Box([:]), checks: @escaping (String) -> OpenRouterKey.Check = { _ in .init(status: .works(left: 5)) }) -> Setup {
        app.readKey = { _ in key }
        return Setup(dictation: app, defaults: defaults, writeKey: { saved.value[$0] = $1 }, check: { key, _ in checks(key) })
    }
}

@MainActor final class Box<Value> { var value: Value; init(_ value: Value) { self.value = value } }

@Test @MainActor func setupStartsAtTheExplainerAndKeepsItsOwnStep() throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    #expect(f.setup().step == .explainer)
    // An install part-way through the earlier Setup (Connect, Allow, Try it) starts again at the explainer.
    f.defaults.set(2, forKey: "setupStep"); f.defaults.set(true, forKey: DefaultsKey.onboardingStarted)
    let setup = f.setup(key: "sk-or-test")
    #expect(setup.step == .explainer && setup.key == "sk-or-test")
    // Design 2.0 saves its step under its own key and reopens there.
    setup.step = .yourModel
    #expect(f.defaults.integer(forKey: DefaultsKey.setupStep) == Setup.Step.yourModel.rawValue)
    #expect(f.setup(key: "sk-or-test").step == .yourModel)
    // Without a key the later steps can't run, so Setup reopens at Key.
    #expect(f.setup().step == .key)
    // Back walks the steps; Your model moves on to Done, and Finish ends Setup and starts the next run at the explainer.
    setup.back(); #expect(setup.step == .voiceTest)
    setup.step = .yourModel; setup.chooseModel(); #expect(setup.step == .done)
    var finished = 0; setup.onFinish = { finished += 1 }
    setup.finish()
    #expect(finished == 1 && f.defaults.bool(forKey: DefaultsKey.onboardingCompleted) && setup.step == .explainer)
}

@Test @MainActor func setupKeyIsCheckedAsItChangesAndSavedOnlyOnceAccepted() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let saved = Box<[String: String]>([:])
    let replies: [String: OpenRouterKey.Status] = ["good": .works(left: 18.4), "bad": .rejected, "broke": .noCredit, "plain": .noCombiner, "mute": .noSpeech, "away": .offline]
    let setup = f.setup(saved: saved) { key in .init(status: replies[key]!, models: ["best", "openai/gpt-6-luna"]) }
    setup.debounce = .milliseconds(10)
    #expect(setup.keyStatus == nil && !setup.keyWorks && !setup.canCheckAgain)
    for (key, status) in replies {
        setup.key = key
        #expect(setup.checking)
        try await wait { !setup.checking }
        #expect(setup.keyStatus == status)
        #expect(setup.keyWorks == (key == "good") && setup.canCheckAgain == ["broke", "plain", "mute", "away"].contains(key))
        // A rejected key, or one that couldn't be checked, never replaces the saved key.
        #expect((saved.value["openrouter"] == key) == !["bad", "away"].contains(key))
        // The key Setup saves is the one Home, the badge and Models report on.
        if !["bad", "away"].contains(key) { #expect(f.app.key == status) }
        saved.value = [:]
    }
    // A newer check replaces an older one, and an emptied field clears the status.
    setup.key = "bad"; setup.key = "good"
    try await wait { !setup.checking }
    #expect(setup.keyStatus == .works(left: 18.4) && saved.value["openrouter"] == "good")
    setup.key = ""
    #expect(setup.keyStatus == nil && !setup.checking)
    // Replacing a good key drops its acceptance at once: Continue waits for the new value's own check.
    setup.key = "good"
    try await wait { setup.keyWorks }
    setup.key = "bad"
    #expect(!setup.keyWorks && !setup.canCheckAgain && setup.keyStatus == nil && setup.checking)
    try await wait { !setup.checking }
    #expect(!setup.keyWorks && setup.keyStatus == .rejected)
}

@Test @MainActor func setupKeepsACombiningModelTheKeyCanUse() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let allowed = Box<Set<String>>(["best", "anthropic/claude-haiku-5.5"])
    let setup = f.setup { _ in .init(status: .works(left: nil), models: allowed.value) }
    // A Haiku-only key moves combining off the default Luna, which it can't use.
    setup.key = "haiku-only"
    try await wait { setup.keyWorks }
    #expect(f.defaults.string(forKey: DefaultsKey.combining) == "anthropic")
    // A choice the key can use, and Consensus, are kept.
    allowed.value = ["best", "openai/gpt-6-luna", "anthropic/claude-haiku-5.5"]
    setup.key = "both"
    try await wait { setup.keyWorks }
    #expect(f.defaults.string(forKey: DefaultsKey.combining) == "anthropic")
    f.defaults.set("consensus", forKey: DefaultsKey.combining)
    setup.key = "both again"
    try await wait { setup.keyWorks }
    #expect(f.defaults.string(forKey: DefaultsKey.combining) == "consensus")
    // Haiku chosen but only Luna allowed: Luna.
    f.defaults.set("anthropic", forKey: DefaultsKey.combining); allowed.value = ["best", "openai/gpt-6-luna"]
    setup.key = "luna-only"
    try await wait { setup.keyWorks }
    #expect(f.defaults.string(forKey: DefaultsKey.combining) == "openai")
}

@Test @MainActor func aLaterKeyCheckMovesCombiningOffAnLLMTheKeyLost() async throws {
    let f = try AppFixture(cloud: ["best"]); defer { f.cleanup() }
    // Haiku chosen before the update; the key's guardrail still allows only Luna and the old Haiku.
    f.defaults.set("anthropic", forKey: DefaultsKey.combining)
    f.app.readKey = { _ in "key" }
    f.app.checkKeyOverride = { _ in .init(status: .works(left: nil), models: ["best", "openai/gpt-6-luna", "anthropic/claude-haiku-4.5"]) }
    f.app.checkKey()
    try await wait { f.app.key != nil }
    #expect(f.defaults.string(forKey: DefaultsKey.combining) == "openai")
}

@Test @MainActor func setupLeavesSpeechModelsTheKeyCantUseOutOfTheVoiceTest() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    // Before a check, every cloud model is in.
    let setup = f.setup { _ in .init(status: .works(left: nil), models: ["best", "diverse", "anthropic/claude-haiku-5.5"]) }
    #expect(setup.speechModels.count == 6)
    setup.key = "good"
    try await wait { !setup.checking }
    #expect(setup.speechModels.map(\.id) == ["best", "diverse"])
    // 2 × $0.004 a minute, for 20 phrases of 5 to 10 seconds.
    let cost = setup.voiceTestCost
    #expect(abs(cost.low - 0.008 * 20 * 5 / 60) < 1e-9 && abs(cost.high - 0.008 * 20 * 10 / 60) < 1e-9 && cost.tokenPriced.isEmpty)
}

/// The real explainer in its web view: it draws, refuses the network, and its last button moves Setup on.
@Test @MainActor func explainerRunsOfflineAndHandsOverToSetup() async throws {
    var done = 0
    let host = NSHostingView(rootView: ExplainerView { done += 1 }.frame(width: 880, height: 720))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host; defer { window.close() }
    host.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> WKWebView? { view as? WKWebView ?? view.subviews.lazy.compactMap(find).first }
    let web = try #require(find(host))
    func run(_ script: String) async throws -> Any? { try await web.callAsyncJavaScript(script, contentWorld: .page) }
    func until(_ script: String, is value: String) async throws -> Bool {
        for _ in 0..<500 {
            if !web.isLoading, let result = try? await run(script), "\(result)" == value { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
    #expect(try await until("return document.querySelector('.fwd') != null", is: "1"))
    // Bundled images load; anything from the network is refused by the policy.
    let blocked = try await run("""
        return await new Promise(resolve => {
          document.addEventListener('securitypolicyviolation', () => resolve(true), { once: true });
          fetch('https://openrouter.ai/').then(() => resolve(false), () => {});
          setTimeout(() => resolve(false), 3000);
        });
        """)
    #expect(blocked as? Bool == true)
    // End jumps to the last scene, whose Set up Fennec fires the event Setup listens for.
    _ = try await run("window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End' })); return true")
    #expect(try await until("return document.querySelector('.fwd').textContent", is: "Set up Fennec"))
    _ = try await run("document.querySelector('.fwd').click(); return true")
    try await wait { done == 1 }
    // Setup handled it, so the page's own note ("In Fennec, Setup opens here.") stays empty.
    #expect(try await run("return document.querySelector('.host-note').textContent") as? String == "")
}

@Test func explainerLoadsOnlyItsOwnBundledFiles() throws {
    let root = URL(fileURLWithPath: "/tmp/Explainer")
    #expect(ExplainerView.file(for: URL(string: "fennec-explainer://explainer/index.html")!, in: root)?.path == "/tmp/Explainer/index.html")
    #expect(ExplainerView.file(for: URL(string: "fennec-explainer://explainer/img/dunes.jpg")!, in: root)?.path == "/tmp/Explainer/img/dunes.jpg")
    #expect(ExplainerView.file(for: URL(string: "fennec-explainer://explainer/../Resources/models.json")!, in: root) == nil)
    #expect(ExplainerView.file(for: URL(string: "fennec-explainer://explainer/%2E%2E/secret")!, in: root) == nil)
    #expect(ExplainerView.file(for: URL(string: "https://example.com/index.html")!, in: root) == nil)
    #expect(ExplainerView.policy.hasPrefix("default-src 'none'") && !ExplainerView.policy.contains("http"))
    // The bundled copy is complete, fires the done event and refers to nothing outside itself.
    let bundled = try #require(Bundle.module.url(forResource: "Explainer", withExtension: nil))
    let page = try String(contentsOf: bundled.appendingPathComponent("index.html"), encoding: .utf8)
    #expect(page.contains("fennec:explainer-done"))
    for file in ["ds/tokens.css", "ds/bundle.css", "ds/bundle.js", "vendor/react.production.min.js", "vendor/react-dom.production.min.js", "img/dunes.jpg"] {
        #expect(FileManager.default.fileExists(atPath: bundled.appendingPathComponent(file).path), "\(file)")
    }
    #expect(!page.contains("https://") && !page.contains("http://"))
}
