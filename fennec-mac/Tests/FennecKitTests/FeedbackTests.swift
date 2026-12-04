import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

@MainActor @Suite struct FeedbackTests {
    @Test func aProblemCarriesDiagnosticsWithoutKeysOrPaths() throws {
        let f = try AppFixture(cloud: ["fast"]); defer { f.cleanup() }
        f.app.models.enabled = ["fast"]
        f.defaults.set("anthropic", forKey: DefaultsKey.combining)
        f.app.readKey = { $0 == "openrouter" ? "sk-or-secret" : nil }
        let text = Feedback.diagnostics(f.app, serverConnected: false, defaults: f.defaults, microphone: .authorized, pasting: true)
        #expect(text.contains("Speech models: Fast"))
        #expect(text.contains("Keys: OpenRouter\n"))
        #expect(text.contains("Microphone allowed: yes"))
        #expect(!text.contains("sk-or-secret") && !text.contains(f.root.path) && !text.contains(NSUserName()) && !text.contains("/"))
        let url = Feedback.url(.problem, diagnostics: text).absoluteString
        #expect(url.hasPrefix("https://github.com/everyotterbyte/fennec/issues/new?template=problem.yml&part=Mac%20app&diagnostics="))
        #expect(url.utf8.count < 8000)
    }

    @Test func theSpeakersOwnModelsAreCountedNotNamed() throws {
        let f = try AppFixture(cloud: ["fast"]); defer { f.cleanup() }
        f.app.models.catalog.append(Model(id: "imported:jane", name: "Jane Doe's voice", kind: "local"))
        f.app.models.enabled = ["fast", "imported:jane"]
        let text = Feedback.diagnostics(f.app, serverConnected: false, defaults: f.defaults, microphone: .authorized, pasting: true)
        #expect(text.contains("Speech models: Fast, 1 of your own\n") && !text.contains("Jane"))
    }

    @Test func aPlusSurvivesTheLink() {
        #expect(URLComponents(url: Feedback.url(.problem, diagnostics: "C++ & 50%"), resolvingAgainstBaseURL: false)?.queryItems?.last?.value == "C++ & 50%")
        #expect(!Feedback.url(.problem, diagnostics: "C++").absoluteString.contains("+"))
    }

    @Test func anIdeaCarriesNoDiagnostics() {
        #expect(Feedback.url(.idea, diagnostics: nil).absoluteString == "https://github.com/everyotterbyte/fennec/issues/new?template=idea.yml&part=Mac%20app")
    }
}
