import AppKit
import AVFoundation
import FennecKit
import SwiftUI

/// A problem: something that stops or loses dictation (spec › Menu bar). The menu's Needs you, Home's problem card and
/// the menu bar badge show these and nothing else; pasting not allowed is not one, since approval copies instead.
enum Need: CaseIterable {
    /// `session`: Fennec server deletes a session within a day, with fixes or models not yet in Fennec.
    case setup, microphone, key, credit, recovered, session
    /// The menu's item, in title case.
    var item: String {
        switch self {
        case .setup: "Finish Setup…"; case .microphone: "Allow the Microphone…"; case .key: "OpenRouter Didn’t Accept Your Key…"
        case .credit: "OpenRouter Is Out of Credit…"; case .recovered: "Review a Recovered Recording…"; case .session: "Collect From Your Server"
        }
    }
    /// Home's heading.
    var heading: String {
        switch self {
        case .setup: "Fennec isn’t set up yet"; case .microphone: "Fennec can’t hear you yet"; case .key, .credit: "Fennec can’t reach its models"
        case .recovered: "Fennec kept a recording for you"; case .session: "Your server deletes a session soon"
        }
    }
    /// The problem card's line.
    var line: String {
        switch self {
        case .setup: "Setup isn’t finished"; case .microphone: "The microphone isn’t allowed"; case .key: "OpenRouter didn’t accept your key"
        case .credit: "Your OpenRouter key is out of credit"; case .recovered: "A recording was never reviewed"
        case .session: "Fixes or models aren’t in Fennec yet"
        }
    }
    /// Its fix, the card's primary button.
    var fix: String {
        switch self {
        case .setup: "Finish Setup…"; case .microphone: "Allow the microphone…"; case .key: "Replace the key…"; case .credit: "Add credit…"; case .recovered: "Review it…"
        case .session: "Collect now"
        }
    }
    /// Setup is finished, or this install finished the earlier Setup and never started Design 2.0's.
    @MainActor static var setupFinished: Bool { UserDefaults.standard.bool(forKey: DefaultsKey.onboardingCompleted) || !UserDefaults.standard.bool(forKey: DefaultsKey.onboardingStarted) }
    @MainActor static func all(_ dictation: Dictation, microphone: AVAuthorizationStatus = Recorder.access) -> [Need] {
        allCases.filter { need in
            switch need {
            case .setup: !setupFinished
            case .microphone: [.denied, .restricted].contains(microphone)
            case .key: dictation.key == .rejected
            case .credit: dictation.key == .noCredit
            case .recovered: dictation.recoveredCount > 0
            case .session: dictation.serverExpiring != nil
            }
        }
    }
    /// Opens the fix: Setup, the microphone's privacy settings, the keys, OpenRouter's credits or To check.
    @MainActor func open() {
        switch self {
        case .setup: Navigate.to(.setup)
        case .microphone: if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
        case .key: Navigate.to(.keys)
        case .credit: NSWorkspace.shared.open(URL(string: "https://openrouter.ai/settings/credits")!)
        case .recovered: Navigate.to(.toCheck)
        case .session: Navigate.to(.collect)
        }
    }
}

extension Suggestions.Next {
    /// The menu's line under Worth doing next.
    var item: String? {
        switch self {
        case .dictate: nil; case .tune: "Tune: Compare Models on Your Dictations…"; case .train: "Train Your Own Model"; case .turnOn(let name): "Turn On \(name)"; case .download(let name): "Download \(name)"
        }
    }
    /// What Home's card and the notification say.
    func line(_ suggestions: Suggestions) -> String {
        switch self {
        case .dictate: "Dictate as you normally would"
        case .tune: "Find out which models hear your real dictations best"
        case .train: suggestions.newest.map { "Train the next version of \($0.name)" } ?? "Train a model of your voice"
        case .turnOn(let name): "Turn on \(name), your own model"
        case .download: "A model of your voice is ready"
        }
    }
    /// Does it: Tune, Train or Turn on.
    @MainActor func run(_ dictation: Dictation) {
        switch self {
        case .dictate: return
        case .tune: Navigate.to(.newTune(Language.english, .dictations))
        case .train: Navigate.to(.training)
        case .download: Navigate.to(.download)
        case .turnOn: if let id = dictation.suggestions.newest?.id, let model = dictation.models.catalog.first(where: { $0.id == id }) { dictation.models.setEnabled(model, true) }
        }
    }
}

/// Import a trained model…: asks for the package, then checks and adds it.
@MainActor func importTrainedModel(_ models: Models) {
    let panel = NSOpenPanel(); panel.title = "Import a trained model"; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.treatsFilePackagesAsDirectories = true
    if panel.runModal() == .OK, let url = panel.url { models.importPackage(url) }
}
/// Export for training…: asks where, exports every take marked for training, then shows the folder.
@MainActor func exportForTraining(_ store: Store) throws {
    let panel = NSSavePanel(); panel.title = "Export for training"; panel.nameFieldStringValue = "Fennec export \(Date().formatted(.iso8601.year().month().day()))"; panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    try store.export(to: url); NSWorkspace.shared.activateFileViewerSelecting([url])
}
