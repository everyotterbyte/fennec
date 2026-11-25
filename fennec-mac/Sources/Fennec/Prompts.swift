import Foundation
import FennecKit

enum Prompts {
    static let defaultCombiningVersion = "consolidation-v2"

    static func combiningVersion(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: DefaultsKey.combiningPromptVersion) ?? defaultCombiningVersion
    }

    static func load(_ version: String, root: URL) throws -> String {
        let url: URL
        if version.hasPrefix("consolidation-custom-") {
            guard UUID(uuidString: String(version.dropFirst("consolidation-custom-".count))) != nil else {
                throw FennecError("The saved combining prompt version is invalid. In Models, choose Edit its instructions…, then Restore default.")
            }
            url = root.appendingPathComponent("prompts").appendingPathComponent(version + ".md")
        } else {
            guard let bundled = Bundle.module.url(forResource: version, withExtension: "md") else {
                throw FennecError("The bundled prompt is missing.")
            }
            url = bundled
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    @discardableResult
    static func saveCombining(_ text: String, root: URL, defaults: UserDefaults = .standard) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FennecError("The combining prompt cannot be empty.") }
        let directory = root.appendingPathComponent("prompts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let version = "consolidation-custom-" + UUID().uuidString
        try text.write(to: directory.appendingPathComponent(version + ".md"), atomically: true, encoding: .utf8)
        defaults.set(version, forKey: DefaultsKey.combiningPromptVersion)
        return version
    }

    static func restoreCombining(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: DefaultsKey.combiningPromptVersion)
    }
}
