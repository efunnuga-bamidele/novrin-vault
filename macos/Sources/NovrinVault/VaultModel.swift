import AppKit
import Observation
import VaultCore

enum Section: String, CaseIterable, Sendable {
    case all, favourites, soon, deleted, settings
    var title: String { switch self { case .all: "Everything"; case .favourites: "Favourites"; case .soon: "Runs Out"; case .deleted: "Deleted"; case .settings: "Settings" } }
}
/// Tells work on other threads that nobody wants it any more.
final class Flag: @unchecked Sendable {
    private let turn = NSLock()
    private var on = false
    var isOn: Bool { turn.withLock { on } }
    func set() { turn.withLock { on = true } }
}

@MainActor @Observable final class VaultModel {
    enum Phase: Equatable { case fresh, locked(hasRecovery: Bool, hasTouch: Bool), open, trouble(Trouble) }
    struct Toast: Identifiable { let id = UUID(); let text: String }
    /// Something at the top until it is dismissed. `show` are originals that still lie outside.
    struct Message: Identifiable { let id = UUID(); let text: String; var show: [URL] = [] }
    enum Question: Identifiable, Equatable {
        case export(item: ID, file: ID), forever([ID]), password(Why), recovery(RecoveryCode), restore(URL), older(Old), startAnew
        /// What fits only the older of the two main files.
        enum Old: Equatable {
            case password(String), recovery(RecoveryCode)
            var secret: Secret { switch self { case .password(let p): .password(p); case .recovery(let c): .recovery(c) } }
        }
        enum Why: Equatable { case sheet, touch, change }
        var id: String { switch self { case .export(_, let f): "x" + f; case .forever: "forever"; case .password(let w): "p\(w)"; case .recovery: "r"; case .restore: "back"; case .older: "older"; case .startAnew: "anew" } }
    }

    let vault: Vault
    @ObservationIgnored let world: World
    private(set) var phase = Phase.fresh
    private(set) var contents = Contents()
    private(set) var today: Day
    /// The vault was opened with the recovery sheet: a new password comes first.
    private(set) var needsPassword = false
    /// Right after making a vault.
    var offersSheet = false

    var section = Section.all { didSet { if section != oldValue { takeDrafts(); (viewing, editing) = (nil, nil) } } }
    var chosen: ID? { didSet { if chosen != oldValue { takeDrafts(); (viewing, editing) = (nil, nil) } } }
    /// The file that is shown large.
    var viewing: ID?
    /// The item as it was before editing.
    private(set) var editing: Item?
    var query = ""
    var kind: Kind?
    var label: String?
    var wantsSearch = 0

    var question: Question?
    var messages: [Message] = []
    private(set) var toast: Toast?
    private(set) var saveProblem: String?
    /// Something slow that the user waits for.
    private(set) var busy: String?
    private(set) var openProblem: String?
    /// A safe copy or a check that runs, 0 to 1.
    private(set) var progress: Double?
    /// Files being put in.
    private(set) var arriving = 0
    var isLight = false
    /// Things in one vault. Only the tests use fewer.
    @ObservationIgnored var most = Limits.items
    /// Counts up whenever something locks, so that half-typed secrets go too.
    private(set) var locks = 0
    /// Typed in an open form, but not yet part of the item.
    var newCodes = ""
    var newLabel = ""

    @ObservationIgnored private var session = Flag()
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var saved = 0
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private let line = DispatchQueue(label: "org.novrin.vault.saving", qos: .userInitiated)
    /// The last change, encrypted, when it could not be saved before locking.
    @ObservationIgnored private(set) var unsaved: Data?
    @ObservationIgnored private var words: [ID: String] = [:]
    @ObservationIgnored private var hays: [ID: String] = [:]
    private(set) var wordsRead = 0
    @ObservationIgnored private var lastKey = ContinuousClock.now
    /// Without the lock of the folder, two apps could write into each other's vault.
    @ObservationIgnored private var blocked: Trouble?
    @ObservationIgnored private var lastTry = ContinuousClock.now
    /// Exports that are being written. Quitting waits for them, so that no half one stays behind.
    @ObservationIgnored let leaving = DispatchGroup()
    @ObservationIgnored private var seen: (Int, Double?) = (0, nil)
    @ObservationIgnored private var planned: [Day]?
    @ObservationIgnored private var isReading = false
    /// Closes panels of macOS that would stay over a locked vault.
    @ObservationIgnored var onLock: () -> Void = {}

    init(vault v: Vault, world w: World) {
        (vault, world, today) = (v, w, w.today)
        look()
    }
    var isOpen: Bool { phase == .open }
    var settings: Settings { contents.settings }

    private func look() {
        if let b = blocked { phase = .trouble(b); return }
        switch vault.look() {
        case .fresh: phase = .fresh
        case .locked(let r, let t): phase = .locked(hasRecovery: r, hasTouch: t)
        case .trouble(let t): phase = .trouble(t)
        }
    }
    func refuse(_ why: Trouble) { blocked = why; look() }
    func lookAgain() {
        if blocked != nil, (try? vault.claim()) == true { blocked = nil }
        if !isOpen, busy == nil { look() }
    }

    // MARK: Opening and locking

    /// Something slow with keys, on another thread. Nil when it failed or the vault was locked meanwhile.
    /// `inLine`: in turn with saving, so that an older state never comes after a newer one.
    private func slowly<T: Sendable>(_ what: String, inLine: Bool = false, _ body: @escaping @Sendable (Vault) throws -> T) async -> Result<T, any Error>? {
        guard busy == nil else { return nil }
        if let b = blocked { return .failure(b) }
        let mine = session, v = vault
        (busy, openProblem) = (what, nil)
        let r: Result<T, any Error>
        if inLine { r = await withCheckedContinuation { go in line.async { go.resume(returning: Result { try body(v) }) } } } else {
            do { r = .success(try await apart { try body(v) }) } catch { r = .failure(error) }
        }
        busy = nil
        return mine.isOn ? nil : r
    }
    func create(_ password: String, replacing: Bool = false) async {
        guard Password.problem(password) == nil, keepsUnsaved() else { return }
        take(await slowly("Making the vault…") { try $0.create(password: password, replacing: replacing) }, then: { self.offersSheet = true })
    }
    func open(_ s: Secret, evenOlder: Bool = false) async {
        let r = await slowly("Opening…") { try $0.open(s, evenOlder: evenOlder) }
        if case .failure(let e) = r, e as? Trouble == .onlyOlder {
            switch s { case .password(let p): question = .older(.password(p)); case .recovery(let c): question = .older(.recovery(c)); case .key: break }
            return
        }
        if case .recovery = s { take(r, then: { self.needsPassword = true }) } else { take(r) }
    }
    func openWithTouch() async {
        let f = world.fingers
        let r = await slowly("Waiting for Touch ID…") { v in
            let (d, id) = try v.touch()
            return try v.open(.key(try f.unwrap(d, vault: id)))
        }
        if case .failure = r { openProblem = "Touch ID did not open the vault. Use your password."; return }
        take(r)
    }
    private func take(_ r: Result<Vault.Opened, any Error>?, then: () -> Void = {}) {
        switch r {
        case nil: if !isOpen { vault.lock(); look() }
        case .failure(let e):
            look()
            openProblem = switch e as? Trouble { case .wrong: "That is not right. Look at capital letters and the keyboard's language."; case .stopped: nil; default: e.localizedDescription }
        case .success(let o):
            (contents, changes, saved, words, hays, wordsRead, planned) = (o.contents, 0, 0, [:], [:], 0, nil)
            (phase, needsPassword, offersSheet, question, saveProblem) = (.open, false, false, nil, nil)
            (section, chosen, query, kind, label) = (.all, nil, "", nil, nil)
            messages += o.notes.map { Message(text: $0.text) }
            lastKey = .now
            Clip.shared.clearAfter = Double(settings.clearAfter)
            clockChanged()
            if let u = unsaved {
                unsaved = nil
                if let c = vault.unsealed(u) { contents = c; changes += 1; soon() } else {
                    let isKept = (try? vault.setAside(sealed: u)) != nil
                    messages.append(Message(text: "A change could not be saved before the vault locked, and the vault is not the same any more. " + (isKept ? "The change is kept, encrypted, in the vault's folder." : "The change is lost.")))
                 }
            }
            then()
            remind()
            Task { await loadWords(); await readNew() }
        }
    }
    func lock() {
        locks += 1
        // It may hold a password that was typed
        if !isOpen { question = nil }
        guard isOpen || busy != nil else { return }
        var isLost = false
        let what = busy
        // Waits for a sheet or a password that is just being written
        if isOpen, !saveNow() { unsaved = try? vault.sealed(contents); isLost = unsaved == nil }
        session.set()
        session = Flag()
        waiting?.cancel()
        if arriving > 0 { messages = [Message(text: "The vault locked while files were being put in. Look whether all of them are there.")] } else { messages = [] }
        if progress != nil { messages.append(Message(text: "The vault locked before the safe copy or the check was finished.")) }
        if case .recovery(let c) = question {
            // Only what the vault itself says counts. It is slow, and only needed when the sheet was being written
            let works = what != nil && (try? vault.check(.recovery(c))) == true
            messages.append(Message(text: works ? "The new recovery sheet works. Keep it. An earlier one does not work any more." : "The vault locked before the new recovery sheet was finished. The code on it does not work. Throw that sheet away. An earlier sheet still works."))
        }
        if what == Self.changing { messages.append(Message(text: "The vault locked while the password was being changed. Try the new password first, then the old one.")) }
        if isLost { messages.append(Message(text: "Your last changes could not be saved, and could not be kept either. They are lost. The vault is as it was before them.")) }
        onLock()
        vault.lock()
        (newCodes, newLabel) = ("", "")
        (contents, words, hays, chosen, viewing, editing, question, toast) = (Contents(), [:], [:], nil, nil, nil, nil, nil)
        (query, kind, label, needsPassword, offersSheet, arriving, progress, openProblem, isReading) = ("", nil, nil, false, false, 0, nil, nil, false)
        saveProblem = unsaved == nil ? nil : "Your last change is not saved yet. It is kept, encrypted, until you open the vault again. Do not quit before."
        look()
    }
    func used() { lastKey = .now }
    /// Every few seconds.
    func tick(_ now: ContinuousClock.Instant = .now) {
        // Long work holds locking off, but only while it goes on: a server may never answer
        if arriving != seen.0 || progress != seen.1 { seen = (arriving, progress); lastKey = now }
        if !isOpen, unsaved != nil, busy == nil, lastTry.duration(to: now) >= .seconds(10) { lastTry = now; saveUnsaved() }
        if isOpen, lastKey.duration(to: now) >= .seconds(settings.lockAfter * 60) { lock() }
    }
    #if DEBUG
    func pretend(arriving n: Int) { arriving = n }
    #endif
    func clockChanged() { today = world.today }

    // MARK: Changing and saving

    @discardableResult func edit(_ body: (inout Contents) -> Void) -> Bool {
        guard isOpen else { return false }
        // On a copy: the body may look at the model itself
        var c = contents
        body(&c)
        guard c != contents else { return true }
        if c.items.count > most, c.items.count > contents.items.count { messages.append(Message(text: "The vault is full. It holds up to \(most) things.")); return false }
        contents = c
        changes += 1
        soon()
        return true
    }
    func change(_ id: ID, _ body: (inout Item) -> Void) {
        hays[id] = nil
        let now = Int(world.now().timeIntervalSince1970)
        edit { c in if let n = c.items.firstIndex(where: { $0.id == id }) { let old = c.items[n]; body(&c.items[n]); if c.items[n] != old { c.items[n].changed = now } } }
    }
    private func soon() {
        waiting?.cancel()
        waiting = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { _ = await save() } }
    }
    /// True when everything up to now is on the disk.
    @discardableResult func save() async -> Bool {
        guard isOpen else { return false }
        guard changes > saved else { return true }
        let n = changes, c = contents, v = vault, mine = session
        let r = await withCheckedContinuation { go in line.async { go.resume(returning: Result { try v.save(c) }) } }
        if mine.isOn { return false }
        return done(r, n)
    }
    @discardableResult func saveNow() -> Bool {
        guard isOpen else { return saveUnsaved() }
        takeDrafts()
        line.sync {}
        guard changes > saved else { return true }
        return done(Result { try vault.save(contents) }, changes)
    }
    /// The change that was kept when the vault locked. True when there is none any more.
    @discardableResult private func saveUnsaved() -> Bool {
        guard let u = unsaved else { return true }
        guard (try? vault.save(sealed: u)) != nil else { return false }
        (unsaved, saveProblem) = (nil, nil)
        look()
        return true
    }
    /// Before another vault takes the place of this one.
    private func keepsUnsaved() -> Bool {
        if isOpen || saveUnsaved() { return true }
        openProblem = "Your last change is not saved yet, and would be lost. Open the vault first, or quit without it."
        return false
    }
    private func done(_ r: Result<[Vault.Note], any Error>, _ n: Int) -> Bool {
        switch r {
        case .success(let notes):
            saved = max(saved, n)
            saveProblem = nil
            for t in notes.map(\.text) where !messages.contains(where: { $0.text == t }) { messages.append(Message(text: t)) }
            remind()
            return true
        case .failure(let e):
            saveProblem = "Your last changes are not saved. \(e.localizedDescription)"
            waiting?.cancel()
            waiting = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { await save() } }
            return false
        }
    }
    private func remind() {
        let days = Expiry.reminders(contents, after: today)
        if days != planned { planned = days; world.reminders.set(days, zone: world.zone()) }
    }
    func say(_ s: String) {
        let t = Toast(text: s)
        toast = t
        Task { try? await Task.sleep(for: .seconds(4)); if toast?.id == t.id { toast = nil } }
    }
    func copy(_ s: String, _ what: String) {
        Clip.shared.copy(s)
        say("\(what) copied. The clipboard is cleared in \(settings.clearAfter) seconds.")
    }

    // MARK: Items

    func item(_ id: ID?) -> Item? { id.flatMap { i in contents.items.first { $0.id == i } } }
    var labels: [String] { Array(Set(contents.items.filter { $0.deleted == nil }.flatMap(\.labels))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    /// What the list shows.
    var shown: [Item] {
        _ = wordsRead
        return contents.items.filter { i in
            (section == .deleted) == (i.deleted != nil) && (section != .favourites || i.isFavourite) && (kind == nil || i.kind == kind) && (label == nil || i.labels.contains(label!)) && (query.isEmpty || Search.fits(hay(i), query))
        }.sorted { let c = $0.name.localizedStandardCompare($1.name); return c == .orderedSame ? $0.id < $1.id : c == .orderedAscending }
    }
    private func hay(_ i: Item) -> String {
        if let h = hays[i.id] { return h }
        let h = Search.hay(i, words: words)
        hays[i.id] = h
        return h
    }
    var soonList: [Item] { Expiry.soon(contents, today: today, days: settings.remindDays) }
    func new(_ k: Kind) {
        var i = Item(k, now: world.now())
        if section == .favourites { i.isFavourite = true } else if section != .all { section = .all }
        (query, kind, label) = ("", nil, nil)
        guard edit({ $0.items.append(i) }) else { return }
        chosen = i.id
        startEditing()
    }
    private func takeDrafts() {
        guard let e = editing else { return }
        let codes = Code.read(newCodes), l = newLabel
        (newCodes, newLabel) = ("", "")
        if !codes.isEmpty || !l.isEmpty { change(e.id) { $0.codes += codes; if !l.isEmpty { $0.add(label: l) } } }
    }
    func addDrafts() { takeDrafts() }
    func startEditing() { (newCodes, newLabel) = ("", ""); if let i = item(chosen), i.deleted == nil { viewing = nil; editing = i } }
    func stopEditing() { takeDrafts(); editing = nil; Task { await save() } }
    /// Back to how it was before "Edit". Files that were put in or taken out since stay as they are now.
    func takeBack() {
        guard let e = editing else { return }
        (newCodes, newLabel) = ("", "")
        change(e.id) { let f = $0.files; $0 = e; $0.files = f }
        editing = nil
        say("Changes taken back")
    }
    func delete(_ id: ID) {
        let now = Int(world.now().timeIntervalSince1970)
        change(id) { $0.deleted = now; $0.isFavourite = false }
        if chosen == id { chosen = nil }
        say("Moved to Deleted")
    }
    func bringBack(_ id: ID) { change(id) { $0.deleted = nil }; if chosen == id { chosen = nil }; say("Brought back") }
    func deleteForever(_ ids: [ID]) {
        edit { $0.items.removeAll { ids.contains($0.id) && $0.deleted != nil } }
        if let c = chosen, ids.contains(c) { chosen = nil }
        Task { await save() }
    }
    func removeFile(_ file: ID, from id: ID) { change(id) { $0.files.removeAll { $0.id == file } }; if viewing == file { viewing = nil } }

    // MARK: Files in and out

    /// Puts copies of files into the vault: into an item, or each as a new one.
    func put(_ urls: [URL], into target: ID? = nil) async {
        guard isOpen, !urls.isEmpty else { return }
        let mine = session, v = vault
        var good: [URL] = [], last: ID?
        arriving += urls.count
        for u in urls {
            do {
                let (o, form) = try await apart {
                    let ours = u.startAccessingSecurityScopedResource()
                    defer { if ours { u.stopAccessingSecurityScopedResource() } }
                    let d = try Intake.read(u)
                    if mine.isOn { throw Trouble.stopped }
                    return (try v.put(d), Intake.form(of: d))
                }
                if mine.isOn { return }
                let p = Paper(name: u.lastPathComponent, type: form, content: o)
                if let t = target, item(t) != nil { change(t) { $0.files.append(p) }; last = t } else {
                    var i = Item(.document, title: u.deletingPathExtension().lastPathComponent, now: world.now())
                    i.files = [p]
                    guard edit({ $0.items.append(i) }) else { arriving -= 1; continue }
                    last = i.id
                }
                good.append(u)
            } catch {
                if mine.isOn { return }
                messages.append(Message(text: "“\(u.lastPathComponent)” was not put in. \(error.localizedDescription)"))
            }
            arriving -= 1
        }
        guard !good.isEmpty else { return }
        // Only what is on the disk is called done
        let isSafe = await save()
        guard !mine.isOn else { return }
        if target == nil { section = .all; (query, kind, label) = ("", nil, nil); chosen = last }
        if isSafe { messages.append(Message(text: good.count == 1 ? "“\(good[0].lastPathComponent)” is in the vault. The original still lies unprotected where it was. Novrin Vault never deletes it." : "\(good.count) files are in the vault. The originals still lie unprotected where they were. Novrin Vault never deletes them.", show: good)) }
        // Looking for text can take long
        Task { await readNew() }
    }
    func read(_ o: Object) async throws -> Data { let v = vault; return try await apart { try v.get(o) } }
    /// A copy that is no longer protected. The user has agreed to that.
    func export(_ file: ID, of id: ID, to u: URL) async {
        guard let p = item(id)?.files.first(where: { $0.id == file }) else { return }
        let v = vault, mine = session, g = leaving
        g.enter()
        do {
            try await apart { defer { g.leave() }; let d = try v.get(p.content); if mine.isOn { throw Trouble.stopped }; try Disk().write(d, to: u) }
            if !mine.isOn { say("Exported. That copy is not protected.") }
        } catch { if !mine.isOn { messages.append(Message(text: "“\(p.name)” was not exported. \(error.localizedDescription)")) } }
    }
    private func loadWords() async {
        let mine = session, v = vault, all = contents.items.flatMap(\.files).compactMap(\.words)
        guard !all.isEmpty else { return }
        let found = try? await apart {
            var out: [ID: String] = [:]
            for o in all where !mine.isOn { if let d = try? v.get(o) { out[o.id] = String(decoding: d, as: UTF8.self) } }
            return out
        }
        guard !mine.isOn, let found else { return }
        words.merge(found) { $1 }
        hays = [:]
        wordsRead += 1
    }
    /// Looks for text in files that were not read yet, one after the other.
    private func readNew() async {
        guard isOpen, !isReading else { return }
        let mine = session, v = vault
        isReading = true
        while !mine.isOn, let (i, f) = contents.items.lazy.flatMap({ i in i.files.map { (i, $0) } }).first(where: { !$0.1.isRead }) {
            let form = f.type, o = f.content
            let found: (Object, String)? = try? await apart {
                guard form != .other, let p = try? Pages(try v.get(o), form) else { return nil }
                let t = p.words { mine.isOn }
                guard !mine.isOn, !t.isEmpty else { return nil }
                return (try v.put(Data(t.utf8)), t)
            }
            if mine.isOn { return }
            if let (w, t) = found { words[w.id] = t }
            hays[i.id] = nil
            edit { c in
                guard let a = c.items.firstIndex(where: { $0.id == i.id }), let b = c.items[a].files.firstIndex(where: { $0.id == f.id }) else { return }
                (c.items[a].files[b].words, c.items[a].files[b].isRead) = (found?.0, true)
            }
            wordsRead += 1
        }
        isReading = false
    }

    // MARK: Password, sheet, Touch ID, safe copy

    /// Nil when it is right.
    func problem(with password: String) async -> String? {
        guard let r = await slowly("Checking…", { try $0.check(.password(password)) }) else { return "The vault is locked." }
        switch r { case .success(true): return nil; case .success(false): return "That is not your password."; case .failure(let e): return e.localizedDescription }
    }
    private static let changing = "Changing the password…"
    private func settled<T: Sendable>(_ what: String, _ body: @escaping @Sendable (Vault, Contents) throws -> (T, [Vault.Note])) async -> T? {
        guard await save() else { return nil }
        let c = contents
        switch await slowly(what, inLine: true, { try body($0, c) }) {
        case nil: return nil
        case .failure(let e): messages.append(Message(text: "That did not work. \(e.localizedDescription)")); return nil
        case .success(let (t, notes)): messages += notes.map { Message(text: $0.text) }; return t
        }
    }
    @discardableResult func change(password: String, renew: Bool) async -> Bool {
        guard Password.problem(password) == nil, await settled(Self.changing, { (true, try $0.change(password: password, renew: renew, $1)) }) != nil else { return false }
        needsPassword = false
        say(renew ? "New password and new key. Make a new recovery sheet now." : "Your password is changed.")
        return true
    }
    /// Shows a new code. It counts only when the user has it on paper; until then an earlier sheet stays good.
    func makeSheet() { offersSheet = false; question = .recovery(RecoveryCode()) }
    func finishSheet() async {
        guard case .recovery(let c)? = question else { return }
        if await settled("Making the recovery sheet…", { try $0.newRecovery($1, code: c) }) != nil { question = nil; say("The recovery sheet works now") }
    }
    var hasSheet: Bool { _ = contents; _ = busy; return vault.hasRecovery }
    var hasTouch: Bool { _ = busy; return vault.hasTouch }
    func setTouch(_ on: Bool) async {
        let f = world.fingers
        if case .failure(let e) = await slowly(on ? "Switching Touch ID on…" : "Switching Touch ID off…", { v in if on { try v.setTouch { try f.wrap($0, vault: $1) } } else { try v.removeTouch() } }) { messages.append(Message(text: "Touch ID could not be switched. \(e.localizedDescription)")) }
    }
    func setReminders(_ on: Bool) async {
        let mine = session
        if on, await !world.reminders.ask() { if !mine.isOn { messages.append(Message(text: "macOS does not let Novrin Vault remind you. Allow it in System Settings, Notifications.")) }; return }
        if !mine.isOn { edit { $0.settings.reminds = on } }
    }
    func writeCopy(to u: URL) async {
        guard progress == nil else { return }
        guard await save() else { return }
        await working("The safe copy was not made.") { v, stop, tell in try v.writeCopy(to: u, stop: stop, progress: tell) } done: {
            let time = Int(self.world.now().timeIntervalSince1970)
            self.edit { $0.settings.lastCopy = time }
            self.say("Safe copy made and checked")
        }
    }
    /// Opens every file in the vault once.
    func checkAll() async {
        guard progress == nil else { return }
        let all = contents.items.flatMap { i in i.files.flatMap { f in [(f.content, f.name, i.name)] + (f.words.map { [($0, f.name, i.name)] } ?? []) } }
        await working("The check stopped.") { v, stop, tell in
            var bad: [String] = []
            for (n, (o, f, i)) in all.enumerated() {
                if stop() { throw Trouble.stopped }
                autoreleasepool { if (try? v.get(o)) == nil { bad.append("“\(f)” in “\(i)”") } }
                tell(Double(n + 1) / Double(all.count))
            }
            if !bad.isEmpty { throw Trouble.damagedFile("Damaged or missing: \(Array(Set(bad)).sorted().joined(separator: ", ")).") }
        } done: { self.say("All files in the vault are right") }
    }
    private func working(_ bad: String, _ body: @escaping @Sendable (Vault, @Sendable @escaping () -> Bool, @Sendable @escaping (Double) -> Void) throws -> Void, done: () -> Void) async {
        let v = vault, mine = session
        progress = 0
        let tell: @Sendable (Double) -> Void = { p in Task { @MainActor in if !mine.isOn, self.progress != nil { self.progress = p } } }
        do { try await apart { try body(v, { mine.isOn }, tell) }; if mine.isOn { return }; progress = nil; done() } catch {
            if mine.isOn { return }
            progress = nil
            messages.append(Message(text: "\(bad) \(error.localizedDescription)"))
        }
    }
    /// From the start page, the page about damage, or the settings. What was there is set aside whole.
    func restore(from u: URL, _ s: Secret) async {
        if isOpen { takeDrafts(); guard await save() else { return }; lock() }
        guard keepsUnsaved() else { return }
        let mine = session
        let r = await slowly("Bringing the vault back…") { try $0.restore(from: u, s, stop: { mine.isOn }) }
        if case .recovery = s { take(r, then: { self.needsPassword = true }) } else { take(r) }
        if case .success = r { say("The vault is back") }
    }
}
