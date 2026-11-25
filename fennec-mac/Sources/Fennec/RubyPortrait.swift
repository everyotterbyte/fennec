import FennecKit
import SwiftUI

// Ruby v3 (style guide › Mascot): the vector parts in Resources/Ruby, drawn natively and animated as the
// web design system's RubyPortrait does, with the same springs, timings and amplitudes.

/// Ruby, decorative and hidden from VoiceOver. Listening follows `level` (dBFS, as the recorder reports it).
/// `animate: false` draws a still frame in the pose, as the gallery does.
struct RubyPortrait: View {
    var seated = false
    var state = RubyMotion.State.listening
    var level = -60.0
    var animate = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stillRuby) private var still
    @State private var clock = Clock()
    @State private var visible = true

    var body: some View {
        // The canvas is larger than the view, so ears turned past the frame aren't clipped (the web draws with overflow visible).
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animate || !visible || still)) { timeline in
                let motion = clock.advance(to: timeline.date, state: state, level: level, seated: seated, still: reduceMotion || !animate, blinks: animate)
                Canvas { context, size in
                    context.translateBy(x: (size.width - proxy.size.width) / 2, y: (size.height - proxy.size.height) / 2)
                    (seated ? RubyArtwork.seated : RubyArtwork.bust)?.draw(in: &context, size: proxy.size, motion: motion, seated: seated)
                }
                .frame(width: proxy.size.width * 2, height: proxy.size.height * 2)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
        }
        .background(WindowVisibility(visible: $visible))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Whether the view's window is on screen, so a closed or covered panel stops redrawing Ruby.
    private struct WindowVisibility: NSViewRepresentable {
        @Binding var visible: Bool
        func makeNSView(context: Context) -> Probe { Probe { visible = $0 } }
        func updateNSView(_ view: Probe, context: Context) {}
        final class Probe: NSView {
            let changed: (Bool) -> Void
            private var observer: NSObjectProtocol?
            init(_ changed: @escaping (Bool) -> Void) { self.changed = changed; super.init(frame: .zero) }
            required init?(coder: NSCoder) { nil }
            override func viewDidMoveToWindow() {
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = window.map { window in
                    NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in self?.report() }
                }
                report()
            }
            private func report() { changed(window?.occlusionState.contains(.visible) ?? false) }
        }
    }

    @MainActor final class Clock {
        var motion = RubyMotion(), last: Date?
        func advance(to date: Date, state: RubyMotion.State, level: Double, seated: Bool, still: Bool, blinks: Bool) -> RubyMotion {
            let delta = last.map { min(0.05, max(0, date.timeIntervalSince($0))) } ?? 0
            last = date
            motion.advance(delta, state: state, level: level, seated: seated, still: still, blinks: blinks)
            return motion
        }
    }
}

/// Speech turns a listening Ruby towards the speaking pose by how loud it is; a pause relaxes it after 0.9 s.
struct RubyMotion {
    enum State: CaseIterable { case listening, speaking, waiting }
    struct Spring {
        var x = 0.0, velocity = 0.0
        let stiffness: Double, damping: Double
        mutating func step(_ target: Double, _ dt: Double, still: Bool) {
            if still { x = target; velocity = 0; return }
            for _ in 0..<4 {
                velocity += (stiffness * (target - x) - 2 * damping * sqrt(stiffness) * velocity) * dt / 4
                x += velocity * dt / 4
            }
        }
    }
    // The ears are quick and springy, the head slower, the relaxing ears and the body calm.
    var tilt = Spring(stiffness: 26, damping: 0.5), lean = Spring(stiffness: 12, damping: 0.8)
    var earLeft = Spring(stiffness: 70, damping: 0.35), earRight = Spring(stiffness: 70, damping: 0.35)
    var relax = Spring(stiffness: 34, damping: 0.62)
    var time = 0.0, lastVoice = -10.0, heard = 0.0
    var blinkStart = -1.0, nextBlink = 0.8 + Double.random(in: 0..<2), twice = false, nextFlick = 3 + Double.random(in: 0..<5)
    var breath = 0.0, blink = 0.0

    /// `still` (Reduce Motion, or a still frame) sets the pose without moving; `blinks` is off only for still frames.
    mutating func advance(_ delta: Double, state: State, level: Double, seated: Bool, still: Bool, blinks: Bool) {
        time += delta
        let input = level.isFinite && level > -40 ? max(0.15, min(1, (level + 40) / 30)) : 0
        if input > 0 { lastVoice = time; heard = input }
        let pose = state == .speaking ? 1 : state == .listening && time - lastVoice < 0.9 ? heard : 0
        tilt.step(pose * (8 + (still ? 0 : sin(time * 3.1) * 1.2)), delta, still: still)
        earLeft.step(pose * 5, delta, still: still)
        earRight.step(pose * -8, delta, still: still)
        lean.step(seated ? pose * 1.2 : 0, delta, still: still)
        relax.step(state == .waiting ? 1 : 0, delta, still: still)
        if blinks && blinkStart < 0 && time > nextBlink {
            blinkStart = time; twice = Double.random(in: 0..<1) < 0.18; nextBlink = time + 2.4 + Double.random(in: 0..<4.2)
        }
        if !still && time > nextFlick {
            let impulse = Bool.random() ? -60.0 : 60
            if Bool.random() { earLeft.velocity += impulse } else { earRight.velocity += impulse }
            nextFlick = time + 3 + Double.random(in: 0..<6)
        }
        // The seated Ruby breathes: the whole figure rises a hair from the ground, the head a little more.
        breath = seated && !still ? 0.5 - 0.5 * cos(time * 1.35) : 0
        blink = blinks ? blinkAmount(time) : 0
    }

    mutating func blinkAmount(_ time: Double) -> Double {
        guard blinkStart >= 0 else { return 0 }
        let elapsed = time - blinkStart
        if elapsed < 0 { return 0 }
        if elapsed < 0.075 { return pow(elapsed / 0.075, 2) }
        if elapsed < 0.115 { return 1 }
        if elapsed < 0.265 {
            let k = 1 - (elapsed - 0.115) / 0.15
            return k * k * (3 - 2 * k)
        }
        if twice && elapsed < 0.355 { return 0 }
        if twice { twice = false; blinkStart = time; return 0 }
        blinkStart = -1
        return 0
    }
}

/// One artwork's parts as native paths, read from the bundled SVG (only `M L C Z` paths, `translate`, fills,
/// round strokes and one clip path, as `vectorize.py` writes them) and the rig.
struct RubyArtwork {
    struct Shape { let path: Path, color: Color, lineWidth: Double?, clip: Path? }
    struct Ear { let root: CGPoint, axis: Double, pivot: CGPoint }
    let box: CGRect, head: CGPoint, body: CGPoint
    let parts: [String: [Shape]], ears: [Ear], eyes: [[[Double]]], ivory: Color, dark: Color
    static let partNames = ["body", "ear-cuts", "ear-left", "ear-right", "head", "ear-cuts-top", "eye-left", "eye-right"]
    static let bust = try? load(seated: false), seated = try? load(seated: true)

    static func load(seated: Bool) throws -> RubyArtwork {
        struct EarEntry: Decodable { let root: [Double], axis: Double }
        struct Entry: Decodable { let frame: [Double], pivots: [String: [Double]], eyes: [String: [[Double]]], ears: [String: EarEntry] }
        struct Rig: Decodable { let palette: [String: String], bust: Entry, seated: Entry }
        let invalid = FennecError("Ruby’s rig is invalid.")
        guard let svg = Bundle.module.url(forResource: seated ? "ruby-seated" : "ruby-bust", withExtension: "svg"),
              let rigURL = Bundle.module.url(forResource: "ruby-v3-rig", withExtension: "json") else { throw FennecError("Ruby’s artwork is missing.") }
        let rig = try JSONDecoder().decode(Rig.self, from: Data(contentsOf: rigURL)), entry = seated ? rig.seated : rig.bust
        func point(_ v: [Double]?) throws -> CGPoint {
            guard let v, v.count == 2, v.allSatisfy(\.isFinite) else { throw invalid }
            return CGPoint(x: v[0], y: v[1])
        }
        guard entry.frame.count == 4, entry.frame.allSatisfy(\.isFinite), entry.frame[2] > 0, entry.frame[3] > 0,
              let ivory = rig.palette["ivory"].flatMap(color), let dark = rig.palette["dark"].flatMap(color) else { throw invalid }
        let ears = try ["ear-left", "ear-right"].map { key -> Ear in
            guard let ear = entry.ears[key], ear.axis.isFinite else { throw invalid }
            return try Ear(root: point(ear.root), axis: ear.axis, pivot: point(entry.pivots[key]))
        }
        let eyes = try ["left", "right"].map { side -> [[Double]] in
            guard let columns = entry.eyes[side], columns.count > 2,
                  columns.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) && $0[1] < $0[2] }),
                  zip(columns, columns.dropFirst()).allSatisfy({ $0[0] < $1[0] }) else { throw FennecError("Ruby’s eye outline is invalid.") }
            return columns
        }
        let parts = try parse(String(contentsOf: svg, encoding: .utf8))
        guard partNames.allSatisfy({ parts[$0]?.isEmpty == false }) else { throw FennecError("Ruby’s artwork is missing a part.") }
        return try RubyArtwork(box: CGRect(x: entry.frame[0], y: entry.frame[1], width: entry.frame[2], height: entry.frame[3]),
                               head: point(entry.pivots["head"]), body: point(entry.pivots["body"]), parts: parts, ears: ears, eyes: eyes, ivory: ivory, dark: dark)
    }

    /// The shapes of each named part, in drawing order. A path inside `<clipPath>` becomes the clip of the shapes that use it.
    static func parse(_ svg: String) throws -> [String: [Shape]] {
        var groups: [String] = [], clips: [String: Path] = [:], clipping: String?, parts: [String: [Shape]] = [:]
        for tag in svg.matches(of: /<(\/?)(g|path|clipPath)\b([^>]*)>/) {
            var attributes: [String: String] = [:]
            for match in tag.3.matches(of: /([a-z-]+)="([^"]*)"/) { attributes[String(match.1)] = String(match.2) }
            switch (tag.2, tag.1.isEmpty) {
            case ("g", true): groups.append(attributes["id"] ?? attributes["clip-path"] ?? "")
            case ("g", false): _ = groups.popLast()
            case ("clipPath", true): clipping = attributes["id"]
            case ("clipPath", false): clipping = nil
            case ("path", _):
                var path = try path(attributes["d"] ?? "")
                if let transform = attributes["transform"] {
                    guard let offset = transform.wholeMatch(of: /translate\((-?[\d.]+),(-?[\d.]+)\)/), let x = Double(offset.1), let y = Double(offset.2) else {
                        throw FennecError("Ruby’s artwork has an unsupported transform.")
                    }
                    path = path.offsetBy(dx: x, dy: y)
                }
                if let clipping { clips[clipping, default: Path()].addPath(path); continue }
                guard let part = groups.last(where: partNames.contains) else { continue }
                let clip = groups.last { $0.hasPrefix("url(#") }.map { clips[String($0.dropFirst(5).dropLast())] ?? Path() }
                let fill = attributes["fill"].flatMap(color), stroke = attributes["stroke"].flatMap(color)
                let width = attributes["stroke-width"].flatMap(Double.init)
                guard let paint = fill ?? stroke, fill != nil || width != nil else { throw FennecError("Ruby’s artwork has an unpainted shape.") }
                parts[part, default: []].append(Shape(path: path, color: paint, lineWidth: fill == nil ? width : nil, clip: clip))
            default: break
            }
        }
        return parts
    }

    /// SVG path data with absolute `M`, `L`, `C` and `Z`, the only commands the artwork uses.
    static func path(_ data: String) throws -> Path {
        var path = Path(), command = "M", values: [Double] = [], needsValues = false
        let unsupported = FennecError("Ruby’s artwork has an unsupported path.")
        let tokens = /[A-Za-z]|-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/
        // Anything that isn't a command, a number or a separator is an error, not something to skip.
        guard data.replacing(tokens, with: "").allSatisfy({ $0.isWhitespace || $0 == "," }) else { throw unsupported }
        for token in data.matches(of: tokens).map({ String($0.output) }) {
            if let value = Double(token) {
                guard value.isFinite else { throw unsupported }
                values.append(value)
                needsValues = false
                func point(_ i: Int) -> CGPoint { CGPoint(x: values[i], y: values[i + 1]) }
                switch (command, values.count) {
                case ("M", 2): path.move(to: point(0)); values = []; command = "L"
                case ("L", 2): path.addLine(to: point(0)); values = []
                case ("C", 6): path.addCurve(to: point(4), control1: point(0), control2: point(2)); values = []
                case ("Z", _): throw unsupported
                default: break
                }
            } else {
                guard ["M", "L", "C", "Z"].contains(token), values.isEmpty, !needsValues, token == "M" || !path.isEmpty else { throw unsupported }
                command = token
                needsValues = token != "Z"
                if token == "Z" { path.closeSubpath() }
            }
        }
        guard values.isEmpty, !needsValues else { throw unsupported }
        return path
    }

    static func color(_ hex: String) -> Color? {
        guard hex.count == 7, hex.first == "#", let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }

    /// The SVG transforms of the web component, in the same order.
    func draw(in context: inout GraphicsContext, size: CGSize, motion: RubyMotion, seated: Bool) {
        let scale = min(size.width / box.width, size.height / box.height)
        context.translateBy(x: (size.width - box.width * scale) / 2 - box.minX * scale, y: (size.height - box.height * scale) / 2 - box.minY * scale)
        context.scaleBy(x: scale, y: scale)
        func rotate(_ context: inout GraphicsContext, _ degrees: Double, about point: CGPoint) {
            context.translateBy(x: point.x, y: point.y); context.rotate(by: .degrees(degrees)); context.translateBy(x: -point.x, y: -point.y)
        }
        func paint(_ part: String, in context: GraphicsContext) {
            for shape in parts[part] ?? [] {
                var context = context
                if let clip = shape.clip { context.clip(to: clip) }
                if let width = shape.lineWidth {
                    context.stroke(shape.path, with: .color(shape.color), style: StrokeStyle(lineWidth: width, lineCap: .round))
                } else {
                    context.fill(shape.path, with: .color(shape.color))
                }
            }
        }
        var whole = context
        if seated {
            whole.translateBy(x: body.x, y: body.y); whole.rotate(by: .degrees(motion.lean.x))
            whole.scaleBy(x: 1 + 0.006 * motion.breath, y: 1 + 0.006 * motion.breath); whole.translateBy(x: -body.x, y: -body.y)
        }
        paint("body", in: whole)
        var head = whole
        head.translateBy(x: 0, y: -3 * motion.breath)
        rotate(&head, motion.tilt.x, about: self.head)
        paint("ear-cuts", in: head)
        // Each ear: small turns about the middle of its join, then the relaxed pose about its root on the crown
        // (turned outwards and foreshortened along the ear's own length).
        let relaxed = motion.relax.x
        for (index, ear) in ears.enumerated() {
            var context = head
            context.translateBy(x: ear.root.x, y: ear.root.y)
            context.rotate(by: .degrees((index == 0 ? -48 : 48) * relaxed + ear.axis))
            context.scaleBy(x: 1, y: 1 - 0.18 * relaxed)
            context.rotate(by: .degrees(-ear.axis))
            context.translateBy(x: -ear.root.x, y: -ear.root.y)
            rotate(&context, index == 0 ? motion.earLeft.x : motion.earRight.x, about: ear.pivot)
            paint(index == 0 ? "ear-left" : "ear-right", in: context)
        }
        paint("head", in: head)
        // The outline along each ear cut edges the skull as the ears turn away.
        let edge = max(0, min(1, relaxed * 2.5))
        if edge > 0 { head.drawLayer { layer in layer.opacity = edge; paint("ear-cuts-top", in: layer) } }
        paint("eye-left", in: head)
        paint("eye-right", in: head)
        guard motion.blink >= 0.02 else { return }
        // Lids come down from each eye's outline; the edge is a dark line that tapers at both ends.
        for columns in eyes {
            let amount = motion.blink, last = columns.count - 1
            let lid = columns.map { CGPoint(x: $0[0], y: $0[1] + ($0[2] - 1.5 - $0[1]) * amount) }
            var fill = Path()
            fill.move(to: CGPoint(x: columns[0][0] - 2, y: columns[0][1] - 2))
            for column in columns { fill.addLine(to: CGPoint(x: column[0], y: column[1] - 2)) }
            fill.addLine(to: CGPoint(x: columns[last][0] + 2, y: columns[last][1] - 2))
            for point in lid.reversed() { fill.addLine(to: point) }
            fill.closeSubpath()
            head.fill(fill, with: .color(ivory))
            func taper(_ i: Int) -> Double { pow(sin(.pi * Double(i) / Double(last)), 0.55) * 4.5 }
            var line = Path()
            line.addLines(lid.enumerated().map { CGPoint(x: $1.x, y: $1.y - taper($0)) } + lid.enumerated().reversed().map { CGPoint(x: $1.x, y: $1.y + taper($0)) })
            line.closeSubpath()
            head.fill(line, with: .color(dark))
        }
    }
}
