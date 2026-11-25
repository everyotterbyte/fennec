import AppKit
import FennecKit
import SwiftUI

// MARK: Wizard

/// Setup's and the wizards' frame: step bar, title, an optional aside, Back bottom left and one default button bottom right.
/// Return presses the default button and ⌘[ goes back wherever the focus is; the heading takes VoiceOver's focus on each step.
struct WizardWindow<Content: View>: View {
    let steps: [String]
    let current: Int
    let title: String
    /// The one line some steps keep under the title (Key, Done).
    var subtitle: String?
    var aside: String?
    /// Back, or Cancel on Esc on a first step.
    var back: String? = "Back"
    /// Back's key with ⌘: "[" except where the step names another (Take a break ⌘B).
    var backKey: Character = "["
    var backDisabled = false
    var onBack: () -> Void = {}
    let primary: String
    var primaryDisabled = false
    /// The voice test's That's enough is a secondary button on ⌘↩, with the done glyph once earned; the content keeps Return.
    var primaryStyle = FennecButtonStyle.Kind.primary
    var primaryShortcut = KeyboardShortcut.defaultAction
    var primaryGlyph: Glyph.Kind?
    /// A second button before the default one (Tune's That's enough while Try again is the default).
    var extra: AnyView?
    /// Ruby behind the content as a watermark, as on Key, the introductions and Done.
    var ruby = false
    let onPrimary: () -> Void
    @ViewBuilder var content: Content
    @AccessibilityFocusState private var headingFocused: Bool
    @State private var height: CGFloat = 660
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                if !steps.isEmpty { stepBar }
                HStack(alignment: .firstTextBaseline, spacing: Spacing.l) {
                    Text(title).font(.windowTitle).accessibilityAddTraits(.isHeader).accessibilityFocused($headingFocused)
                    Spacer()
                    if let aside { Text(aside).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).monospacedDigit() }
                }
                if let subtitle { Text(subtitle).font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel).frame(maxWidth: 640, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.top, -12) }
            }.padding(.horizontal, Spacing.xxl).padding(.top, Spacing.s).padding(.bottom, Spacing.l)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.horizontal, Spacing.xxl).padding(.bottom, Spacing.xl)
                // Seated Ruby, ears up, still and faded like a watermark, sitting on the buttons' rule at three quarters of the window's height.
                .background {
                    if ruby {
                        RubyPortrait(seated: true, state: .listening, animate: false)
                            .frame(width: height * 0.75, height: height * 0.75).opacity(0.15)
                            // Shifted right so the right paw is 90 pt from the window's edge (the paw ends 0.378 of
                            // Ruby's width in from the right of its frame); the right ear runs past the edge.
                            .offset(x: height * 0.75 * 0.378 - 90)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).accessibilityHidden(true)
                    }
                }
            Divider()
            HStack(spacing: Spacing.l) {
                if back == "Cancel" { Button(action: onBack) { KeyLabel(title: "Cancel", key: "Esc") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction) }
                else if let back { Button(action: onBack) { KeyLabel(title: back, key: "⌘\(backKey.uppercased())") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(KeyEquivalent(backKey), modifiers: .command).disabled(backDisabled) }
                Spacer()
                if let extra { extra }
                Button(action: onPrimary) {
                    HStack(spacing: Spacing.s) {
                        if let primaryGlyph { Glyph(kind: primaryGlyph) }
                        KeyLabel(title: primary, key: primaryShortcut == .defaultAction ? "↩" : "⌘↩")
                    }
                }.buttonStyle(FennecButtonStyle(primaryStyle)).keyboardShortcut(primaryShortcut).disabled(primaryDisabled)
            }.controlSize(.large).padding(.vertical, Spacing.l).padding(.horizontal, Spacing.xxl)
        }
        .onAppear { headingFocused = true }
        .onChange(of: title) { headingFocused = true }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
    private var stepBar: some View {
        HStack(spacing: Spacing.m) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 { Capsule().fill(index <= current ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color(nsColor: .tertiaryLabelColor))).frame(width: 32, height: 2) }
                HStack(spacing: Spacing.s) {
                    ZStack {
                        if index < current { Circle().fill(Palette.accent); Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.onAccent) }
                        else {
                            Circle().strokeBorder(index == current ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Palette.secondaryLabel), lineWidth: index == current ? 1.5 : 1)
                            Text("\(index + 1)").font(.system(size: 13, weight: .semibold)).foregroundStyle(index == current ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Palette.secondaryLabel))
                        }
                    }.frame(width: 24, height: 24)
                    Text(step).font(.system(size: 15, weight: index == current ? .semibold : .regular)).foregroundStyle(index > current ? AnyShapeStyle(Palette.secondaryLabel) : AnyShapeStyle(.primary))
                }
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel("Step \(min(current, steps.count - 1) + 1) of \(steps.count): \(steps[min(current, steps.count - 1)])")
    }
}

// MARK: Shared with Tune and Record training speech

/// A numbered point on a wizard's introduction.
struct WizardPoint: View {
    let number: Int
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: Spacing.l) {
            Text("\(number)").font(.system(size: 15, weight: .semibold)).frame(width: 28, height: 28).background(Palette.accentSoft, in: .circle).accessibilityHidden(true)
            Text(text).font(.system(size: 17, weight: .semibold)).padding(.top, 2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The introductions' microphone pop-up, with what stops a take under it.
struct MicrophoneRow: View {
    let allowed: Bool
    let message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) { Text("Microphone").font(.system(size: 15)); MicrophonePicker() }
            Group {
                if !allowed { StatusLine(kind: .warning, text: "Fennec can’t use the microphone yet.") }
                if !message.isEmpty { StatusLine(kind: .warning, text: message) }
            }.padding(.top, Spacing.m)
        }
    }
}

/// The recording screens' left column: the phrase card, Ruby and the waveform, the take's state, the buttons and what
/// goes under them, and the microphone at the bottom.
struct RecordingColumn<Status: View, Below: View>: View {
    @ObservedObject var voiceTest: VoiceTest
    let card: PhraseCard
    @ViewBuilder var state: Status
    @ViewBuilder var below: Below
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            card
            HStack(spacing: Spacing.m) {
                RubyPortrait(seated: true, state: voiceTest.take == .recording ? .listening : .waiting, level: voiceTest.levels.last ?? -60).frame(width: 72, height: 72).accessibilityHidden(true)
                Waveform(levels: voiceTest.levels).frame(height: 56).opacity(voiceTest.take == .idle ? 0.45 : 1).accessibilityHidden(true)
            }.frame(height: 72).padding(.top, Spacing.l)
            state.frame(minHeight: 36, alignment: .leading).padding(.top, Spacing.xs)
            below
            Spacer(minLength: Spacing.m)
            MicrophonePicker()
        }.frame(maxWidth: .infinity)
    }
}

/// The microphone pop-up, its devices refreshed when Fennec becomes active again.
struct MicrophonePicker: View {
    @AppStorage(DefaultsKey.microphoneUID) private var microphone = ""
    @State private var devices: [Microphone] = []
    var body: some View {
        Picker("Microphone", selection: $microphone) {
            Text("System input").tag("")
            ForEach(devices, id: \.uid) { Text($0.name).tag($0.uid) }
            if !microphone.isEmpty, !devices.contains(where: { $0.uid == microphone }) { Text("Selected microphone disconnected").tag(microphone) }
        }
        .labelsHidden().fixedSize()
        .onAppear { devices = InputDevice.devices().map(\.1) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in devices = InputDevice.devices().map(\.1) }
    }
}
