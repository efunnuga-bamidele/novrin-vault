import AppKit
import UniformTypeIdentifiers
import VaultCore

/// The panels of macOS, and the printer. Each is closed when the vault locks.
@MainActor final class Files {
    let model: VaultModel
    weak var window: NSWindow?
    private var panel: NSSavePanel?
    static let copyType = UTType(filenameExtension: "novrinvault") ?? .data
    init(_ m: VaultModel) { model = m }

    func close() {
        panel?.cancel(nil)
        panel = nil
        // The printing panel
        if let w = window, let s = w.attachedSheet { w.endSheet(s, returnCode: .cancel) }
    }
    private func ask(_ p: NSSavePanel, _ then: @escaping @MainActor (URL) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        panel = p
        let wasOpen = model.isOpen
        p.beginSheetModal(for: window) { [weak self] r in
            guard let self else { return }
            self.panel = nil
            if r == .OK, let u = p.url, self.model.isOpen == wasOpen { then(u) }
        }
    }
    func pick(into item: ID?) {
        let p = NSOpenPanel()
        (p.allowsMultipleSelection, p.message, p.prompt) = (true, "Copies are put into the vault. The originals stay where they are, unprotected.", "Put In")
        guard let window, window.attachedSheet == nil else { return }
        panel = p
        p.beginSheetModal(for: window) { [weak self] r in
            guard let self else { return }
            self.panel = nil
            if r == .OK, self.model.isOpen { let u = p.urls; Task { await self.model.put(u, into: item) } }
        }
    }
    func export(item: ID, file: ID) {
        guard let f = model.item(item)?.files.first(where: { $0.id == file }) else { return }
        let p = NSSavePanel()
        (p.nameFieldStringValue, p.message, p.prompt) = (Intake.safeName(f.name), "This copy will not be protected.", "Export")
        ask(p) { u in Task { await self.model.export(file, of: item, to: u) } }
    }
    func saveCopy() {
        let p = NSSavePanel()
        (p.allowedContentTypes, p.nameFieldStringValue, p.message) = ([Self.copyType], "Vault copy \(model.today.text)", "The copy is encrypted and opens with your password of today. Keep it on another disk.")
        ask(p) { u in Task { await self.model.writeCopy(to: u) } }
    }
    func pickCopy() {
        let p = NSOpenPanel()
        (p.allowedContentTypes, p.message, p.prompt) = ([Self.copyType], "A safe copy of Novrin Vault", "Choose")
        ask(p) { u in self.model.question = .restore(u) }
    }
    func show(_ u: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(u) }

    func printSheet(_ c: RecoveryCode) {
        guard let window, window.attachedSheet == nil else { return }
        printing(c).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    func printing(_ c: RecoveryCode) -> NSPrintOperation {
        let i = NSPrintInfo.shared.copy() as! NSPrintInfo
        (i.topMargin, i.bottomMargin, i.leftMargin, i.rightMargin) = (0, 0, 0, 0)
        (i.isHorizontallyCentered, i.isVerticallyCentered, i.horizontalPagination, i.verticalPagination) = (true, true, .fit, .fit)
        let o = NSPrintOperation(view: SheetPaper(c, model.today), printInfo: i)
        o.jobTitle = "Recovery sheet"
        return o
    }
}
/// The recovery sheet on paper.
final class SheetPaper: NSView {
    private let code: RecoveryCode, day: Day
    init(_ c: RecoveryCode, _ d: Day) { (code, day) = (c, d); super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 720)) }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        var y = 40.0
        func text(_ s: String, _ f: NSFont, _ gap: Double) {
            let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor.black]), w = bounds.width - 60
            let h = ceil(a.boundingRect(with: NSSize(width: w, height: 1000), options: [.usesLineFragmentOrigin]).height)
            a.draw(with: NSRect(x: 30, y: y, width: w, height: h), options: [.usesLineFragmentOrigin])
            y += h + gap
        }
        text("Novrin Vault: recovery sheet", .systemFont(ofSize: 24, weight: .semibold), 8)
        text("Made on \(day.text)", .systemFont(ofSize: 12), 26)
        text("This code opens your vault without the password:", .systemFont(ofSize: 14), 14)
        let g = code.text.split(separator: "-").map(String.init)
        text(stride(from: 0, to: 9, by: 3).map { g[$0..<$0 + 3].joined(separator: "  –  ") }.joined(separator: "\n"), .monospacedSystemFont(ofSize: 25, weight: .medium), 26)
        for s in ["Who has this sheet and your vault can read everything in it. Keep it like money, and not beside the Mac.",
                  "To use it: open Novrin Vault, choose “Use the Recovery Sheet”, and type the code. Then set a new password. Capitals and dashes do not matter. There is no letter O, I, L or U.",
                  "Without the password and without this sheet nobody can open the vault, not even the makers of the app.",
                  "The sheet alone is not enough: the vault itself or a safe copy is needed too.",
                  "A newer sheet makes this one useless."] { text("•  " + s, .systemFont(ofSize: 13), 10) }
        text("\nWhere my safe copies are:  ______________________________", .systemFont(ofSize: 13), 0)
    }
}
