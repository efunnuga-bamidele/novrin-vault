import NovrinUI
import SwiftUI
import VaultCore

/// Password twice, with a word about it.
struct NewPassword: View {
    let model: VaultModel, button: String
    var needsYes = false
    let go: (String) -> Void
    @State private var one = ""
    @State private var two = ""
    @State private var idea: String?
    @State private var isSure = false
    private var problem: String? { one.isEmpty ? nil : Password.problem(one) ?? (two.isEmpty || one == two ? nil : "The two are not the same.") }
    private var isReady: Bool { !one.isEmpty && Password.problem(one) == nil && one == two && (!needsYes || isSure) && model.busy == nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SecretLine("New password", one, isFirst: true) { one = $0 }.modifier(FieldBox())
            SecretLine("The same again", two, enter: { if isReady { go(one) } }) { two = $0 }.modifier(FieldBox())
            if let p = problem { Hint(text: p) } else { Note("Best are four or more words that have nothing to do with each other. Use it nowhere else.") }
            if let i = idea {
                Text(verbatim: i).font(.system(size: 17, weight: .medium, design: .monospaced)).accessibilityLabel("Suggestion: \(i)")
                Note("Write it down before you go on. It is random and is not kept anywhere.")
                Button("Use It") { (one, two) = (i, i) }.modifier(PaneButton())
            } else { Button("Suggest One") { idea = Password.suggestion() }.modifier(PaneButton()) }
            if needsYes {
                Toggle(isOn: $isSure) { Text("I understand: without the password or the recovery sheet nobody can open the vault. There is no other way in.").font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true) }.toggleStyle(.checkbox).padding(.top, 4)
            }
            Button(button) { go(one) }.buttonStyle(MainButton()).disabled(!isReady)
        }
    }
}
struct Busy: View {
    let text: String
    var body: some View { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(verbatim: text).font(.system(size: 13, weight: .medium)) }.accessibilityElement(children: .combine) }
}
/// Before there is a vault.
struct FreshPage: View {
    let model: VaultModel, files: Files
    var body: some View {
        SteadyScroll(most: 900) { _ in
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 14) {
                    EmblemView(.app).frame(width: 130, height: 130)
                    Text("Novrin Vault").font(.system(size: 38, weight: .light)).accessibilityAddTraits(.isHeader)
                    Text("One encrypted place for IDs, contracts and recovery codes.").font(.system(size: 17, weight: .light)).foregroundStyle(Tone.secondary)
                    ForEach(["Everything stays on this Mac. The app never uses the internet.", "Names, contents and the list itself are encrypted.", "It cannot help against a harmful program that runs while the vault is open.", "No outside expert has checked it yet. Keep your originals and a safe copy."], id: \.self) { t in
                        HStack(alignment: .firstTextBaseline, spacing: 10) { Image(systemName: "circle.fill").font(.system(size: 5)).accessibilityHidden(true); Text(t).font(.system(size: 13.5)) }
                    }
                    Button("Bring Back a Safe Copy…") { files.pickCopy() }.buttonStyle(.chip).padding(.top, 6)
                }
                .frame(maxWidth: 380, alignment: .leading)
                Pane(title: "Make your vault") {
                    NewPassword(model: model, button: "Make the Vault", needsYes: true) { p in Task { await model.create(p) } }
                    if let b = model.busy { Busy(text: b) }
                    if let e = model.openProblem { Hint(text: e) }
                }
            }
            .padding(.top, 20)
        }
    }
}
struct LockPage: View {
    let model: VaultModel, files: Files
    let hasRecovery: Bool, hasTouch: Bool
    @State private var password = ""
    @State private var code = ""
    @State private var usesSheet = false
    private func go() {
        guard model.busy == nil else { return }
        if usesSheet {
            guard let c = RecoveryCode(typed: code) else { return }
            Task { await model.open(.recovery(c)); if model.isOpen { code = "" } }
        } else if !password.isEmpty { let p = password; password = ""; Task { await model.open(.password(p)) } }
    }
    var body: some View {
        VStack(spacing: 18) {
            EmblemView(.app).frame(width: 150, height: 150)
            Text("Your vault is locked").font(.system(size: 28, weight: .light)).accessibilityAddTraits(.isHeader)
            Pane {
                if usesSheet {
                    Line("Recovery code", code, example: "XXXX-XXXX-…", isMono: true, isFirst: true, enter: go) { code = $0 }.modifier(FieldBox())
                    if code.filter({ !$0.isWhitespace && $0 != "-" }).count >= 36, RecoveryCode(typed: code) == nil { Hint(text: "There is a typing mistake in the code.") } else { Note("The 36 letters and digits from your sheet.") }
                } else { SecretLine("Password", password, isFirst: true, enter: go) { password = $0 }.modifier(FieldBox()) }
                HStack(spacing: 8) {
                    Button("Open", action: go).buttonStyle(MainButton()).disabled(model.busy != nil || (usesSheet ? RecoveryCode(typed: code) == nil : password.isEmpty))
                    if hasTouch, !usesSheet { Button("Use Touch ID") { Task { await model.openWithTouch() } }.modifier(PaneButton()).disabled(model.busy != nil) }
                    if let b = model.busy { Busy(text: b) }
                }
                if let e = model.openProblem { Hint(text: e) }
            }
            .frame(width: 440)
            HStack(spacing: 8) {
                if hasRecovery { Button(usesSheet ? "Use the Password" : "Use the Recovery Sheet") { usesSheet.toggle(); code = "" }.buttonStyle(.chip) }
                Button("Bring Back a Safe Copy…") { files.pickCopy() }.buttonStyle(.chip)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct TroublePage: View {
    let model: VaultModel, files: Files, trouble: Trouble
    private var text: (String, String) {
        switch trouble {
        case .newer: ("This vault is from a newer version", "A newer Novrin Vault wrote it. It was left as it is. Get the newest version of the app to open it.")
        case .missing: ("The vault's main files are missing", "Files of a vault are there, but the two files that hold its list and keys are not. Without them nothing can be opened. If you have a safe copy or a backup of the folder, bring it back.")
        case .damaged: ("The vault is damaged", "Both of its main files are damaged. They were left as they are. If you have a safe copy or a backup of the folder, bring it back.")
        default: ("The vault cannot be read", trouble.localizedDescription + " It was left as it is.")
        }
    }
    var body: some View {
        Scroll(title: text.0) {
            Pane {
                Hint(text: text.1)
                HStack(spacing: 8) {
                    Button("Bring Back a Safe Copy…") { files.pickCopy() }
                    Button("Try Again") { model.lookAgain() }
                    Button("Show in Finder") { files.show([model.vault.folder]) }
                }.modifier(PaneButton())
                if let b = model.busy { Busy(text: b) }
                if let e = model.openProblem { Hint(text: e) }
            }
            if trouble != .newer { Pane(title: "Or begin again") { Note("The old vault is kept whole beside the new one, under another name."); Button("Make a New, Empty Vault…") { model.question = .startAnew }.modifier(PaneButton()) } }
        }
    }
}
/// After opening with the recovery sheet.
struct NeedPasswordPage: View {
    let model: VaultModel
    var body: some View {
        Scroll(title: "Set a new password", note: "You opened the vault with the recovery sheet.") {
            Pane { NewPassword(model: model, button: "Set the Password") { p in Task { await model.change(password: p, renew: false) } }; if let b = model.busy { Busy(text: b) } }.frame(maxWidth: 520)
        }
    }
}
struct OfferSheetPage: View {
    let model: VaultModel
    var body: some View {
        Scroll(title: "Your vault is ready", note: "One more thing before you fill it.") {
            Pane(title: "The recovery sheet") {
                Text("If you forget the password, a sheet of paper with a code is the only other way in. Print it, or write the code down, and keep it in a safe place.").font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) { Button("Make the Sheet") { Task { await model.makeSheet() } }.buttonStyle(MainButton()); Button("Later") { model.offersSheet = false }.modifier(PaneButton()) }
                if let b = model.busy { Busy(text: b) }
            }.frame(maxWidth: 560)
        }
    }
}
struct SoonPage: View {
    let model: VaultModel
    @Environment(\.skin) private var skin
    var body: some View {
        let all = model.soonList
        Scroll(title: "Runs Out", note: all.isEmpty ? "Nothing runs out within \(model.settings.remindDays) days." : "Within \(model.settings.remindDays) days, or already past.") {
            if !all.isEmpty {
                Pane {
                    LazyVStack(spacing: 2) {
                        ForEach(all) { i in
                            let n = i.expires!.since(model.today)
                            Button { model.section = .all; (model.query, model.kind, model.label) = ("", nil, nil); model.chosen = i.id } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: i.kind.icon).frame(width: 24).foregroundStyle(skin.soft).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) { Text(verbatim: i.name).font(.system(size: 14, weight: .medium)).lineLimit(1); Text(verbatim: i.kind.title).font(.system(size: 12)).foregroundStyle(skin.soft) }
                                    Spacer()
                                    Text(verbatim: words(i.expires!)).font(.system(size: 13)).monospacedDigit().foregroundStyle(skin.soft)
                                    Pill(text: left(n), isBad: n <= 7)
                                }.padding(.vertical, 7).contentShape(.rect)
                            }.buttonStyle(.plain).accessibilityLabel("\(i.name), \(left(n))")
                        }
                    }
                }
            }
            Text("Reminders can be switched on in Settings. They never say what runs out.").font(.system(size: 12.5)).foregroundStyle(Tone.secondary)
        }
    }
}
struct SettingsPage: View {
    let model: VaultModel, files: Files
    private func set(_ body: (inout Settings) -> Void) { model.edit { body(&$0.settings) } }
    private func span(_ m: Int) -> String { m == 1 ? "1 minute" : m == 60 ? "1 hour" : "\(m) minutes" }
    var body: some View {
        let s = model.settings
        Scroll(title: "Settings") {
            Pane(title: "Locking") {
                SettingLine(title: "Lock after", note: "Without a key or click. It also locks when the Mac sleeps, the screen locks or the screen saver starts.") { Choice("Lock after", Settings.locks.map { ($0, span($0)) }, s.lockAfter) { n in set { $0.lockAfter = n } }.frame(width: 130) }
                SettingLine(title: "Clear the clipboard after", note: "Only what you copied here, and only if nothing else was copied since.") { Choice("Clear the clipboard after", Settings.clears.map { ($0, "\($0) seconds") }, s.clearAfter) { n in Clip.shared.clearAfter = Double(n); set { $0.clearAfter = n } }.frame(width: 130) }
                if model.world.fingers.isThere || model.hasTouch {
                    SettingLine(title: "Open with Touch ID", note: "Every finger registered on this Mac now can then open the vault. The password still works.") {
                        Toggle("Open with Touch ID", isOn: Binding { model.hasTouch } set: { on in if on { model.question = .password(.touch) } else { Task { await model.setTouch(false) } } }).labelsHidden().toggleStyle(.switch)
                    }
                }
            }
            Pane(title: "Getting in") {
                SettingLine(title: "Password") { Button("Change…") { model.question = .password(.change) }.modifier(PaneButton()).accessibilityLabel("Change the password") }
                SettingLine(title: "Recovery sheet", note: model.hasSheet ? "There is a sheet. A new one makes it useless." : "There is none. Without it, a forgotten password means that everything is lost.") { Button(model.hasSheet ? "Make a New One…" : "Make One…") { model.question = .password(.sheet) }.modifier(PaneButton()).accessibilityLabel("Make a recovery sheet") }
            }
            Pane(title: "Safe copy") {
                SettingLine(title: "The whole vault in one encrypted file", note: s.lastCopy.map { "The last one was made on \(words(Day(Date(timeIntervalSince1970: Double($0)), in: model.world.zone())))." } ?? "You have not made one yet. If this disk breaks, everything is lost.") { Button("Make a Copy…") { files.saveCopy() }.modifier(PaneButton()).disabled(model.progress != nil) }
                Note("It opens with the password and the recovery sheet of today, also after you change them here. Keep it on another disk.")
                SettingLine(title: "Bring one back", note: "It takes the place of this vault. This one is kept beside it.") { Button("Choose…") { files.pickCopy() }.modifier(PaneButton()).accessibilityLabel("Bring back a safe copy") }
                SettingLine(title: "Check all files in the vault") { Button("Check") { Task { await model.checkAll() } }.modifier(PaneButton()).disabled(model.progress != nil) }
                if let p = model.progress { ProgressView(value: p).accessibilityLabel("Progress") }
                ForEach(model.vault.earlierVaults, id: \.self) { u in SettingLine(title: u.lastPathComponent, note: "An earlier vault, still encrypted. Delete it in the Finder when you are sure.") { Button("Show in Finder") { files.show([u]) }.modifier(PaneButton()) } }
            }
            Pane(title: "Reminders") {
                SettingLine(title: "Show what runs out within") { Choice("Show what runs out within", Settings.days.map { ($0, "\($0) days") }, s.remindDays) { n in set { $0.remindDays = n } }.frame(width: 130) }
                SettingLine(title: "Remind me", note: "That many days before, and a week before. The text only says that something runs out. macOS keeps the days outside the vault.") { Toggle("Remind me", isOn: Binding { s.reminds } set: { on in Task { await model.setReminders(on) } }).labelsHidden().toggleStyle(.switch) }
            }
            Pane(title: "What you should know") {
                ForEach(["No outside security expert has checked this app.", "A harmful program that runs while the vault is open can read everything. So can anybody at your open Mac.", "The window asks macOS to keep it out of screenshots and screen sharing. That is not certain: newer programs can ignore it, and a camera always can.", "Files you put in are copies. The originals still lie where they were, unprotected.", "Deleted things may still be in older backups of this Mac and in safe copies."], id: \.self) { Note("•  " + $0) }
            }
        }
    }
}
