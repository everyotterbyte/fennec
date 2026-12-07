import AppKit
import FennecKit
import SwiftUI

/// The editable suggestion: the Text size, 1.35 line height, the marks' underlines, the preview of a highlighted
/// reading, and a scroll that always stops on a whole line.
struct SuggestionEditor: NSViewRepresentable {
    @ObservedObject var dictation: Dictation
    let fontSize: CGFloat
    /// The lines shown before it scrolls; by default as many as fit in about 260 pt.
    var maxLines: Int?
    private var font: NSFont { .systemFont(ofSize: fontSize) }
    /// The line height, 1.35 × the size; the extra goes below each line, where the marks' underlines sit.
    private var lineHeight: CGFloat { fontSize * 1.35 }
    private var paragraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineHeight - NSLayoutManager().defaultLineHeight(for: font)
        style.minimumLineHeight = NSLayoutManager().defaultLineHeight(for: font); style.maximumLineHeight = style.minimumLineHeight
        return style
    }
    func makeCoordinator() -> Coordinator { Coordinator(dictation) }
    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage(), layout = MarkLayoutManager(), container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout); layout.addTextContainer(container); container.widthTracksTextView = true
        let view = ReviewTextView(frame: .zero, textContainer: container)
        view.isRichText = false; view.allowsUndo = true; view.drawsBackground = false; view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 14, height: 0); view.isVerticallyResizable = true; view.isHorizontallyResizable = false; view.autoresizingMask = [.width]
        view.delegate = context.coordinator; view.controller = dictation
        view.setAccessibilityLabel("What you said")
        let scroll = NSScrollView(), clip = LineClipView()
        scroll.contentView = clip; scroll.documentView = view; scroll.drawsBackground = false; scroll.autohidesScrollers = true
        dictation.editor = view
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ReviewTextView, let storage = view.textStorage, let layout = view.layoutManager else { return }
        view.applying = true; defer { view.applying = false }
        view.lineHeight = lineHeight; (scroll.contentView as? LineClipView)?.lineHeight = lineHeight
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor]
        view.typingAttributes = attributes
        let text = dictation.text as NSString
        // A highlighted reading shows in place: the old words struck through, the new ones on accentSoft after them.
        if let i = dictation.selectedMark, let r = dictation.highlighted, let range = dictation.ranges[i], dictation.marks[i].readings.indices.contains(r) {
            let preview = NSMutableAttributedString(string: text.substring(to: range.location), attributes: attributes)
            var old = attributes; old[.strikethroughStyle] = NSUnderlineStyle.single.rawValue; old[.foregroundColor] = Palette.secondaryLabel.nsColor
            var new = attributes; new[.backgroundColor] = Palette.accentSoft.nsColor
            preview.append(NSAttributedString(string: text.substring(with: range), attributes: old))
            preview.append(NSAttributedString(string: " ", attributes: attributes))
            preview.append(NSAttributedString(string: dictation.marks[i].readings[r].text, attributes: new))
            preview.append(NSAttributedString(string: text.substring(from: NSMaxRange(range)), attributes: attributes))
            if !view.previewing || storage.string != preview.string { storage.setAttributedString(preview) }
            view.previewing = true; view.isEditable = false; view.setSelectedRange(NSRange(location: range.location, length: 0))
            layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: NSRange(location: 0, length: storage.length))
            return
        }
        if view.previewing || storage.string != dictation.text { storage.setAttributedString(NSAttributedString(string: dictation.text, attributes: attributes)) }
        else if !view.hasMarkedText() { storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length)) }
        view.previewing = false; view.isEditable = dictation.phase == .review
        let all = NSRange(location: 0, length: storage.length)
        for key: NSAttributedString.Key in [.backgroundColor, .underlineStyle] { layout.removeTemporaryAttribute(key, forCharacterRange: all) }
        for (i, mark) in dictation.marks.enumerated() where mark.outcome == .notLookedAt && i != dictation.selectedMark {
            guard let range = dictation.ranges[i], NSMaxRange(range) <= all.length else { continue }
            layout.addTemporaryAttributes(mark.kind == .llm ? [.underlineStyle: NSUnderlineStyle.double.rawValue, .backgroundColor: Palette.accentSoft.nsColor]
                                                            : [.underlineStyle: NSUnderlineStyle([.single, .patternDot]).rawValue], forCharacterRange: range)
        }
        if let range = dictation.replacedRange, NSMaxRange(range) <= all.length {
            layout.addTemporaryAttributes([.backgroundColor: Palette.accentSoft.nsColor, .underlineStyle: NSUnderlineStyle.thick.rawValue], forCharacterRange: range)
        }
        let open = dictation.openMarks
        view.setAccessibilityHelp(open.isEmpty ? nil : "Marked: " + open.map { "\(dictation.marks[$0].word), \(dictation.why(dictation.marks[$0]))" }.joined(separator: "; ") + ". Tab goes to the next.")
        let selection = NSRange(location: min(dictation.selection.location, all.length), length: min(dictation.selection.length, all.length - min(dictation.selection.location, all.length)))
        if view.selectedRange() != selection {
            view.setSelectedRange(selection)
            if !view.fromTop || selection.length > 0 { view.fromTop = false; view.center(selection) }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? 648
        guard let view = nsView.documentView as? NSTextView, let layout = view.layoutManager, let container = view.textContainer else { return nil }
        container.size = NSSize(width: max(1, width - 28), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let lines = max(1, Int((layout.usedRect(for: container).height / lineHeight).rounded())), shown = min(lines, maxLines ?? max(3, Int(260 / lineHeight)))
        // A scroller only when there is more to see: the text view stands a little taller than its lines.
        nsView.hasVerticalScroller = lines > shown
        return CGSize(width: width, height: CGFloat(shown) * lineHeight)
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let controller: Dictation
        init(_ controller: Dictation) { self.controller = controller }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? ReviewTextView, view.speaking else { return }
            view.fromTop = false; controller.text = view.string
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? ReviewTextView, view.speaking else { return }
            view.fromTop = false; controller.selection = view.selectedRange()
        }
        /// A click on a marked word selects the whole word.
        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
            guard (textView as? ReviewTextView)?.speaking == true, new.length == 0, [.leftMouseDown, .leftMouseUp].contains(NSApp.currentEvent?.type) else { return new }
            return controller.marks.indices.first { i in
                guard let r = controller.ranges[i], controller.marks[i].outcome != .picked else { return false }
                return new.location >= r.location && new.location <= NSMaxRange(r)
            }.flatMap { controller.ranges[$0] } ?? new
        }
    }
}
/// Scrolls only to whole lines.
final class LineClipView: NSClipView {
    var lineHeight: CGFloat = 0
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard lineHeight > 0, let document = documentView else { return rect }
        rect.origin.y = max(0, min((rect.origin.y / lineHeight).rounded() * lineHeight, document.frame.height - rect.height))
        return rect
    }
    /// The field shrinks to three lines when a mark opens its readings; the mark stays in view.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if let view = documentView as? ReviewTextView, view.selectedRange().length > 0 { view.center(view.selectedRange()) }
    }
}
/// Draws the marks' underlines 5 pt below the text: dotted (3 pt dots) where the models split, double (1.5 pt) where no
/// model heard the word, and a 2 pt line under a picked reading. The shape carries the meaning, so it reads without colour.
final class MarkLayoutManager: NSLayoutManager {
    override func drawUnderline(forGlyphRange glyphRange: NSRange, underlineType: NSUnderlineStyle, baselineOffset: CGFloat, lineFragmentRect: NSRect, lineFragmentGlyphRange: NSRange, containerOrigin: NSPoint) {
        guard let container = textContainer(forGlyphAt: glyphRange.location, effectiveRange: nil) else { return }
        let box = boundingRect(forGlyphRange: glyphRange, in: container)
        let x = containerOrigin.x + box.minX, width = box.width
        let y = containerOrigin.y + lineFragmentRect.minY + location(forGlyphAt: glyphRange.location).y + 5
        Palette.accent.nsColor.setFill()
        if underlineType.contains(.patternDot) {
            var dot = x
            while dot + 3 <= x + width + 0.5 { NSBezierPath(ovalIn: NSRect(x: dot, y: y, width: 3, height: 3)).fill(); dot += 6 }
        } else if underlineType.contains(.double) {
            NSRect(x: x, y: y, width: width, height: 1.5).fill(); NSRect(x: x, y: y + 3, width: width, height: 1.5).fill()
        } else {
            NSRect(x: x, y: y, width: width, height: 2).fill()
        }
    }
}
final class ReviewTextView: NSTextView {
    weak var controller: Dictation?
    var lineHeight: CGFloat = 0
    /// Set while the view takes the model's text, or shows a preview, so neither counts as the speaker's edit.
    var applying = false, previewing = false
    /// A new guess shows from its first line, though the caret waits at the end, until the speaker moves in it or edits it.
    var fromTop = true
    var speaking: Bool { !applying && !previewing }
    /// Ends a preview at once: the text and selection come back, so the key, click or undo that ended it acts on the text.
    func endPreview() {
        guard previewing, let controller else { return }
        controller.highlighted = nil
        applying = true; textStorage?.setAttributedString(NSAttributedString(string: controller.text, attributes: typingAttributes))
        setSelectedRange(controller.selection); applying = false
        previewing = false; isEditable = controller.phase == .review
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘1–⌘9 pick the previewed mark's readings; any other command (⌘Z, ⌘V…) acts on the text.
        if previewing, !(event.charactersIgnoringModifiers.flatMap(Int.init).map { (1...9).contains($0) } ?? false) { endPreview() }
        return super.performKeyEquivalent(with: event)
    }
    override func mouseDown(with event: NSEvent) { endPreview(); super.mouseDown(with: event) }
    @objc func undo(_ sender: Any?) { endPreview(); undoManager?.undo() }
    @objc func redo(_ sender: Any?) { endPreview(); undoManager?.redo() }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): undoManager?.canUndo ?? false
        case #selector(redo(_:)): undoManager?.canRedo ?? false
        default: super.validateUserInterfaceItem(item)
        }
    }
    /// Whole lines, so the scroll's last stop shows whole lines too.
    override func setFrameSize(_ size: NSSize) {
        var size = size
        if lineHeight > 0 { size.height = (size.height / lineHeight).rounded(.up) * lineHeight }
        let resized = size != frame.size, clip = enclosingScrollView?.contentView, origin = clip?.bounds.origin
        super.setFrameSize(size)
        // The text laid out again: keep a selected mark in view, or where a new guess was, which NSTextView would scroll
        // away from to keep the caret in view when the scroller appears.
        if resized, selectedRange().length > 0 { center(selectedRange()) }
        else if fromTop, let origin, clip?.bounds.origin != origin { scrollClip(to: origin.y) }
    }
    /// Centres a range in the field, stopping on a whole line.
    func center(_ range: NSRange) {
        guard let layout = layoutManager, let container = textContainer, let clip = enclosingScrollView?.contentView else { return }
        layout.ensureLayout(for: container)
        // Tall enough for all its lines first, or the scroll stops short of a mark near the end.
        let height = layout.usedRect(for: container).height
        if frame.height < height { setFrameSize(NSSize(width: frame.width, height: height)) }
        let box = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        scrollClip(to: box.midY - clip.bounds.height / 2)
    }
    /// Scrolls the field as near to `y` as it goes, on a whole line.
    private func scrollClip(to y: CGFloat) {
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }
    /// A picked reading or a new guess, as an undoable edit; `registerReview` adds the review's state to the same undo step.
    func replace(_ range: NSRange, with text: String) {
        endPreview()
        breakUndoCoalescing(); isEditable = true
        insertText(text, replacementRange: range)
    }
    /// Adds the review's state (guess, marks, where it was stored) to the same undo step as the text change before it.
    func registerReview(before: Dictation.ReviewState, after: Dictation.ReviewState) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { $0.swap(to: before, from: after) }
        guard observers.isEmpty else { return }
        // The marks are put back once the whole undo or redo is done, after its text change moved them.
        observers = [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange].map {
            NotificationCenter.default.addObserver(forName: $0, object: undoManager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self, let state = self.pending { self.pending = nil; self.controller?.reviewState = state } }
            }
        }
    }
    private var pending: Dictation.ReviewState?
    private var observers: [NSObjectProtocol] = []
    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    private func swap(to state: Dictation.ReviewState, from other: Dictation.ReviewState) {
        undoManager?.registerUndo(withTarget: self) { $0.swap(to: other, from: state) }
        pending = state
    }
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
        guard let controller, !hasMarkedText() else { super.keyDown(with: event); return }
        // Keys other than the ones that walk and pick the readings end a preview, then act on the text as usual.
        if previewing, ![36, 48, 53, 125, 126].contains(event.keyCode) { endPreview() }
        switch event.keyCode {
        case 36 where !flags.contains(.shift): controller.approve()
        case 53: controller.escape()
        case 48 where flags.contains(.control): window?.selectKeyView(following: self)
        case 48 where flags == .shift: controller.previousMark()
        case 48 where flags.isEmpty: controller.nextMark()
        case 125 where flags.isEmpty && controller.selectedMark != nil: controller.moveHighlight(1)
        case 126 where flags.isEmpty && controller.selectedMark != nil: controller.moveHighlight(-1)
        default:
            if flags == .command, let key = event.charactersIgnoringModifiers, let n = Int(key), (1...9).contains(n), controller.selectedMark != nil { controller.pick(n - 1) }
            else { super.keyDown(with: event) }
        }
    }
}
