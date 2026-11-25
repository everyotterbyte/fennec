import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import Combine
import FennecKit

@MainActor
final class GlobalShortcut {
    static weak var current: GlobalShortcut?
    static var label: String { UserDefaults.standard.string(forKey: DefaultsKey.shortcutLabel) ?? "⌃R" }
    static var key: String { UserDefaults.standard.string(forKey: DefaultsKey.shortcutCharacter) ?? "r" }
    static var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: UInt(UserDefaults.standard.object(forKey: DefaultsKey.shortcutFlags) as? Int ?? Int(NSEvent.ModifierFlags.control.rawValue))) }
    private var nextID: UInt32 = 1
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) throws {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, pointer in
            guard let pointer else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { Unmanaged<GlobalShortcut>.fromOpaque(pointer).takeUnretainedValue().action() }
            return noErr
        }, 1, &type, pointer, &handler)
        guard status == noErr else { throw FennecError("Could not install the keyboard shortcut handler.") }
        do { try register(keyCode: UInt32(UserDefaults.standard.object(forKey: DefaultsKey.shortcutCode) as? Int ?? kVK_ANSI_R), flags: Self.flags) }
        catch { if let handler { RemoveEventHandler(handler) }; self.handler = nil; throw error }
        Self.current = self
    }
    func suspend() { if let hotkey { UnregisterEventHotKey(hotkey); self.hotkey = nil } }
    func resume() throws {
        if hotkey == nil { try register(keyCode: UInt32(UserDefaults.standard.object(forKey: DefaultsKey.shortcutCode) as? Int ?? kVK_ANSI_R), flags: Self.flags) }
    }
    private func register(keyCode: UInt32, flags: NSEvent.ModifierFlags) throws {
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        guard carbon & UInt32(controlKey | cmdKey | optionKey) != 0 else { throw FennecError("Include Control, Option or Command in the shortcut.") }
        nextID += 1
        var replacement: EventHotKeyRef?
        guard RegisterEventHotKey(keyCode, carbon, EventHotKeyID(signature: 0x464E4543, id: nextID), GetApplicationEventTarget(), 0, &replacement) == noErr else { throw FennecError("That shortcut is already in use. Choose another; the previous shortcut is kept.") }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = replacement
    }
    func update(_ event: NSEvent) throws {
        let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
        let key = event.charactersIgnoringModifiers ?? ""
        guard !key.isEmpty, ![36, 48, 53, 51, 117].contains(Int(event.keyCode)) else { throw FennecError("Choose a letter or function key with Control, Option or Command.") }
        if UInt32(event.keyCode) == UInt32(UserDefaults.standard.object(forKey: DefaultsKey.shortcutCode) as? Int ?? kVK_ANSI_R), flags == Self.flags { try resume(); return }
        try register(keyCode: UInt32(event.keyCode), flags: flags)
        let label = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key.uppercased()
        UserDefaults.standard.set(Int(event.keyCode), forKey: DefaultsKey.shortcutCode); UserDefaults.standard.set(Int(flags.rawValue), forKey: DefaultsKey.shortcutFlags)
        UserDefaults.standard.set(key, forKey: DefaultsKey.shortcutCharacter); UserDefaults.standard.set(label, forKey: DefaultsKey.shortcutLabel)
        NotificationCenter.default.post(name: .shortcutChanged, object: nil)
    }

    isolated deinit {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@MainActor
struct PasteTarget {
    let app: NSRunningApplication?
    let element: AXUIElement?
    let screenFrame: CGRect?
    var window: AXUIElement?
    var selectedRange: AXValue?
    var name: String { app?.localizedName ?? "Clipboard" }
    var bundleID: String { app?.bundleIdentifier ?? "" }

    /// The clipboard; a test run has its own, so a scenario never replaces the user's.
    static var clipboard: NSPasteboard {
        #if DEBUG
        if TestMode.home != nil { return NSPasteboard(name: .init("app.fennec.dictation.debug")) }
        #endif
        return .general
    }

    static func capture() async -> PasteTarget {
        #if DEBUG
        // A test run never pastes into another app: the text is only copied.
        if TestMode.home != nil { return PasteTarget(app: nil, element: nil, screenFrame: nil) }
        #endif
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return PasteTarget(app: nil, element: nil, screenFrame: nil)
        }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        // Chromium exposes web accessibility after an assistive client asks
        // for the application role; focused-element queries alone do not.
        _ = attribute(application, kAXRoleAttribute)
        var element: AXUIElement?
        for attempt in 0...20 {
            guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { break }
            element = attribute(application, kAXFocusedUIElementAttribute).flatMap { value -> AXUIElement? in
                CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
            }
            if element != nil || !AXIsProcessTrusted() { break }
            if attempt < 20 { try? await Task.sleep(for: .milliseconds(25)) }
        }
        let window = attribute(application, kAXFocusedWindowAttribute).flatMap { value -> AXUIElement? in
            CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
        }
        let selectedRange = element.flatMap { attribute($0, kAXSelectedTextRangeAttribute) }.flatMap { value -> AXValue? in
            CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .cfRange ? (value as! AXValue) : nil
        }
        var screenFrame: CGRect?
        if let window {
            if let point = attribute(window, kAXPositionAttribute), CFGetTypeID(point) == AXValueGetTypeID() {
                var position = CGPoint.zero
                AXValueGetValue(point as! AXValue, .cgPoint, &position)
                // Accessibility uses a top-left origin; AppKit uses bottom-left.
                let top = NSScreen.screens.first?.frame.maxY ?? 0
                let appKitPoint = CGPoint(x: position.x, y: top - position.y)
                screenFrame = NSScreen.screens.first { $0.frame.contains(appKitPoint) }?.visibleFrame
            }
        }
        return PasteTarget(app: app, element: element, screenFrame: screenFrame, window: window, selectedRange: selectedRange)
    }

    func restoreFocus() { app?.activate() }

    // Returns false when the safe result is to leave the text on the clipboard.
    func deliver(_ text: String) async throws -> Bool {
        let board = Self.clipboard
        let previous = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        board.clearContents()
        guard board.setString(text, forType: .string) else { throw FennecError("Could not copy the corrected text. It is saved in Dictations.") }
        let copiedCount = board.changeCount
        guard AXIsProcessTrusted(), let app, !app.isTerminated, let element else { return false }
        guard Self.isTextInput(element), app.activate() else { return false }
        let system = AXUIElementCreateSystemWide()
        var restoredFocus = false
        var ready = false
        // Activation and the panel releasing keyboard focus are asynchronous.
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(25))
            guard !app.isTerminated, board.changeCount == copiedCount else { return false }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                if restoredFocus { return false }
                continue
            }
            if !restoredFocus {
                if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
                AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                restoredFocus = true
            }
            if let focused = Self.attribute(system, kAXFocusedUIElementAttribute), CFEqual(focused, element) {
                ready = true; break
            }
        }
        guard ready, Self.isTextInput(element) else { return false }
        if let selectedRange {
            // Preserve the original insertion point (or selection), even if the
            // app moved its caret while Fennec was reviewing the dictation.
            AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, selectedRange)
            // Browser accessibility setters can succeed before the renderer
            // publishes its updated selection. Wait for confirmation before ⌘V.
            var restoredSelection = false
            for _ in 0..<20 {
                guard board.changeCount == copiedCount,
                      let focused = Self.attribute(system, kAXFocusedUIElementAttribute), CFEqual(focused, element) else { return false }
                if let current = Self.attribute(element, kAXSelectedTextRangeAttribute), CFEqual(current, selectedRange) {
                    restoredSelection = true; break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            guard restoredSelection else { return false }
        }
        guard board.changeCount == copiedCount,
              let focused = Self.attribute(system, kAXFocusedUIElementAttribute), CFEqual(focused, element),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else { return false }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(500))
        // Never replace something the user copied while the paste was in flight.
        if board.changeCount == copiedCount {
            board.clearContents()
            if !previous.isEmpty { board.writeObjects(previous) }
        }
        return true
    }

    private static func isTextInput(_ element: AXUIElement) -> Bool {
        guard let role = attribute(element, kAXRoleAttribute) as? String else { return false }
        guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return false }
        return (attribute(element, kAXEnabledAttribute) as? Bool) != false
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}

extension Notification.Name { static let shortcutChanged = Notification.Name("FennecShortcutChanged") }

/// Accessibility (pasting) permission, refreshed whenever Fennec becomes active again.
@MainActor final class AccessibilityStatus: ObservableObject {
    @Published private(set) var trusted = AXIsProcessTrusted()
    private var observation: AnyCancellable?
    init() {
        observation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    func refresh() { trusted = AXIsProcessTrusted() }
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
}
/// Microphone permission, refreshed whenever Fennec becomes active again.
@MainActor final class MicrophoneStatus: ObservableObject {
    @Published private(set) var access = Recorder.access
    private var observation: AnyCancellable?
    init() {
        observation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    var allowed: Bool { access == .authorized }
    func refresh() { access = Recorder.access }
    /// Asks for the microphone, or opens its privacy settings once refused; true when it is allowed.
    func ask() -> Bool {
        switch access {
        case .authorized: return true
        case .notDetermined: Task { _ = await AVCaptureDevice.requestAccess(for: .audio); refresh() }
        default: Need.microphone.open()
        }
        return false
    }
}
