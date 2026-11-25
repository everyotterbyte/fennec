import AppKit
import ApplicationServices
import Testing
@testable import Fennec

// Opt in: launches installed Chrome with a disposable profile and local page.
@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_CHROME_PASTE_QA"] == "1"))
@MainActor func chromePasteRestoresCursorSelectionAndClipboard() async throws {
    try #require(AXIsProcessTrusted(), "Run from an Accessibility-authorized host; this test never requests access.")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-chrome-paste-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let page = root.appendingPathComponent("paste.html")
    try """
    <!doctype html><meta charset="utf-8"><title>Fennec disposable Chrome paste test</title>
    <style>body { font: 20px system-ui; padding: 24px } input, textarea, [contenteditable] { display: block; margin: 12px; padding: 8px; width: 500px; border: 1px solid } [contenteditable] { white-space: pre-wrap }</style>
    <h1>Fennec disposable Chrome paste test</h1>
    <input aria-label="Fennec QA input insert" value="🦊 old text" autofocus>
    <input aria-label="Fennec QA input replace" value="🦊 old text">
    <textarea aria-label="Fennec QA textarea insert">🦊 old text</textarea>
    <textarea aria-label="Fennec QA textarea replace">🦊 old text</textarea>
    <div role="textbox" aria-label="Fennec QA rich insert" contenteditable="true"><span>🦊 </span><b>old</b> text</div>
    <div role="textbox" aria-label="Fennec QA rich replace" contenteditable="true"><span>🦊 </span><b>old</b> text</div>
    <textarea aria-label="Fennec QA unchanged">Keep this field unchanged.</textarea>
    """.write(to: page, atomically: true, encoding: .utf8)
    let chromeURL = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome"), "Install Google Chrome for this optional check.")
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.arguments = ["--user-data-dir=\(root.appendingPathComponent("profile").path)", "--no-first-run", "--no-default-browser-check", "--new-window", page.absoluteString]
    let originalApp = NSWorkspace.shared.frontmostApplication
    let existingChromePIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").map(\.processIdentifier))
    let chrome = try await NSWorkspace.shared.openApplication(at: chromeURL, configuration: configuration)
    try #require(!existingChromePIDs.contains(chrome.processIdentifier), "Chrome must use a separate test process.")
    let board = NSPasteboard.general
    let previous = (board.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
        return copy
    }
    defer {
        chrome.forceTerminate()
        board.clearContents()
        if !previous.isEmpty { board.writeObjects(previous) }
        originalApp?.activate()
    }
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
    let application = AXUIElementCreateApplication(chrome.processIdentifier)
    // Check first-use capture before walking Chrome's web accessibility tree.
    for _ in 0..<100 {
        let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if windows.contains(where: { (attribute($0, kAXTitleAttribute) as? String)?.hasPrefix("Fennec disposable Chrome paste test") == true }) { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    try await Task.sleep(for: .milliseconds(500))
    let initial = await PasteTarget.capture()
    try #require(initial.app?.processIdentifier == chrome.processIdentifier)
    let initialField = try #require(initial.element)
    try #require(attribute(initialField, kAXTitleAttribute) as? String == "Fennec QA input insert")
    func fields(_ element: AXUIElement, depth: Int = 0) -> [String: AXUIElement] {
        guard depth < 30 else { return [:] }
        let role = attribute(element, kAXRoleAttribute) as? String
        let title = (attribute(element, kAXTitleAttribute) as? String) ?? ""
        let description = (attribute(element, kAXDescriptionAttribute) as? String) ?? ""
        let label = title.hasPrefix("Fennec QA ") ? title : description
        var result: [String: AXUIElement] = [:]
        if label.hasPrefix("Fennec QA "), let role, [kAXTextFieldRole, kAXTextAreaRole].contains(role) { result[label] = element }
        let children = attribute(element, depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute) as? [AXUIElement] ?? []
        for child in children {
            result.merge(fields(child, depth: depth + 1)) { first, _ in first }
        }
        return result
    }
    var inputs: [String: AXUIElement] = [:]
    for _ in 0..<100 {
        inputs = fields(application)
        if inputs.count == 7 { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    try #require(inputs.count == 7, "Expected all seven disposable Chrome fields, found \(inputs.keys.sorted()).")
    let other = try #require(inputs["Fennec QA unchanged"])
    let custom = NSPasteboard.PasteboardType("app.fennec.chrome-paste-qa")
    for kind in ["input", "textarea", "rich"] {
        for operation in ["insert", "replace"] {
            let label = "Fennec QA \(kind) \(operation)"
            let field = try #require(inputs[label])
            var selection = CFRange(location: 3, length: operation == "insert" ? 0 : 4)
            try #require(AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success)
            try #require(AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &selection)!) == .success)
            let expectedSelection = AXValueCreate(.cfRange, &selection)!
            var target = await PasteTarget.capture()
            for _ in 0..<100 {
                target = await PasteTarget.capture()
                if target.element.map({ CFEqual($0, field) }) == true,
                   target.selectedRange.map({ CFEqual($0, expectedSelection) }) == true { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(target.app?.processIdentifier == chrome.processIdentifier)
            try #require(target.element.map { CFEqual($0, field) } == true)
            try #require(target.selectedRange.map { CFEqual($0, expectedSelection) } == true)
            var end = CFRange(location: 11, length: 0)
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &end)!)
            try #require(AXUIElementSetAttributeValue(other, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success)
            board.clearContents(); board.setString("Clipboard before Chrome dictation", forType: .string)
            board.setData(Data([1, 2, 3]), forType: custom)
            originalApp?.activate()
            try await Task.sleep(for: .milliseconds(100))
            try #require(try await target.deliver("Approved"), "Direct paste failed for \(label).")
            let actual = attribute(field, kAXValueAttribute) as? String
            let expected = ("🦊 old text" as NSString).replacingCharacters(in: NSRange(location: selection.location, length: selection.length), with: "Approved")
            #expect(actual == expected, "Wrong paste result for \(label).")
            #expect(attribute(other, kAXValueAttribute) as? String == "Keep this field unchanged.")
            #expect(board.string(forType: .string) == "Clipboard before Chrome dictation")
            #expect(board.data(forType: custom) == Data([1, 2, 3]))
        }
    }
}
