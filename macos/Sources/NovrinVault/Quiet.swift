import AppKit
import SwiftUI

/// The clipboard, for one text at a time.
@MainActor final class Clip {
    /// Clipboard managers that follow nspasteboard.org neither keep nor show it.
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private let board: NSPasteboard
    private var count: Int?, timer: Timer?
    /// Seconds. The settings of the open vault say how many.
    var clearAfter = 30.0
    init(_ b: NSPasteboard) { board = b }
    func copy(_ s: String) {
        let i = NSPasteboardItem()
        i.setString(s, forType: .string)
        i.setString("", forType: Self.concealed)
        i.setString("", forType: Self.transient)
        // Not to the user's other devices
        board.prepareForNewContents(with: .currentHostOnly)
        board.writeObjects([i])
        count = board.changeCount
        timer?.invalidate()
        let t = Timer(timeInterval: clearAfter, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.clear() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    /// Only if nothing else was copied since.
    func clear() {
        timer?.invalidate()
        timer = nil
        if let c = count, board.changeCount == c { board.clearContents() }
        count = nil
    }
    static var shared = Clip(.general)
}

/// A text view that hands nothing to other programs: no spell checker, no completion, no writing tools, no services, no look-up, no dragging out.
final class QuietTextView: NSTextView {
    func quieten() {
        (isRichText, importsGraphics, allowsUndo, usesFontPanel, usesFindPanel) = (false, false, true, false, false)
        (isContinuousSpellCheckingEnabled, isGrammarCheckingEnabled, isAutomaticSpellingCorrectionEnabled, isAutomaticTextReplacementEnabled) = (false, false, false, false)
        (isAutomaticQuoteSubstitutionEnabled, isAutomaticDashSubstitutionEnabled, isAutomaticDataDetectionEnabled, isAutomaticLinkDetectionEnabled) = (false, false, false, false)
        (isAutomaticTextCompletionEnabled, smartInsertDeleteEnabled, inlinePredictionType) = (false, false, .no)
        if #available(macOS 15, *) { (writingToolsBehavior, mathExpressionCompletionType) = (.none, .no) }
    }
    private var chosen: String { (string as NSString).substring(with: selectedRange()) }
    override func copy(_ sender: Any?) { if selectedRange().length > 0 { Clip.shared.copy(chosen) } }
    override func cut(_ sender: Any?) { if selectedRange().length > 0 { Clip.shared.copy(chosen); insertText("", replacementRange: selectedRange()) } }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    override func dragSelection(with event: NSEvent, offset: NSSize, slideBack: Bool) -> Bool { false }
    override func validRequestor(forSendType s: NSPasteboard.PasteboardType?, returnType r: NSPasteboard.PasteboardType?) -> Any? { nil }
    override func quickLook(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.allowsContextMenuPlugIns = false
        for (t, a) in [("Cut", #selector(cut(_:))), ("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:))), ("Select All", #selector(selectAll(_:)))] { m.addItem(withTitle: t, action: a, keyEquivalent: "") }
        return m
    }
}
private final class QuietCell: NSTextFieldCell {
    private var editor: QuietTextView?
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        if editor == nil { let e = QuietTextView(frame: .zero); e.isFieldEditor = true; editor = e }
        return editor
    }
    // The cell sets some of them back whenever editing begins
    override func setUpFieldEditorAttributes(_ t: NSText) -> NSText { let s = super.setUpFieldEditorAttributes(t); (s as? QuietTextView)?.quieten(); return s }
}
final class QuietField: NSTextField {
    override class var cellClass: AnyClass? { get { QuietCell.self } set {} }
}

/// One line of text. Every key is handed on.
struct Line: NSViewRepresentable {
    let name: String
    var example = ""
    let text: String
    var isMono = false, isFirst = false
    var enter: (() -> Void)?
    let change: (String) -> Void
    init(_ name: String, _ text: String, example: String = "", isMono: Bool = false, isFirst: Bool = false, enter: (() -> Void)? = nil, change: @escaping (String) -> Void) {
        (self.name, self.text, self.example, self.isMono, self.isFirst, self.enter, self.change) = (name, text, example, isMono, isFirst, enter, change)
    }
    func makeCoordinator() -> LineKeeper { LineKeeper() }
    func makeNSView(context c: Context) -> QuietField { let f = QuietField(); LineKeeper.dress(f, name, example, isMono, c.coordinator); if isFirst { c.coordinator.takeFocus(f) }; return f }
    func updateNSView(_ f: QuietField, context c: Context) { c.coordinator.update(f, text, change, enter) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: QuietField, context: Context) -> CGSize? { CGSize(width: p.width ?? 200, height: 18) }
}
/// Covered text. macOS keeps other programs from reading the keys while it is typed.
struct SecretLine: NSViewRepresentable {
    let name: String, text: String
    var isFirst = false
    var enter: (() -> Void)?
    let change: (String) -> Void
    init(_ name: String, _ text: String, isFirst: Bool = false, enter: (() -> Void)? = nil, change: @escaping (String) -> Void) { (self.name, self.text, self.isFirst, self.enter, self.change) = (name, text, isFirst, enter, change) }
    func makeCoordinator() -> LineKeeper { LineKeeper() }
    func makeNSView(context c: Context) -> NSSecureTextField { let f = NSSecureTextField(); LineKeeper.dress(f, name, name, false, c.coordinator); f.contentType = nil; if isFirst { c.coordinator.takeFocus(f) }; return f }
    func updateNSView(_ f: NSSecureTextField, context c: Context) { c.coordinator.update(f, text, change, enter) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: NSSecureTextField, context: Context) -> CGSize? { CGSize(width: p.width ?? 200, height: 18) }
}
@MainActor final class LineKeeper: NSObject, NSTextFieldDelegate {
    private var change: (String) -> Void = { _ in }, enter: (() -> Void)?
    static func dress(_ f: NSTextField, _ name: String, _ example: String, _ isMono: Bool, _ k: LineKeeper) {
        (f.isBordered, f.drawsBackground, f.focusRingType, f.usesSingleLineMode, f.delegate) = (false, false, .none, true, k)
        f.font = isMono ? .monospacedSystemFont(ofSize: 13.5, weight: .regular) : .systemFont(ofSize: 13.5)
        f.placeholderString = example.isEmpty ? name : example
        f.setAccessibilityLabel(name)
        f.cell?.isScrollable = true
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    func takeFocus(_ f: NSTextField) { DispatchQueue.main.async { [weak f] in if let f { f.window?.makeFirstResponder(f) } } }
    func update(_ f: NSTextField, _ text: String, _ change: @escaping (String) -> Void, _ enter: (() -> Void)?) {
        (self.change, self.enter) = (change, enter)
        if f.stringValue != text { f.stringValue = text }
    }
    func controlTextDidChange(_ n: Notification) { if let f = n.object as? NSTextField { change(f.stringValue) } }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        guard s == #selector(NSResponder.insertNewline(_:)), let enter else { return false }
        enter()
        return true
    }
}
/// Several lines of text.
struct Area: NSViewRepresentable {
    let name: String, text: String
    let change: (String) -> Void
    init(_ name: String, _ text: String, change: @escaping (String) -> Void) { (self.name, self.text, self.change) = (name, text, change) }
    @MainActor final class Keeper: NSObject, NSTextViewDelegate {
        var change: (String) -> Void = { _ in }
        func textDidChange(_ n: Notification) { if let t = n.object as? NSTextView { change(t.string) } }
    }
    func makeCoordinator() -> Keeper { Keeper() }
    func makeNSView(context c: Context) -> NSScrollView {
        let s = NSScrollView(), t = QuietTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        t.quieten()
        (t.isVerticallyResizable, t.isHorizontallyResizable, t.autoresizingMask, t.drawsBackground, t.font, t.delegate) = (true, false, [.width], false, .systemFont(ofSize: 13.5), c.coordinator)
        t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        t.textContainer?.widthTracksTextView = true
        t.setAccessibilityLabel(name)
        (s.documentView, s.drawsBackground, s.hasVerticalScroller, s.borderType) = (t, false, true, .noBorder)
        return s
    }
    func updateNSView(_ s: NSScrollView, context c: Context) {
        c.coordinator.change = change
        guard let t = s.documentView as? NSTextView else { return }
        t.textColor = .labelColor
        if t.string != text { t.string = text }
    }
}
