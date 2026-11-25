import AppKit
import SwiftUI
import Testing
@testable import Fennec

private func run(_ motion: inout RubyMotion, _ seconds: Double, state: RubyMotion.State, level: Double = -60, seated: Bool = false, still: Bool = false) {
    for _ in 0..<Int(seconds * 60) { motion.advance(1.0 / 60, state: state, level: level, seated: seated, still: still, blinks: true) }
}

@Test func rubyPosesFollowTheState() {
    var motion = RubyMotion()
    motion.nextFlick = .infinity
    run(&motion, 3, state: .waiting, seated: true)
    #expect(abs(motion.relax.x - 1) < 0.02)
    #expect(abs(motion.tilt.x) < 0.1 && abs(motion.lean.x) < 0.05)
    run(&motion, 3, state: .speaking, seated: true)
    #expect(abs(motion.relax.x) < 0.02)
    #expect(abs(motion.tilt.x - 8) < 1.5)
    #expect(abs(motion.earLeft.x - 5) < 0.5 && abs(motion.earRight.x + 8) < 0.5)
    #expect(abs(motion.lean.x - 1.2) < 0.1)
    #expect(motion.breath >= 0 && motion.breath <= 1)
    var bust = RubyMotion()
    run(&bust, 3, state: .speaking)
    #expect(bust.lean.x == 0 && bust.breath == 0)
}

@Test func rubyListensToTheLevelAndRelaxesAfterAPause() {
    var motion = RubyMotion()
    motion.nextFlick = .infinity
    run(&motion, 2, state: .listening)
    #expect(abs(motion.tilt.x) < 0.1)
    run(&motion, 2, state: .listening, level: -10)
    #expect(motion.tilt.x > 6)
    run(&motion, 0.5, state: .listening)
    #expect(motion.tilt.x > 5)
    run(&motion, 3, state: .listening)
    #expect(abs(motion.tilt.x) < 0.5 && abs(motion.earRight.x) < 0.5)
    var loud = RubyMotion(), quiet = RubyMotion()
    run(&loud, 3, state: .listening, level: -10, still: true)
    run(&quiet, 3, state: .listening, level: -32, still: true)
    #expect(loud.tilt.x == 8 && quiet.tilt.x > 0 && quiet.tilt.x < 4)
    for level in [Double.nan, .infinity, -.infinity] {
        var silent = RubyMotion()
        run(&silent, 1, state: .listening, level: level)
        #expect(silent.tilt.x.isFinite && abs(silent.tilt.x) < 0.1)
    }
}

@Test func rubyWithReduceMotionOnlyChangesPoseAndBlinks() {
    var motion = RubyMotion()
    run(&motion, 1, state: .speaking, seated: true)
    #expect(motion.tilt.velocity != 0)
    var blinked = false
    for _ in 0..<(12 * 60) {
        motion.advance(1.0 / 60, state: .waiting, level: -60, seated: true, still: true, blinks: true)
        #expect(motion.relax.x == 1 && motion.tilt.x == 0 && motion.lean.x == 0 && motion.earLeft.x == 0 && motion.earRight.x == 0)
        #expect(motion.relax.velocity == 0 && motion.tilt.velocity == 0 && motion.earLeft.velocity == 0)
        #expect(motion.breath == 0)
        blinked = blinked || motion.blink > 0.5
    }
    #expect(blinked)
    var frame = RubyMotion()
    for _ in 0..<(12 * 60) { frame.advance(1.0 / 60, state: .listening, level: -60, seated: true, still: true, blinks: false) }
    #expect(frame.blink == 0)
}

@Test func rubyBlinksOnceOrTwice() {
    var motion = RubyMotion()
    motion.blinkStart = 1
    #expect(motion.blinkAmount(1) == 0)
    #expect(motion.blinkAmount(1.05) > 0)
    #expect(motion.blinkAmount(1.1) == 1)
    #expect(motion.blinkAmount(1.3) == 0)
    #expect(motion.blinkStart == -1)
    motion.blinkStart = 1; motion.twice = true
    #expect(motion.blinkAmount(1.1) == 1)
    #expect(motion.blinkAmount(1.36) == 0)
    #expect(motion.blinkStart == 1.36)
    #expect(motion.blinkAmount(1.46) == 1)
}

@Test func rubyArtworkLoadsAndRejectsUnsupportedPaths() throws {
    for seated in [false, true] {
        let art = try RubyArtwork.load(seated: seated)
        #expect(Set(art.parts.keys) == Set(RubyArtwork.partNames))
        #expect(art.ears.count == 2 && art.eyes.count == 2)
        // The ear cuts are clipped to the skull, and only they are strokes.
        #expect(art.parts["ear-cuts"]?.allSatisfy { $0.clip != nil && $0.lineWidth == 9 } == true)
        #expect(art.parts["head"]?.allSatisfy { $0.clip == nil && $0.lineWidth == nil } == true)
        #expect(art.box.height > 1000)
    }
    #expect(try RubyArtwork.path("M0 0 C1 1 2 2 3 3 L4 -4.5 Z").boundingRect == CGRect(x: 0, y: -4.5, width: 4, height: 7.5))
    for data in ["M0 0 Q1 1 2 2", "M0 0 c1 1 2 2 3 3", "M0 0 C1 1 2", "L1 1", "M0 0 Z 4", "M0 0 C", "M0 0 @ L1 1Z", "M0 0 L1e999 1"] {
        #expect(throws: (any Error).self) { try RubyArtwork.path(data) }
    }
    #expect(throws: (any Error).self) { try RubyArtwork.parse(##"<g id="head"><path d="M0 0 L1 1Z" fill="#FFFFFF" transform="rotate(4)"/></g>"##) }
    #expect(RubyArtwork.color("#E9B8AD") != nil && RubyArtwork.color("pink") == nil)
}

@Test @MainActor func rubyDrawsEveryArtworkAndState() throws {
    var rendered: [Data] = []
    for seated in [false, true] {
        for state in RubyMotion.State.allCases {
            let host = NSHostingView(rootView: RubyPortrait(seated: seated, state: state, level: -12, animate: false).frame(width: 208, height: 208))
            host.frame.size = CGSize(width: 208, height: 208)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            var visible = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { visible += 1 }
            }
            #expect(visible > 300)
            rendered.append(try #require(bitmap.representation(using: .png, properties: [:])))
        }
    }
    // Each state is its own pose.
    #expect(Set(rendered).count == rendered.count)
}
