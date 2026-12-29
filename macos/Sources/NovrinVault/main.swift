import AppKit
import NovrinKit
import NovrinUI
import SwiftUI
import VaultCore

/// A menu entry with what it does.
final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, key: String = "", _ flags: NSEvent.ModifierFlags = .command, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(go), keyEquivalent: key)
        keyEquivalentModifierMask = flags
        target = self
    }
    required init(coder: NSCoder) { fatalError("not from a file") }
    @objc @MainActor private func go() { run() }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let call = Notification.Name("org.novrin.vault.show")
    let model: VaultModel, files: Files
    private var appearance: NSKeyValueObservation?, keys: Any?, menuOnScreen: NSMenu?
    private(set) lazy var window: NSWindow = {
        let w = AppWindow.make(title: "Novrin Vault", minimum: NSSize(width: 980, height: 640), content: RootView(model: model, files: files))
        // No picture of the window is kept by the Mac, and it is left out of screen sharing where macOS follows this
        w.isRestorable = false
        w.sharingType = .none
        // In the Dock it is a picture of the app, not of the papers
        w.miniwindowImage = NSApp.applicationIconImage
        files.window = w
        w.delegate = self
        return w
    }()

    override init() {
        var folder = AppFolder(app: "Novrin Vault"), world = World()
        #if DEBUG
        // A debug build without a folder of its own never opens the real vault
        if let own = Demo.folder { (folder, world) = (own, Demo.world); Clip.shared = Clip(Demo.board); Demo.fill(own) } else if ProcessInfo.processInfo.environment["NOVRIN_DATA"]?.isEmpty != false { print("A debug build needs NOVRIN_DATA, NOVRIN_DEMO, NOVRIN_SNAPSHOT or NOVRIN_SELFTEST."); exit(2) }
        #endif
        let vault = Vault(home: folder.url, rounds: world.rounds, now: world.now)
        var problem: Trouble?
        do {
            if try !vault.claim() {
                DistributedNotificationCenter.default().postNotificationName(Self.call, object: folder.url.path, userInfo: nil, deliverImmediately: true)
                exit(0)
            }
        } catch { problem = error as? Trouble ?? .unreadable("The folder of the app cannot be used. \(error.localizedDescription)") }
        model = VaultModel(vault: vault, world: world)
        if let problem { model.refuse(problem) }
        files = Files(model)
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = menu()
        #if DEBUG
        if let look = ProcessInfo.processInfo.environment["NOVRIN_LOOK"] { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
        #endif
        appearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [model] app, _ in MainActor.assumeIsolated { model.isLight = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua } }
        model.onLock = { [weak self] in
            guard let self else { return }
            self.files.close()
            self.menuOnScreen?.cancelTrackingWithoutAnimation()
            // What was typed is also in the memory for undo
            self.window.makeFirstResponder(nil)
            self.window.undoManager?.removeAllActions()
        }
        watch()
        #if DEBUG
        if Snapshot.runIfAsked(self) || SelfTest.runIfAsked(self) { return }
        #endif
        DistributedNotificationCenter.default().addObserver(forName: Self.call, object: model.vault.home.path, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.window.makeKeyAndOrderFront(nil); NSApp.activate() } }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    /// Everything that locks the vault.
    private func watch() {
        let m = model
        let lock: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { m.lock(); Clip.shared.clear() } }
        // Menus and help tags are windows of their own
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: nil) { n in let w = n.object as? NSWindow; MainActor.assumeIsolated { w?.sharingType = .none } }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] n in nonisolated(unsafe) let x = n.object as? NSMenu; MainActor.assumeIsolated { self?.menuOnScreen = x } }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.menuOnScreen = nil } }
        let own = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { own.addObserver(forName: n, object: nil, queue: .main, using: lock) }
        for n in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] { DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: .main, using: lock) }
        let look: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { NSTimeZone.resetSystemTimeZone(); m.clockChanged() } }
        for n in [NSNotification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] { NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main, using: look) }
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { e in MainActor.assumeIsolated { m.used() }; return e }
        let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { m.tick() } }
        // Also while a panel is open
        RunLoop.main.add(t, forMode: .common)
    }
    func windowWillBeginSheet(_ n: Notification) { Task { window.attachedSheet?.preventsApplicationTerminationWhenModal = false; window.attachedSheet?.sharingType = .none } }
    func applicationDidBecomeActive(_ notification: Notification) { model.clockChanged(); model.lookAgain() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        while !model.saveNow() {
            let a = NSAlert()
            (a.messageText, a.informativeText) = ("Your last changes are not saved", (model.saveProblem ?? "") + " If you quit now, they are lost.")
            for t in ["Do Not Quit", "Try Again", "Quit Anyway"] { a.addButton(withTitle: t) }
            switch a.runModal() {
            case .alertFirstButtonReturn: window.makeKeyAndOrderFront(nil); return .terminateCancel
            case .alertSecondButtonReturn: continue
            default: return .terminateNow
            }
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        Clip.shared.clear()
        model.lock()
        // An export stops or ends, and takes its half file with it
        _ = model.leaving.wait(timeout: .now() + 20)
        #if DEBUG
        Demo.cleanUp()
        #endif
    }

    private func menu() -> NSMenu {
        func holder(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let h = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem)
            h.submenu = m
            return h
        }
        let m = model, f = files
        /// Only in an open vault, and not behind a question.
        func open(_ go: @escaping @MainActor () -> Void) -> @MainActor () -> Void { { if m.isOpen, !m.needsPassword, !m.offersSheet, m.question == nil { go() } } }
        let vault = holder("Vault", Kind.allCases.map { k in ActionItem("New \(k.title)", key: k == .document ? "n" : "", run: open { m.new(k) }) } + [
            ActionItem("Put Files In…", key: "o", run: open { f.pick(into: m.editing?.id) }), .separator(),
            ActionItem("Edit or Done", key: "e", run: open { if m.editing == nil { m.startEditing() } else { m.stopEditing() } }), .separator(),
            ActionItem("Make a Safe Copy…", run: open { f.saveCopy() }), .separator(),
            ActionItem("Lock Now", key: "l") { m.lock() },
        ])
        let view = holder("View", Section.allCases.enumerated().map { n, s in ActionItem(s.title, key: s == .settings ? "," : "\(n + 1)", run: open { m.section = s }) } + [.separator(), ActionItem("Search", key: "f", run: open { if m.section == .soon || m.section == .settings { m.section = .all }; m.wantsSearch += 1 })])
        return MainMenu.make(app: "Novrin Vault", extra: [vault, view])
    }
}

IconExport.runIfAsked(emblem: .app, palette: .blue)
// If the program breaks, no picture of its memory is written
var none = rlimit(rlim_cur: 0, rlim_max: 0)
setrlimit(RLIMIT_CORE, &none)
// Text fields of macOS keep nothing and suggest nothing
UserDefaults.standard.register(defaults: ["NSAutomaticSpellingCorrectionEnabled": false, "NSAutomaticTextCompletionEnabled": false, "NSAutomaticInlinePredictionEnabled": false, "NSQuitAlwaysKeepsWindows": false])
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
