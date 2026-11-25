import AppKit
import SwiftUI
import Testing
@testable import Fennec

/// WCAG contrast of `foreground` (composited over `background`) against `background`.
private func contrast(_ foreground: NSColor, on background: NSColor) -> Double {
    func luminance(_ c: [Double]) -> Double {
        let l = c.map { $0 <= 0.039_28 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }
    let fg = foreground.usingColorSpace(.sRGB)!, bg = background.usingColorSpace(.sRGB)!
    let back = [bg.redComponent, bg.greenComponent, bg.blueComponent].map(Double.init), a = Double(fg.alphaComponent)
    let front = zip([fg.redComponent, fg.greenComponent, fg.blueComponent].map(Double.init), back).map { $0 * a + $1 * (1 - a) }
    let (x, y) = (luminance(front), luminance(back))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}
private func resolved(_ color: NSColor, _ name: NSAppearance.Name) -> NSColor {
    var result = color
    NSAppearance(named: name)!.performAsCurrentDrawingAppearance { result = color.usingColorSpace(.sRGB)! }
    return result
}
// AppKit can't build the Increase Contrast appearances (only the system setting gives them), so those are checked through `rgba`.
private let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

@Test func secondaryLabelFollowsTheAppearance() {
    #expect(appearances.map { (resolved(Palette.secondaryLabel.nsColor, $0).alphaComponent * 100).rounded() } == [65, 70])
    #expect(appearances.map { resolved(Palette.secondaryLabel.nsColor, $0).redComponent } == [0, 1])
    #expect([false, true].map { Palette.secondaryLabel.rgba(dark: $0, increased: true) } == [0x000000D9, 0xFFFFFFD9])
    #expect([false, true].map { Palette.accent.rgba(dark: $0, increased: true) } == [0x7A4519FF, 0xF0BC86FF])
}

@Test func swiftUIResolvesTokensFromTheEnvironment() {
    var environment = EnvironmentValues()
    environment.colorScheme = .dark
    #expect(Palette.accent.resolve(in: environment) == Palette.accent.color(dark: true))
    environment.increasedContrast = true
    #expect(Palette.secondaryLabel.resolve(in: environment) == Palette.secondaryLabel.color(dark: true, increased: true))
    environment.colorScheme = .light
    #expect(Palette.onAccent.resolve(in: environment) == Palette.onAccent.color(dark: false, increased: true))
}

@Test func textTokensPassContrastOnTheWindowAndTextBackgrounds() {
    for name in appearances {
        for background in [NSColor.windowBackgroundColor, .textBackgroundColor, .controlBackgroundColor] {
            let surface = resolved(background, name)
            for token in [Palette.secondaryLabel, .accent, .danger, .warning] {
                #expect(contrast(resolved(token.nsColor, name), on: surface) >= 4.5, "\(token) on \(background) in \(name.rawValue)")
            }
        }
        let accent = resolved(Palette.accent.nsColor, name)
        #expect(contrast(resolved(Palette.onAccent.nsColor, name), on: accent) >= 4.5, "onAccent in \(name.rawValue)")
        #expect(contrast(resolved(NSColor.labelColor, name), on: resolved(Palette.accentSoft.nsColor, name)) >= 4.5, "label on accentSoft in \(name.rawValue)")
    }
}

@Test func textSizesFollowTheGuide() {
    #expect(["S", "M", "L", "XL", "?"].map(TextSize.suggestion) == [18, 22, 26, 32, 22])
    #expect(["S", "M", "L", "XL", "?"].map(TextSize.choice) == [15, 17, 20, 24, 17])
}
