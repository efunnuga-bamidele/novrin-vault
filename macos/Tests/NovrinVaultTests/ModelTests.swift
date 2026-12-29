import AppKit
import Testing
@testable import NovrinVault
@testable import VaultCore

private let right = "a lamp in the harbour 9", other = "quiet otters read maps 4"

/// The app's side of the promises. A clipboard, fingers and reminders of its own; nothing real is touched.
@MainActor final class Bench {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("novrin-vault-model-\(UUID().uuidString)", isDirectory: true)
    let board = NSPasteboard(name: .init("org.novrin.vault.test.\(UUID().uuidString)")), reminders = PretendReminders()
    lazy var world = World(now: { Date(timeIntervalSince1970: 1_798_500_000) }, zone: { TimeZone(identifier: "UTC")! }, rounds: 10_000, fingers: PretendFingers(), reminders: reminders)
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    func model(_ name: String = "home") -> VaultModel { VaultModel(vault: Vault(home: url.appendingPathComponent(name), rounds: 10_000, now: world.now), world: world) }
    func opened() async -> VaultModel { let m = model(); await m.create(right); m.offersSheet = false; return m }
    /// What somebody else would find who opens the folder.
    func disk(_ password: String = right) throws -> Contents {
        // On a copy, since opening also tidies the folder while the app may be saving
        let from = url.appendingPathComponent("home/Vault"), v = Vault(home: url.appendingPathComponent("reader-\(UUID().uuidString)"), rounds: 10_000)
        defer { v.lock() }
        try FileManager.default.createDirectory(at: v.folder, withIntermediateDirectories: true)
        for n in ["main.nvault", "second.nvault"] { try FileManager.default.copyItem(at: from.appendingPathComponent(n), to: v.folder.appendingPathComponent(n)) }
        return try v.open(.password(password)).contents
    }
    func file(_ name: String, _ d: Data) -> URL { let u = url.appendingPathComponent(name); try! d.write(to: u); return u }
    func freeze(_ m: VaultModel, _ on: Bool) { try! FileManager.default.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: m.vault.folder.path) }
    func end() { board.releaseGlobally(); try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.appendingPathComponent("home/Vault").path); try? FileManager.default.removeItem(at: url) }
}
@MainActor private func wait(_ s: Double = 30, _ check: () -> Bool) async -> Bool {
    let end = Date.now + s
    while Date.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return check()
}

@MainActor @Suite struct ClipTests {
    @Test func clearsOnlyItsOwn() async {
        let b = Bench(), c = Clip(b.board)
        defer { b.end() }
        c.clearAfter = 0.05
        c.copy("7hq2-kd93")
        #expect(b.board.string(forType: .string) == "7hq2-kd93")
        #expect(b.board.types?.contains(Clip.concealed) == true && b.board.types?.contains(Clip.transient) == true)
        #expect(await wait { b.board.string(forType: .string) == nil })
        c.copy("m4tt-0pzx")
        b.board.clearContents()
        b.board.setString("from another program", forType: .string)
        try? await Task.sleep(for: .milliseconds(200))
        c.clear()
        #expect(b.board.string(forType: .string) == "from another program")
    }
    @Test func aSecondCopyGetsItsWholeTime() async {
        let b = Bench(), c = Clip(b.board)
        defer { b.end() }
        c.clearAfter = 0.05
        c.copy("one")
        c.clearAfter = 3600
        c.copy("two")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(b.board.string(forType: .string) == "two")
        c.clear()
        #expect(b.board.string(forType: .string) == nil)
    }
}

@MainActor @Suite struct ModelTests {
    @Test func lockingLeavesNothingBehind() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        var closed = 0
        m.onLock = { closed += 1 }
        m.new(.codes)
        m.change(m.chosen!) { $0.title = "Mail"; $0.codes = [Code("7hq2-kd93")] }
        (m.query, m.question, m.label) = ("mail", .forever([m.chosen!]), "x")
        m.lock()
        #expect(m.phase == .locked(hasRecovery: false, hasTouch: false) && closed == 1)
        #expect(m.contents == Contents() && m.chosen == nil && m.editing == nil && m.question == nil && m.query == "" && m.label == nil && m.messages.isEmpty)
        #expect(!m.vault.isOpen && m.unsaved == nil)
        // The last change was saved first
        #expect(try b.disk().items.first?.codes.first?.text == "7hq2-kd93")
        m.edit { $0.items = [] }
        #expect(m.contents == Contents())
        await m.open(.password(other))
        #expect(!m.isOpen && m.openProblem != nil)
        await m.open(.password(right))
        #expect(m.isOpen && m.contents.items.count == 1 && m.openProblem == nil)
        m.lock()
    }
    @Test func locksWhenNobodyIsThere() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.used()
        m.tick(.now + .seconds(280))
        #expect(m.isOpen)
        m.tick(.now + .seconds(301))
        #expect(!m.isOpen)
    }
    @Test func aChangeThatCouldNotBeSavedIsKeptSealed() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        b.freeze(m, true)
        m.new(.note)
        m.change(m.chosen!) { $0.title = "Zanzibar" }
        #expect(await !m.save())
        #expect(m.saveProblem != nil)
        m.lock()
        let u = try #require(m.unsaved)
        #expect(!m.saveNow() && m.saveProblem != nil && u.range(of: Data("Zanzibar".utf8)) == nil)
        b.freeze(m, false)
        await m.open(.password(right))
        #expect(m.contents.items.first?.title == "Zanzibar" && m.unsaved == nil)
        #expect(await m.save())
        #expect(try b.disk().items.first?.title == "Zanzibar")
        m.lock()
    }
    /// Found by the review: the file itself was deleted at the next opening.
    @Test func aFileOfAnUnsavedChangeSurvivesLocking() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        await m.put([b.file("first.bin", Data([1]))])
        b.freeze(m, true)
        await m.put([b.file("late.bin", Data("late".utf8))])
        #expect(m.contents.items.count == 2)
        m.lock()
        #expect(m.unsaved != nil)
        b.freeze(m, false)
        await m.open(.password(right))
        let i = try #require(m.contents.items.first { $0.title == "late" })
        #expect(try await m.read(i.files[0].content) == Data("late".utf8))
        await m.save()
        #expect(try await m.read(i.files[0].content) == Data("late".utf8))
        m.lock()
    }
    @Test func aKeptChangeIsSavedWithoutOpening() async throws {
        let b = Bench(), m = await b.opened(), u = b.url.appendingPathComponent("copy.novrinvault")
        defer { b.end() }
        await m.writeCopy(to: u)
        await m.save()
        b.freeze(m, true)
        await m.put([b.file("late.bin", Data("late".utf8))])
        m.lock()
        m.tick(.now + .seconds(20))
        #expect(m.unsaved != nil && m.saveProblem != nil)
        // Another vault does not take its place meanwhile
        await m.restore(from: u, .password(right))
        #expect(!m.isOpen && m.unsaved != nil && m.openProblem != nil)
        b.freeze(m, false)
        m.tick(.now + .seconds(40))
        #expect(m.unsaved == nil && m.saveProblem == nil)
        await m.open(.password(right))
        #expect(m.contents.items.map(\.title) == ["late"] && m.messages.isEmpty)
        #expect(try await m.read(m.contents.items[0].files[0].content) == Data("late".utf8))
        m.lock()
    }
    @Test(arguments: ["stop", "lock", "quit", "other", "section"]) func halfTypedCodesAreKept(_ how: String) async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.new(.codes)
        (m.newCodes, m.newLabel) = ("7hq2-kd93\nm4tt-0pzx", "Mail")
        switch how { case "stop": m.stopEditing(); case "lock": m.lock(); case "quit": #expect(m.saveNow()); case "other": m.chosen = nil; default: m.section = .settings }
        #expect(m.newCodes == "" && m.newLabel == "")
        #expect(await wait { let i = try? b.disk().items.first; return i?.codes.map(\.text) == ["7hq2-kd93", "m4tt-0pzx"] && i?.labels == ["Mail"] })
        m.lock()
    }
    @Test func anUnfinishedSheetLeavesTheOldOneGood() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.makeSheet()
        guard case .recovery(let old)? = m.question else { Issue.record("no sheet"); return }
        await m.finishSheet()
        m.makeSheet()
        guard case .recovery(let new)? = m.question else { Issue.record("no sheet"); return }
        m.lock()
        #expect(m.messages.contains { $0.text.contains("does not work") })
        await m.open(.recovery(new))
        #expect(!m.isOpen)
        await m.open(.recovery(old))
        #expect(m.isOpen)
        m.lock()
    }
    /// Found by the second review: it told the user to throw the only good sheet away.
    @Test func lockingWhileTheSheetIsWritten() async {
        let b = Bench(), m = VaultModel(vault: Vault(home: b.url.appendingPathComponent("home"), rounds: 600_000), world: b.world)
        defer { b.end() }
        await m.create(right)
        m.makeSheet()
        guard case .recovery(let c)? = m.question else { Issue.record("no sheet"); return }
        let t = Task { await m.finishSheet() }
        #expect(await wait { m.busy != nil })
        m.lock()
        await t.value
        let saysGood = m.messages.contains { $0.text.contains("sheet works") }, saysBad = m.messages.contains { $0.text.contains("does not work.") }
        await m.open(.recovery(c))
        #expect(m.isOpen && saysGood && !saysBad)
        m.lock()
    }
    @Test func aFullVaultClaimsNothing() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.most = 1
        await m.put([b.file("in.bin", Data([1])), b.file("out.bin", Data([2]))])
        #expect(m.contents.items.map(\.title) == ["in"] && m.arriving == 0)
        #expect(m.messages.contains { $0.text.contains("full") } && !m.messages.contains { $0.text.contains("out.bin") || $0.text.contains("2 files") })
        m.lock()
    }
    /// Somebody puts in another state of the vault while a change waits.
    @Test(arguments: [false, true]) func aKeptChangeNeverGoesOverAStranger(_ opens: Bool) async throws {
        let b = Bench(), m = await b.opened(), f = b.url.appendingPathComponent("twin")
        defer { b.end() }
        try FileManager.default.copyItem(at: m.vault.home, to: f)
        let twin = b.model("twin")
        m.new(.note); m.change(m.chosen!) { $0.title = "first" }
        #expect(await m.save())
        await twin.open(.password(right))
        twin.new(.note); twin.change(twin.chosen!) { $0.title = "stranger" }
        #expect(await twin.save())
        twin.lock()
        b.freeze(m, true)
        await m.put([b.file("mine.bin", Data("mine".utf8))])
        m.lock()
        b.freeze(m, false)
        for (a, c) in [(twin.vault.mainFile, m.vault.mainFile), (twin.vault.secondFile, m.vault.secondFile)] { try Data(contentsOf: a).write(to: c) }
        let bytes = try Data(contentsOf: m.vault.mainFile)
        m.tick(.now + .seconds(20))
        #expect(try Data(contentsOf: m.vault.mainFile) == bytes && m.unsaved != nil)
        guard opens else { return }
        await m.open(.password(right))
        #expect(m.contents.items.map(\.title) == ["stranger"] && m.unsaved == nil && m.messages.contains { $0.text.contains("kept, encrypted") })
        await m.save()
        m.lock()
        // The kept file opens in place of the main files, with what was put in
        let names = try FileManager.default.contentsOfDirectory(atPath: m.vault.folder.path), kept = try #require(names.first { $0.hasPrefix("change set aside") })
        for u in [m.vault.mainFile, m.vault.secondFile] { try FileManager.default.removeItem(at: u) }
        try FileManager.default.copyItem(at: m.vault.folder.appendingPathComponent(kept), to: m.vault.mainFile)
        await m.open(.password(right))
        let i = try #require(m.contents.items.first { $0.title == "mine" })
        #expect(try await m.read(i.files[0].content) == Data("mine".utf8))
        m.lock()
    }
    @Test func workThatHangsDoesNotKeepItOpen() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.pretend(arriving: 1)
        m.tick()
        m.tick(.now + .seconds(299))
        #expect(m.isOpen)
        m.tick(.now + .seconds(301))
        #expect(!m.isOpen)
    }
    @Test func anUnreadableMainFileIsNoObstacle() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.new(.note)
        await m.save()
        m.lock()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: m.vault.mainFile.path)
        m.lookAgain()
        await m.open(.password(right))
        #expect(m.isOpen && m.contents.items.count == 1 && !m.messages.isEmpty)
        m.change(m.contents.items[0].id) { $0.title = "goes on" }
        #expect(await m.save())
        #expect(try b.disk().items.first?.title == "goes on")
        m.lock()
        // Both: nothing is written
        for u in [m.vault.mainFile, m.vault.secondFile] { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: u.path) }
        m.lookAgain()
        if case .trouble(.unreadable) = m.phase {} else { Issue.record("\(m.phase)") }
    }
    @Test func lockingAlsoClearsAQuestionWithAPassword() async throws {
        let b = Bench(), m = await b.opened(), old = b.url.appendingPathComponent("old")
        defer { b.end() }
        try FileManager.default.copyItem(at: m.vault.secondFile, to: old)
        #expect(await m.change(password: other, renew: false))
        m.lock()
        _ = try FileManager.default.replaceItemAt(m.vault.secondFile, withItemAt: old)
        await m.open(.password(right))
        #expect(m.question == .older(.password(right)))
        m.lock()
        #expect(m.question == nil)
        await m.open(.password(other))
        #expect(m.isOpen)
        m.lock()
    }
    @Test func withoutTheLockOfTheFolderNothingIsWritten() async {
        let b = Bench(), m = b.model()
        defer { b.end() }
        m.refuse(.unreadable("no lock"))
        await m.create(right)
        #expect(!m.isOpen && m.phase == .trouble(.unreadable("no lock")))
        #expect(!FileManager.default.fileExists(atPath: m.vault.folder.path))
        m.lookAgain()
        await m.create(right)
        #expect(m.isOpen)
        m.lock()
    }
    @Test func itSavesByItself() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.new(.note)
        m.change(m.chosen!) { $0.notes = "typed" }
        #expect(await wait { (try? b.disk().items.first?.notes) == "typed" })
        m.lock()
    }
    @Test func putsCopiesInAndLeavesTheOriginals() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        let pdf = Demo.pdf(["Lease of the lighthouse"]), a = b.file("lease.pdf", pdf), c = b.file("odd.bin", Data([1, 2, 3])), gone = b.url.appendingPathComponent("gone.pdf")
        await m.put([a, gone, c])
        #expect(m.contents.items.map(\.title) == ["lease", "odd"] && m.arriving == 0)
        #expect(try Data(contentsOf: a) == pdf)
        #expect(m.messages.contains { $0.text.contains("gone.pdf") && $0.text.contains("not put in") })
        #expect(m.messages.contains { $0.text.contains("unprotected") && $0.show == [a, c] })
        // Text inside is found
        #expect(await wait { m.contents.items.allSatisfy { $0.files.allSatisfy(\.isRead) } })
        m.query = "lighthouse"
        #expect(m.shown.map(\.title) == ["lease"])
        m.query = ""
        #expect(try await m.read(m.contents.items[0].files[0].content) == pdf)
        // Into an item
        m.chosen = m.contents.items[1].id
        await m.put([a], into: m.chosen)
        #expect(m.contents.items.count == 2 && m.contents.items[1].files.count == 2)
        // And found again after opening
        m.lock()
        await m.open(.password(right))
        m.query = "lighthouse"
        #expect(await wait { m.shown.count == 2 })
        m.lock()
    }
    @Test func lockingWhileFilesComeIn() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        let all = (0..<40).map { b.file("f\($0).bin", Data(count: 200_000)) }
        let t = Task { await m.put(all) }
        #expect(await wait { m.contents.items.count >= 2 })
        m.lock()
        await t.value
        #expect(m.contents == Contents() && !m.isOpen && m.messages.count == 1)
        let n = try b.disk().items.count
        #expect(n >= 2 && n <= 40)
        await m.open(.password(right))
        #expect(m.contents.items.count == n && m.arriving == 0)
        await m.checkAll()
        #expect(m.toast?.text == "All files in the vault are right")
        m.lock()
    }
    @Test func takesChangesBack() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.new(.passport)
        let id = m.chosen!
        m.change(id) { $0.title = "Before" }
        m.stopEditing()
        m.startEditing()
        m.change(id) { $0.title = "After"; $0.labels = ["x"] }
        await m.put([b.file("new.bin", Data([7]))], into: id)
        m.takeBack()
        #expect(m.item(id)?.title == "Before" && m.item(id)?.labels == [] && m.item(id)?.files.count == 1 && m.editing == nil)
        m.lock()
    }
    @Test func deletingAsksForTwoSteps() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        await m.put([b.file("a.bin", Data([1]))])
        let id = m.contents.items[0].id
        m.deleteForever([id])
        #expect(m.contents.items.count == 1)
        m.delete(id)
        #expect(m.shown.isEmpty && m.contents.items.count == 1)
        m.section = .deleted
        #expect(m.shown.count == 1)
        m.deleteForever([id])
        #expect(await m.save())
        #expect(try b.disk().items.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: m.vault.objectFolder.path).isEmpty)
        m.lock()
    }
    @Test func aNewPasswordAndWhatIsTypedMeanwhile() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.new(.note)
        let id = m.chosen!
        #expect(await m.problem(with: other) != nil)
        #expect(await m.problem(with: right) == nil)
        let t = Task { await m.change(password: other, renew: true) }
        for n in 0..<60 { m.change(id) { $0.title = "n\(n)" }; if n % 7 == 0 { await m.save() }; try? await Task.sleep(for: .milliseconds(2)) }
        #expect(await t.value)
        #expect(await m.save())
        #expect(throws: Trouble.self) { try b.disk() }
        #expect(try b.disk(other).items.first?.title == "n59")
        m.lock()
    }
    @Test func theSheetOpensAndAsksForAPassword() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.makeSheet()
        guard case .recovery(let c)? = m.question else { Issue.record("no sheet"); return }
        #expect(!m.hasSheet)
        await m.finishSheet()
        #expect(m.question == nil)
        #expect(m.hasSheet)
        m.lock()
        #expect(m.phase == .locked(hasRecovery: true, hasTouch: false))
        await m.open(.recovery(c))
        #expect(m.isOpen && m.needsPassword)
        #expect(await m.change(password: other, renew: false))
        #expect(!m.needsPassword)
        m.lock()
        await m.open(.password(other))
        #expect(m.isOpen && !m.needsPassword)
        m.lock()
    }
    @Test func touch() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        #expect(!m.hasTouch)
        await m.setTouch(true)
        m.lock()
        #expect(m.phase == .locked(hasRecovery: false, hasTouch: true))
        await m.openWithTouch()
        #expect(m.isOpen)
        // A new key ends it
        #expect(await m.change(password: other, renew: true))
        #expect(!m.hasTouch)
        m.lock()
        await m.openWithTouch()
        #expect(!m.isOpen && m.openProblem != nil)
    }
    @Test func aSafeCopyAndBack() async throws {
        let b = Bench(), m = await b.opened(), u = b.url.appendingPathComponent("copy.novrinvault")
        defer { b.end() }
        await m.put([b.file("a.bin", Data("first".utf8))])
        // A copy that fails changes no date
        await m.writeCopy(to: b.url.appendingPathComponent("no such folder/copy.novrinvault"))
        #expect(m.settings.lastCopy == nil && m.messages.last?.text.contains("not made") == true)
        await m.writeCopy(to: u)
        #expect(m.settings.lastCopy != nil && m.progress == nil)
        m.new(.note)
        // The wrong password leaves everything as it is
        await m.restore(from: u, .password(other))
        #expect(!m.isOpen && m.openProblem != nil && m.vault.earlierVaults.isEmpty)
        #expect(try b.disk().items.count == 2)
        await m.restore(from: u, .password(right))
        #expect(m.isOpen && m.contents.items.count == 1 && m.vault.earlierVaults.count == 1)
        #expect(try await m.read(m.contents.items[0].files[0].content) == Data("first".utf8))
        m.lock()
        // On another Mac
        let n = b.model("elsewhere")
        await n.restore(from: u, .password(right))
        #expect(n.isOpen && n.contents.items.count == 1)
        n.lock()
    }
    @Test func aDamagedVaultIsLeftAsItIs() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.lock()
        for u in [m.vault.mainFile, m.vault.secondFile] { try Data("nonsense".utf8).write(to: u) }
        m.lookAgain()
        #expect(m.phase == .trouble(.damaged))
        await m.open(.password(right))
        await m.create(other)
        #expect(!m.isOpen)
        #expect(try Data(contentsOf: m.vault.mainFile) == Data("nonsense".utf8))
        await m.create(other, replacing: true)
        #expect(m.isOpen && m.vault.earlierVaults.count == 1)
        #expect(try Data(contentsOf: m.vault.earlierVaults[0].appendingPathComponent("main.nvault")) == Data("nonsense".utf8))
        m.lock()
    }
    @Test func remindersNameNothing() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.new(.passport)
        m.change(m.chosen!) { $0.title = "Secret trip"; $0.expires = m.today.adding(100) }
        await m.save()
        #expect(b.reminders.days.isEmpty)
        await m.setReminders(true)
        await m.save()
        #expect(b.reminders.days == [m.today.adding(70), m.today.adding(93)])
        #expect(!Expiry.reminder.contains("trip") && !Expiry.reminder.lowercased().contains("passport"))
        await m.setReminders(false)
        await m.save()
        #expect(b.reminders.days.isEmpty)
        m.lock()
    }
    @Test func exportsOnlyTheContent() async throws {
        let b = Bench(), m = await b.opened(), out = b.url.appendingPathComponent("out.bin")
        defer { b.end() }
        await m.put([b.file("a.bin", Data("inside".utf8))])
        let i = m.contents.items[0]
        await m.export(i.files[0].id, of: i.id, to: out)
        #expect(try Data(contentsOf: out) == Data("inside".utf8))
        m.lock()
    }
    /// What a text field hands to other programs.
    @Test func textViewsAreQuiet() {
        let b = Bench(), old = Clip.shared
        defer { Clip.shared = old; b.end() }
        Clip.shared = Clip(b.board)
        let t = QuietTextView(frame: .zero)
        t.quieten()
        t.string = "P00 123"
        t.setSelectedRange(NSRange(location: 0, length: 3))
        t.copy(nil)
        #expect(b.board.string(forType: .string) == "P00" && b.board.types?.contains(Clip.concealed) == true)
        #expect(!t.isContinuousSpellCheckingEnabled && !t.isAutomaticTextCompletionEnabled && t.validRequestor(forSendType: .string, returnType: nil) == nil)
        Clip.shared.clear()
    }
}
