import AppKit

enum FoxState { case idle, listening, working, attention }
@MainActor
func foxIcon(state: FoxState) -> NSImage {
    // Ruby's ears and face, traced from the earlier mascot.
    let ears = [[(5.9, 12.9), (3.7, 11.4), (2.1, 8.6), (1.6, 4.6), (2.5, 2.5), (4.4, 2.8), (6.6, 3.9), (10, 7.6), (7.3, 9.9), (7.1, 12.3)],
                [(16.8, 12.6), (16, 12), (14.4, 8.7), (12, 7.3), (13.2, 4.8), (15.3, 2.5), (18.6, 0.7), (19.9, 2.4), (20.3, 6.8), (19.5, 9.6)]]
    let face = [(12, 15.2), (8.5, 14.7), (6.3, 12.9), (7.1, 12.3), (7.3, 9.9), (10.2, 7.4), (10.6, 8), (11.9, 7.3), (14, 8.3), (16.7, 12.6), (15, 14.4)]
    func shape(_ points: [(Double, Double)]) -> NSBezierPath {
        let path = NSBezierPath(), mid = { (i: Int) in NSPoint(x: (points[i].0 + points[(i + 1) % points.count].0) / 2, y: (points[i].1 + points[(i + 1) % points.count].1) / 2) }
        path.move(to: mid(points.count - 1))
        for i in points.indices { path.curve(to: mid(i), controlPoint: NSPoint(x: points[i].0, y: points[i].1)) }
        path.close(); path.lineWidth = 1.25; path.lineJoinStyle = .round
        return path
    }
    let image = NSImage(size: NSSize(width: 22, height: 16), flipped: true) { _ in
        let context = NSGraphicsContext.current
        NSColor.black.set()
        let head = shape(face), eyes = [NSRect(x: 8, y: 12, width: 2.3, height: 1.8), NSRect(x: 12.6, y: 11.3, width: 2.3, height: 2.1)]
        if state == .listening {
            ears.forEach { shape($0).fill() }; head.fill()
            context?.compositingOperation = .clear
        } else {
            ears.forEach { shape($0).stroke() }
            context?.compositingOperation = .clear; head.fill()
            context?.compositingOperation = .sourceOver; head.stroke()
        }
        if state == .working { for x in [9.2, 11.5, 13.8] { NSBezierPath(ovalIn: NSRect(x: x - 0.75, y: 11.9, width: 1.5, height: 1.5)).fill() } }
        else { eyes.forEach { NSBezierPath(ovalIn: $0).fill() } }
        if state == .attention {
            context?.compositingOperation = .clear; NSBezierPath(ovalIn: NSRect(x: 15.8, y: 9.8, width: 7.2, height: 7.2)).fill()
            context?.compositingOperation = .sourceOver; NSBezierPath(ovalIn: NSRect(x: 16.9, y: 10.9, width: 5, height: 5)).fill()
        }
        context?.compositingOperation = .sourceOver
        return true
    }
    image.isTemplate = true
    return image
}
