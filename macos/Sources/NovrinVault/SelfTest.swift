#if DEBUG
import AppKit
import OSLog
import SwiftUI
import VaultCore

/// `NOVRIN_SELFTEST=<empty folder>` drives the real window through its own fields, buttons, menus and keys with invented papers, and quits. Exit code 0 when everything was right.
/// The window is transparent, the clipboard is one of its own, and nothing outside the folder is touched.
@MainActor enum SelfTest {
    nonisolated static let folder = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    private static var bad = 0, checks = 0, started = Date.now, mayEnd = false, last = "", before: Set<String> = []
    /// None of these may stand anywhere outside the encrypted parts.
    private static let marks = ["Harbour Bank Zq", "kd93-zulu", "m4tt-yank", "lighthouse", "Zanzibar", "lease-of", "Ada Example", "The very last"]

    static func runIfAsked(_ app: AppDelegate) -> Bool {
        guard let folder else { return false }
        started = .now
        before = Set(outside())
        // Not on the main thread: it also ends an app that hangs
        DispatchQueue.global().asyncAfter(deadline: .now() + 55) { print("BAD  done within 55 s"); fflush(stdout); _exit(1) }
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { n in
                let w = n.object as? NSWindow
                MainActor.assumeIsolated { if let w, w.alphaValue > 0 { w.alphaValue = 0; w.ignoresMouseEvents = true } }
            }
        }
        // The app's own delegate comes first: by now it has saved and locked
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                say("quitting saves the last key and locks", mayEnd && !app.model.isOpen && !app.model.vault.isOpen && disk(app)?.items.contains { $0.title == "The very last" } == true)
                say("quitting clears the clipboard", Demo.board.string(forType: .string) == nil)
                leaks(folder)
                sum()
            }
        }
        Task { await run(app, folder); say("the app ends by itself", false); sum() }
        return true
    }
    private static func sum() -> Never {
        print(bad == 0 ? "ok   all \(checks) checks" : "BAD  \(bad) of \(checks) wrong", String(format: "in %.1f s", Date.now.timeIntervalSince(started)))
        fflush(stdout)
        exit(bad == 0 ? 0 : 1)
    }
    private static func say(_ what: String, _ ok: Bool) { checks += 1; if !ok { bad += 1 }; print(ok ? "ok  " : "BAD ", what, String(format: "(%.1f)", Date.now.timeIntervalSince(started))); fflush(stdout) }
    @discardableResult private static func wait(_ s: Double = 4, _ check: () -> Bool) async -> Bool {
        let end = Date.now + s
        while Date.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return check()
    }
    private static func expect(_ what: String, _ check: () -> Bool) async { say(what, await wait(4, check)) }
    /// What stands on the disk, read by a second vault that shares nothing with the app. It gets a copy, since opening also tidies the folder.
    private static func disk(_ app: AppDelegate) -> Contents? {
        let u = folder!.appendingPathComponent("reader-\(UUID().uuidString)"), v = Vault(home: u, rounds: 10_000)
        defer { v.lock(); try? FileManager.default.removeItem(at: u) }
        try? FileManager.default.createDirectory(at: v.folder, withIntermediateDirectories: true)
        for (a, b) in [(app.model.vault.mainFile, v.mainFile), (app.model.vault.secondFile, v.secondFile)] { try? FileManager.default.copyItem(at: a, to: b) }
        return try? v.open(.password(last)).contents
    }

    // MARK: Traces

    /// Files in the places of macOS that carry this program's name. Only names are looked at.
    private static func outside() -> [String] {
        let l = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return ["Preferences", "Caches", "Saved Application State", "Logs", "HTTPStorages"].flatMap { p in
            ((try? FileManager.default.contentsOfDirectory(atPath: l.appendingPathComponent(p).path)) ?? []).filter { let n = $0.lowercased(); return n.contains("novrinvault") || n.contains("novrin.vault") }.map { l.appendingPathComponent(p).appendingPathComponent($0).path }
        }
    }
    private static func leaks(_ root: URL) {
        var files: [URL] = []
        for r in [root] + outside().map({ URL(fileURLWithPath: $0) }) {
            files.append(r)
            files += (FileManager.default.enumerator(at: r, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        }
        // What the test itself put there as the user's originals
        files.removeAll { $0.path.contains("/originals") }
        let needles = marks.flatMap { [Data($0.utf8), $0.data(using: .utf16LittleEndian)!] }
        let planted = root.appendingPathComponent("planted")
        try! Data("xx lighthouse xx".utf8).write(to: planted)
        files.append(planted)
        var found = files.filter { u in
            if marks.contains(where: { u.lastPathComponent.contains($0) }) { return true }
            guard let d = try? Data(contentsOf: u) else { return false }
            return needles.contains { d.range(of: $0) != nil }
        }
        say("the search for traces finds what is readable", found.contains(planted))
        found.removeAll { $0 == planted }
        say("no paper, name or code stands readable in \(files.count) files", found.isEmpty && files.count > 5)
        for f in found { print("     ", f.path) }
        let entries = (try? OSLogStore(scope: .currentProcessIdentifier).getEntries().map(\.composedMessage)) ?? []
        say("nor in \(entries.count) lines of the log of macOS", !entries.contains { e in marks.contains { e.contains($0) } })
        say("nor in the preferences", !marks.contains { "\(UserDefaults.standard.dictionaryRepresentation())".contains($0) })
        say("nothing new for the app in the user's Library", Set(outside()).subtracting(before).allSatisfy { $0.contains("/Preferences/") })
    }

    // MARK: The window, as VoiceOver reads it

    private static func children(_ e: AnyObject) -> [AnyObject] { (e.accessibilityChildren?() ?? []).map { $0 as AnyObject } }
    private static func strings(_ e: AnyObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { n in
            let s = NSSelectorFromString(n)
            return e.responds(to: s) ? e.perform(s)?.takeUnretainedValue() as? String : nil
        }
    }
    private static func all(_ e: AnyObject) -> [AnyObject] { [e] + children(e).flatMap(all) }
    private static func shows(_ s: String, _ w: NSWindow) -> Bool { w.contentView.map { all($0).flatMap(strings).contains { $0.contains(s) } } ?? false }
    private static func control(_ name: String, _ w: NSWindow) -> AnyObject? {
        w.contentView.flatMap { all($0).last { let r = $0.accessibilityRole?() ?? nil; return (r == .button || r == .checkBox || r == .radioButton) && strings($0).contains(name) } }
    }
    private static func works(_ name: String, _ w: NSWindow) -> Bool { control(name, w)?.isAccessibilityEnabled?() == true }
    private static func press(_ name: String, _ w: NSWindow) async {
        guard await wait(4, { works(name, w) }) else { return say("there is “\(name)” to press", false) }
        // From the run loop, as a click comes
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = control(name, w)?.accessibilityPerformPress?() } }
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func views<T: NSView>(_ v: NSView?, _ type: T.Type) -> [T] { v.map { [($0 as? T)].compactMap(\.self) + $0.subviews.flatMap { views($0, type) } } ?? [] }

    // MARK: Fields and keys

    private static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) async {
        // Built as the keyboard's own; it is not sent to the system
        let c = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        c.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        if NSApp.mainMenu?.performKeyEquivalent(with: NSEvent(cgEvent: c)!) != true { say("the menu has the key \(code)", false) }
        try? await Task.sleep(for: .milliseconds(100))
    }
    private static func enter(_ text: String, _ t: NSTextView?) async {
        t?.selectAll(nil)
        for c in text { t?.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)); try? await Task.sleep(for: .milliseconds(3)) }
        try? await Task.sleep(for: .milliseconds(80))
    }
    /// Key by key into the field with this name for VoiceOver. The last one is the one on top.
    private static func type(_ text: String, into field: String, _ w: NSWindow) async {
        func line() -> NSTextField? { views(w.contentView, NSTextField.self).last { $0.isEditable && $0.accessibilityLabel() == field } }
        func area() -> NSTextView? { views(w.contentView, QuietTextView.self).last { !$0.isFieldEditor && $0.accessibilityLabel() == field } }
        guard await wait(4, { line() != nil || area() != nil }) else { return say("there is a field “\(field)”", false) }
        if let f = line() { w.makeFirstResponder(f); await enter(text, f.currentEditor() as? NSTextView) } else { w.makeFirstResponder(area()); await enter(text, area()) }
    }
    /// In a menu that shows what is chosen.
    private static func choose(_ title: String, _ w: NSWindow) async {
        func find() -> (NSPopUpButton, Int)? { for p in views(w.contentView, NSPopUpButton.self).reversed() { p.menu?.update(); if let n = p.menu?.items.firstIndex(where: { $0.title == title }) { return (p, n) } }; return nil }
        guard await wait(4, { find() != nil }), let (p, n) = find() else { return say("a menu has “\(title)”", false) }
        p.menu?.performActionForItem(at: n)
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func second(_ folder: URL) -> Process {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.environment = ProcessInfo.processInfo.environment.merging(["NOVRIN_SELFTEST": folder.path]) { $1 }
        p.standardOutput = FileHandle.nullDevice
        try! p.run()
        return p
    }

    private static func run(_ app: AppDelegate, _ root: URL) async {
        let m = app.model, w = app.window, one = "a lamp in the harbour 9", two = "quiet otters read maps 4", three = "seven boats under snow 2"
        say("nothing real is touched", m.vault.home.path.hasPrefix(root.path))
        say("the window asks to be left out of screen sharing", w.sharingType == .none && !w.isRestorable)
        w.setFrameAutosaveName("")
        // SwiftUI fills its tree for VoiceOver only when asked; this is for this app alone
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        w.alphaValue = 0
        w.makeKeyAndOrderFront(nil)

        // Making the vault
        await expect("first it says that no expert has checked it", { shows("No outside expert has checked it yet", w) })
        await type("short", into: "New password", w)
        await expect("a short password is refused", { shows("At least 10", w) || shows("at least 10", w) })
        await type(one, into: "New password", w)
        await type(one, into: "The same again", w)
        say("and nothing is made before the warning is confirmed", !works("Make the Vault", w) && m.phase == .fresh)
        let warning = "I understand: without the password or the recovery sheet nobody can open the vault. There is no other way in."
        await press(warning, w)
        await press("Make the Vault", w)
        last = one
        await expect("the vault is made", { m.isOpen && disk(app)?.items.isEmpty == true })

        // The sheet
        await press("Make the Sheet", w)
        await wait { if case .recovery = m.question { true } else { false } }
        guard case .recovery(let code)? = m.question else { return say("there is a recovery sheet", false) }
        await expect("the sheet shows its code, and wants to be written down", { shows(code.text, w) && !works("Done", w) })
        say("it can be printed", app.files.printing(code).printInfo.paperSize.width > 500)
        await press("I have the code on paper", w)
        await press("Done", w)
        await expect("and works from then on", { m.question == nil && m.hasSheet })

        // Codes, typed
        await key(45)
        await choose("Recovery Codes", w)
        await type("Harbour Bank Zq", into: "Title", w)
        await type("7hq2-kd93-zulu\nm4tt-yank\n9w1c", into: "New codes", w)
        await key(14)
        let bank = m.chosen
        await expect("⌘E takes the codes that were just typed; three, on the disk", { disk(app)?.items.first?.codes.map(\.text) == ["7hq2-kd93-zulu", "m4tt-yank", "9w1c"] })
        await expect("they are covered", { shows("Code 1, covered", w) && !shows("kd93", w) })
        await press("Code 1, covered", w)
        await expect("a click shows one", { shows("7hq2-kd93-zulu", w) && !shows("m4tt", w) })
        await press("Code 1 used", w)
        await expect("it is ticked off with its day", { disk(app)?.items.first?.codes.first?.used == m.today && shows("2 of 3 not used", w) })
        Clip.shared.clearAfter = 0.6
        await press("Copy code 2", w)
        say("a code is copied, marked as private", Demo.board.string(forType: .string) == "m4tt-yank" && Demo.board.types?.contains(Clip.concealed) == true)
        await expect("and gone from the clipboard soon", { Demo.board.string(forType: .string) == nil })

        // A form with a day
        await key(45)
        await choose("Passport", w)
        await type("Zanzibar trip", into: "Title", w)
        await type("Ada Example", into: "Name", w)
        await press("Until", w)
        await key(14)
        await expect("⌘E ends editing; the form is on the disk", { m.editing == nil && disk(app)?.items.last?.expires == m.today && disk(app)?.items.last?.fields.contains { $0.value == "Ada Example" } == true })
        await key(20)
        await expect("it stands in Runs Out", { shows("Zanzibar trip, runs out today", w) })
        await key(18)

        // Files
        let originals = root.appendingPathComponent("originals", isDirectory: true)
        try! FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let pdf = originals.appendingPathComponent("lease-of-tower.pdf"), png = originals.appendingPathComponent("card.png"), inside = Demo.pdf(["Lease", "The lighthouse has four floors."])
        try! inside.write(to: pdf); try! Demo.picture().write(to: png)
        await m.put([pdf, png])
        await expect("two files are in, and the app says that the originals still lie there", { m.contents.items.count == 4 && shows("originals still lie unprotected", w) })
        say("the originals are as they were", (try? Data(contentsOf: pdf)) == inside && (try? Data(contentsOf: png)) != nil)
        await press("Dismiss", w)
        await key(3)
        await expect("⌘F goes to the search", { (w.firstResponder as? NSTextView)?.isFieldEditor == true })
        await type("LIGHTHOUSE floors", into: "Search", w)
        await expect("the search finds words inside a PDF", { m.shown.map(\.title) == ["lease-of-tower"] })
        await press("lease-of-tower, Document", w)
        await press("View lease-of-tower.pdf", w)
        await expect("its pages are shown", { shows("Page 1 of 2", w) })
        await press("Larger", w)
        await press("Back", w)
        await press("Export lease-of-tower.pdf", w)
        await expect("exporting warns first", { shows("This copy will not be protected", w) })
        await press("Cancel", w)
        await press("Clear the search", w)
        await press("card, Document", w)
        await press("View card.png", w)
        await expect("a picture is shown", { shows("Page 1 of 1", w) })
        await press("Back", w)

        // Locking
        m.chosen = bank
        await key(37)
        await expect("⌘L locks, and the window shows nothing", { !m.isOpen && !m.vault.isOpen && shows("Your vault is locked", w) && !shows("Harbour", w) && !shows("Zanzibar", w) })
        await type(two, into: "Password", w)
        await press("Open", w)
        await expect("a wrong password does not open it", { !m.isOpen && shows("That is not right", w) })
        await type(one, into: "Password", w)
        await press("Open", w)
        await expect("the right one does", { m.isOpen && m.contents.items.count == 4 && shows("Harbour Bank Zq, Recovery Codes", w) })
        m.tick(.now + .seconds(301))
        await expect("it locks when nobody is there", { !m.isOpen })
        await press("Use the Recovery Sheet", w)
        await type(code.text.lowercased().replacingOccurrences(of: "-", with: " "), into: "Recovery code", w)
        await press("Open", w)
        await expect("the sheet opens it and wants a new password first", { m.isOpen && shows("Set a new password", w) && !shows("Harbour", w) })
        await type(two, into: "New password", w)
        await type(two, into: "The same again", w)
        await press("Set the Password", w)
        await expect("the new password is set", { !m.needsPassword && { last = two; return disk(app)?.items.count == 4 }() })

        // Settings
        await key(43)
        await expect("Settings says what it cannot do", { shows("No outside security expert has checked this app", w) && shows("There is a sheet", w) })
        await press("Open with Touch ID", w)
        await type(two, into: "Password", w)
        await press("Go On", w)
        await expect("Touch ID is switched on after the password", { m.hasTouch })
        await key(37)
        await press("Use Touch ID", w)
        await expect("a pretended finger opens it", { m.isOpen })
        await key(43)
        await press("Change the password", w)
        await type(one, into: "Password", w)
        await press("Go On", w)
        await expect("changing asks for the right one", { shows("That is not your password", w) })
        await type(two, into: "Password", w)
        await press("Go On", w)
        await press("Also make a new key, because somebody may know the old password. The recovery sheet and Touch ID then have to be made again.", w)
        await type(three, into: "New password", w)
        await type(three, into: "The same again", w)
        await press("Change It", w)
        await expect("a new password and a new key; sheet and Touch ID have ended", { m.question == nil && !m.hasTouch && !m.hasSheet && { last = three; return disk(app)?.items.count == 4 }() })
        await press("Check", w)
        await expect("all files are checked", { m.toast?.text == "All files in the vault are right" })
        await choose("15 minutes", w)
        await expect("the time until locking is kept", { disk(app)?.settings.lockAfter == 15 })

        // Deleting
        await key(18)
        await press("card, Document", w)
        await press("Delete", w)
        await key(21)
        await press("card, Document", w)
        let gone = m.item(m.chosen)?.files.first?.content.id ?? "?", object = m.vault.objectFolder.appendingPathComponent(gone + ".nvo")
        say("a deleted thing is still there", FileManager.default.fileExists(atPath: object.path))
        await press("Delete for Ever…", w)
        await press("Delete for Ever", w)
        await expect("until it is deleted for ever", { disk(app)?.items.count == 3 && !FileManager.default.fileExists(atPath: object.path) })

        // Safe copy and back
        let copy = root.appendingPathComponent("copy.novrinvault")
        await m.writeCopy(to: copy)
        say("a safe copy", m.settings.lastCopy != nil)
        await key(18)
        await press("Zanzibar trip, Passport", w)
        await press("Delete", w)
        m.question = .restore(copy)
        await type(three, into: "Password of the copy", w)
        await press("Bring It Back", w)
        await expect("the copy is back, the vault from before is kept", { m.isOpen && m.contents.items.count == 3 && m.contents.items.allSatisfy { $0.deleted == nil } && m.vault.earlierVaults.count == 1 })

        // Another app on the same vault
        let twin = second(root)
        await expect("a second app on the same vault ends at once", { !twin.isRunning && twin.terminationStatus == 0 })

        // Many
        let now = m.world.now()
        m.edit { c in for n in 0..<5_000 { var i = Item(.contract, title: "Contract \(n)", now: now); i.fields[0].value = "Firm \(n % 50)"; c.items.append(i) } }
        await wait { m.shown.count == 5_003 }
        try? await Task.sleep(for: .milliseconds(700))
        func time(_ body: () -> Void) async -> Int {
            await Task.yield()
            let s = ContinuousClock.now
            body()
            w.contentView?.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            CATransaction.flush()
            return Int((ContinuousClock.now - s) / .milliseconds(1))
        }
        let search = await time { m.query = "firm 7" }, clear = await time { m.query = "" }
        let id = m.contents.items.last!.id
        m.chosen = id; m.startEditing()
        try? await Task.sleep(for: .milliseconds(300))
        let typed = await time { m.change(id) { $0.notes += "x" } }
        let start = ContinuousClock.now
        let isSaved = await m.save(), took = Int((ContinuousClock.now - start) / .milliseconds(1))
        say("5,000 things: search \(search) ms, all \(clear) ms, a key \(typed) ms, saving \(took) ms", isSaved && search < 400 && clear < 400 && typed < 200 && took < 3_000)

        // The last key, also with a question open
        await key(45)
        await type("The very last", into: "Title", w)
        Clip.shared.clearAfter = 30
        Clip.shared.copy("kd93-zulu")
        m.question = .password(.change)
        try? await Task.sleep(for: .milliseconds(200))
        mayEnd = true
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        try? await Task.sleep(for: .seconds(8))
    }
}
#endif
