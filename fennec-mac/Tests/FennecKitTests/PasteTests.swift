import AppKit
import ApplicationServices
import Testing
@testable import Fennec

// Opt in: opens a disposable native app and briefly uses focus and the clipboard.
@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_PASTE_QA"] == "1"))
@MainActor func nativePasteRestoresOriginalFieldSelectionAndClipboard() async throws {
    try #require(AXIsProcessTrusted(), "Run from an Accessibility-authorized host; this test never requests access.")
    let board = NSPasteboard.general
    let previous = (board.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
        return copy
    }
    let originalApp = NSWorkspace.shared.frontmostApplication
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-paste-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("main.swift")
    try """
    import AppKit
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let menu = NSMenu(), edit = NSMenuItem()
    edit.submenu = NSMenu(title: "Edit")
    edit.submenu!.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    menu.addItem(edit); app.mainMenu = menu
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 500, height: 250), styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Fennec disposable paste test"
    let field = NSTextView(frame: NSRect(x: 0, y: 120, width: 500, height: 100))
    field.string = "🦊 old text"
    let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 100))
    other.string = "Keep this field unchanged."
    window.contentView!.addSubview(field); window.contentView!.addSubview(other)
    DispatchQueue.main.async {
        window.makeKeyAndOrderFront(nil); window.makeFirstResponder(field); app.activate()
    }
    app.run()
    """.write(to: source, atomically: true, encoding: .utf8)
    let compiler = Process(); compiler.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
    let bundle = root.appendingPathComponent("PasteFixture.app")
    let macOS = bundle.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    let plist: [String: Any] = ["CFBundleIdentifier": "app.fennec.paste-qa", "CFBundleExecutable": "PasteFixture", "CFBundlePackageType": "APPL"]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: bundle.appendingPathComponent("Contents/Info.plist"))
    let executable = macOS.appendingPathComponent("PasteFixture")
    compiler.arguments = [source.path, "-o", executable.path]
    try compiler.run(); compiler.waitUntilExit()
    try #require(compiler.terminationStatus == 0)
    let fixture = try await NSWorkspace.shared.openApplication(at: bundle, configuration: NSWorkspace.OpenConfiguration())
    defer {
        fixture.forceTerminate()
        board.clearContents()
        if !previous.isEmpty { board.writeObjects(previous) }
        originalApp?.activate()
    }
    var target = await PasteTarget.capture()
    for _ in 0..<200 {
        target = await PasteTarget.capture()
        if target.app?.processIdentifier == fixture.processIdentifier, target.element != nil { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(target.app?.processIdentifier == fixture.processIdentifier)
    let field = try #require(target.element)
    func attribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef {
        var value: CFTypeRef?
        #expect(AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success)
        return try #require(value)
    }
    let parent = try attribute(field, kAXParentAttribute) as! AXUIElement
    let children = try attribute(parent, kAXChildrenAttribute) as! [AXUIElement]
    let other = try #require(children.first { !CFEqual($0, field) })
    let custom = NSPasteboard.PasteboardType("app.fennec.paste-qa")
    for range in [NSRange(location: 3, length: 0), NSRange(location: 3, length: 4)] {
        try #require(AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, "🦊 old text" as CFString) == .success)
        var selection = CFRange(location: range.location, length: range.length)
        try #require(AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success)
        try #require(AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &selection)!) == .success)
        let destination = await PasteTarget.capture()
        try #require(destination.element != nil && destination.selectedRange != nil)
        // The caret and focused field both change while review is open.
        var end = CFRange(location: 11, length: 0)
        AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &end)!)
        try #require(AXUIElementSetAttributeValue(other, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success)
        board.clearContents(); board.setString("Clipboard before dictation", forType: .string)
        board.setData(Data([1, 2, 3]), forType: custom)
        originalApp?.activate()
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await destination.deliver("Approved"))
        let actual = try attribute(field, kAXValueAttribute) as? String
        let expected = ("🦊 old text" as NSString).replacingCharacters(in: range, with: "Approved")
        #expect(actual == expected)
        #expect(try attribute(other, kAXValueAttribute) as? String == "Keep this field unchanged.")
        #expect(board.string(forType: .string) == "Clipboard before dictation")
        #expect(board.data(forType: custom) == Data([1, 2, 3]))
    }
    fixture.forceTerminate()
    for _ in 0..<100 {
        if fixture.isTerminated { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(try await target.deliver("Retained when the app quits") == false)
    #expect(board.string(forType: .string) == "Retained when the app quits")
}
