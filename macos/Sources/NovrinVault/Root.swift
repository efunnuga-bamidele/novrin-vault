import NovrinUI
import SwiftUI
import VaultCore

struct RootView: View {
    @Bindable var model: VaultModel
    let files: Files
    @State private var width = 1200.0
    private static let sections = Section.allCases.map { AppSection($0.rawValue, $0.title, emblem: $0.emblem, palette: $0.palette, atBottom: $0 == .settings) }
    var body: some View {
        ZStack {
            if model.isOpen, !model.needsPassword, !model.offersSheet {
                Shell(Self.sections, current: Binding { model.section.rawValue } set: { model.section = Section(rawValue: $0) ?? .all }, compact: width < 1150) { id in
                    top { switch Section(rawValue: id) ?? .all { case .all, .favourites, .deleted: ItemsPage(model: model, files: files); case .soon: SoonPage(model: model); case .settings: SettingsPage(model: model, files: files) } }
                }
            } else {
                ZStack {
                    Backdrop(.blue)
                    top {
                        switch model.phase {
                        case .fresh: FreshPage(model: model, files: files).id(model.locks)
                        case .locked(let r, let t): LockPage(model: model, files: files, hasRecovery: r, hasTouch: t).id(model.locks)
                        case .trouble(let t): TroublePage(model: model, files: files, trouble: t)
                        case .open: if model.needsPassword { NeedPasswordPage(model: model) } else { OfferSheetPage(model: model) }
                        }
                    }.padding(.top, 44)
                }
                .ignoresSafeArea().foregroundStyle(.white).tint(Palette.blue.bright).environment(\.palette, .blue).environment(\.colorScheme, .dark)
            }
            if let q = model.question { QuestionView(model: model, files: files, question: q).id(q.id) }
        }
        .overlay(alignment: .bottom) { if let t = model.toast { Text(verbatim: t.text).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 18).frame(minHeight: 38).background(Color(hex: 0x1A1730), in: .capsule).overlay(Capsule().strokeBorder(.white.opacity(0.25))).shadow(color: .black.opacity(0.35), radius: 14, y: 5).padding(.bottom, 18).padding(.horizontal, 40) } }
        .environment(\.skin, model.isLight ? .light : .dark)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
    private func top(@ViewBuilder _ page: () -> some View) -> some View {
        VStack(spacing: 10) {
            if let p = model.saveProblem { Banner(text: p) }
            ForEach(model.messages.suffix(3)) { m in
                Banner(text: m.text, show: m.show.isEmpty ? nil : { files.show(m.show) }) { model.messages.removeAll { $0.id == m.id } }
            }
            page().frame(maxHeight: .infinity)
        }
    }
}
/// A question inside the window, not in a window of its own: so it is kept out of screen sharing like the rest, and is gone when the vault locks.
private struct QuestionView: View {
    let model: VaultModel, files: Files, question: VaultModel.Question
    @State private var password = ""
    @State private var code = ""
    @State private var usesSheet = false
    @State private var problem: String?
    @State private var isRight = false
    @State private var renews = false
    @State private var hasIt = false
    @Environment(\.skin) private var skin
    private func close() { model.question = nil }
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().contentShape(.rect).accessibilityHidden(true)
            ScrollView {
                Pane { content }.frame(width: 480).compositingGroup().shadow(color: .black.opacity(0.5), radius: 30, y: 12).padding(.vertical, 40).frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center)
        }
        // Dark glass over a dark window cannot be read
        .background { if !skin.isLight { Color(hex: 0x15132B).opacity(0.75).ignoresSafeArea() } }
        .environment(\.palette, .blue).accessibilityAddTraits(.isModal).onExitCommand { if model.busy == nil, !isSheet { close() } }
    }
    private var isSheet: Bool { if case .recovery = question { true } else { false } }
    private func head(_ s: String) -> some View { Text(verbatim: s).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader) }
    private func text(_ s: String) -> some View { Text(verbatim: s).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true) }
    private func buttons(_ go: String, isReady: Bool = true, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 8) { Button(go, action: run).buttonStyle(MainButton()).disabled(!isReady || model.busy != nil); Button("Cancel", action: close).modifier(PaneButton()).disabled(model.busy != nil); if let b = model.busy { Busy(text: b) } }.padding(.top, 4)
    }
    @ViewBuilder private var content: some View {
        switch question {
        case .export(let i, let f):
            head("This copy will not be protected")
            text("“\(model.item(i)?.files.first { $0.id == f }?.name ?? "The file")” is written without encryption to the place you choose. Everybody who can use this Mac, that disk or its backups can read it.")
            buttons("Choose a Place…") { close(); files.export(item: i, file: f) }
        case .forever(let ids):
            head(ids.count == 1 ? "Delete “\(model.item(ids[0])?.name ?? "")” for ever?" : "Delete \(ids.count) things for ever?")
            text("This cannot be undone. They may still be in older safe copies and backups of this Mac.")
            buttons("Delete for Ever") { close(); model.deleteForever(ids) }
        case .startAnew:
            head("Make a new, empty vault")
            text("The old vault is kept whole beside it, under another name.")
            NewPassword(model: model, button: "Make the Vault", needsYes: true) { p in Task { await model.create(p, replacing: true) } }
            Button("Cancel", action: close).modifier(PaneButton())
            if let b = model.busy { Busy(text: b) }
        case .older(let o):
            let what = if case .password = o { "password" } else { "recovery code" }
            head("This \(what) fits only an older state")
            text("The vault has two main files, and they do not belong together: the newer one does not open with this \(what), the older one does. Perhaps you changed it; then cancel and use the new one. Or a program put an old file back.\n\nIf you go on, you see the older state. The newer file is kept.")
            buttons("Open the Older State") { close(); Task { await model.open(o.secret, evenOlder: true) } }
        case .password(let why): isRight ? AnyView(change) : AnyView(ask(why))
        case .recovery(let c):
            head("Your recovery sheet")
            text("This code opens the vault without the password. It is shown only now. Print it or write it down, and keep it away from this Mac. It works as soon as you press Done; until then an earlier sheet stays good.")
            Text(verbatim: { let g = c.text.split(separator: "-"); return stride(from: 0, to: 9, by: 3).map { g[$0..<$0 + 3].joined(separator: " – ") }.joined(separator: "\n") }()).font(.system(size: 21, weight: .medium, design: .monospaced)).lineSpacing(6).frame(maxWidth: .infinity).padding(.vertical, 8).accessibilityLabel("Recovery code: \(c.text)")
            Button("Print…") { files.printSheet(c) }.modifier(PaneButton())
            Note("macOS keeps a printed page on the disk for a while. A printer in an office may keep it too. If that worries you, write the code down by hand.")
            Toggle("I have the code on paper", isOn: $hasIt).toggleStyle(.checkbox)
            buttons("Done", isReady: hasIt) { Task { await model.finishSheet() } }
        case .restore(let u):
            head("Bring back “\(u.lastPathComponent)”")
            text(model.phase == .fresh ? "It opens with the password from the day it was made." : "It opens with the password from the day it was made, and takes the place of the vault that is here now. That one is kept beside it.")
            if usesSheet { Line("Recovery code", code, example: "XXXX-XXXX-…", isMono: true, isFirst: true) { code = $0 }.modifier(FieldBox()) } else { SecretLine("Password of the copy", password, isFirst: true) { password = $0 }.modifier(FieldBox()) }
            Button(usesSheet ? "Use the Password" : "Use the Recovery Sheet") { usesSheet.toggle() }.modifier(PaneButton())
            if let e = model.openProblem { Hint(text: e) }
            buttons("Bring It Back", isReady: usesSheet ? RecoveryCode(typed: code) != nil : !password.isEmpty) {
                let s: Secret = usesSheet ? .recovery(RecoveryCode(typed: code)!) : .password(password)
                Task { await model.restore(from: u, s); if !model.isOpen { model.question = .restore(u) } }
            }
        }
    }
    @ViewBuilder private func ask(_ why: VaultModel.Question.Why) -> some View {
        let go = {
            let p = password
            Task {
                problem = await model.problem(with: p)
                guard problem == nil, model.isOpen else { return }
                switch why { case .change: isRight = true; case .sheet: model.makeSheet(); case .touch: close(); await model.setTouch(true) }
            }
        }
        head("Your password, please")
        text(why == .change ? "First the one that you use now." : why == .sheet ? "A sheet that you made before stops working." : "Then Touch ID can open the vault, too.")
        SecretLine("Password", password, isFirst: true, enter: { if !password.isEmpty, model.busy == nil { _ = go() } }) { password = $0 }.modifier(FieldBox())
        if let p = problem { Hint(text: p) }
        buttons("Go On", isReady: !password.isEmpty) { _ = go() }
    }
    @ViewBuilder private var change: some View {
        head("Your new password")
        Toggle(isOn: $renews) { Text("Also make a new key, because somebody may know the old password. The recovery sheet and Touch ID then have to be made again.").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) }.toggleStyle(.checkbox)
        NewPassword(model: model, button: "Change It") { p in Task { if await model.change(password: p, renew: renews) { close() } } }
        Note("Safe copies that you made before still open with the old password.")
        Button("Cancel", action: close).modifier(PaneButton()).disabled(model.busy != nil)
        if let b = model.busy { Busy(text: b) }
    }
}
