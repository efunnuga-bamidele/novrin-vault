import CryptoKit
import Foundation

/// The vault on the disk. Every method may be called from any thread; the slow ones say so.
/// The order of writing is in docs/design.md, section 4.
public final class Vault: @unchecked Sendable {
    public enum Look: Equatable, Sendable {
        case fresh, locked(hasRecovery: Bool, hasTouch: Bool)
        /// Nothing can be opened, and nothing is written.
        case trouble(Trouble)
    }
    /// What the user has to know. None of these name anything from the vault.
    public enum Note: Equatable, Sendable {
        case damagedCopy, missingCopy, oldMain, usedOlder, changedElsewhere
        case notRepaired(String), secondFailed(String), lacking(Int)
        public var text: String {
            switch self {
            case .damagedCopy: "One of the two main files of the vault was damaged, changed or could not be read. The other one was right and is used. It is usually the same, but can be older: look whether your last changes are there. The damaged one is kept in the vault's folder."
            case .missingCopy: "One of the two main files of the vault was missing. The other one was right, and the missing one was made again."
            case .oldMain: "The main file of the vault was older than its second copy. Somebody or a program may have put an old file back. The newer one is used."
            case .usedOlder: "You are now using the older copy of the vault. The newer one is kept in the vault's folder."
            case .changedElsewhere: "Another program changed the vault's main file. That version is kept in the vault's folder, and yours was saved."
            case .notRepaired(let s): "The vault is open, but its files could not be put in order. \(s)"
            case .secondFailed(let s): "Your change is saved, but not in the second copy. What you deleted, or an old password, may still be in that one. \(s)"
            case .lacking(let n): n == 1 ? "One file in the vault is missing or damaged on the disk." : "\(n) files in the vault are missing or damaged on the disk."
            }
        }
    }
    public struct Opened: Sendable { public var contents: Contents, notes: [Note] }
    private struct Open { var main: MainFile, key: SymmetricKey }

    public let home: URL
    public var folder: URL { home.appendingPathComponent("Vault", isDirectory: true) }
    public var mainFile: URL { folder.appendingPathComponent("main.nvault") }
    public var secondFile: URL { folder.appendingPathComponent("second.nvault") }
    public var objectFolder: URL { folder.appendingPathComponent("objects", isDirectory: true) }
    private var touchURL: URL { folder.appendingPathComponent("touch.json") }
    private let rounds: UInt32, now: @Sendable () -> Date
    let disk: Disk

    private let turn = NSRecursiveLock()
    private var opened: Open?
    /// What the main file on the disk may be when it is written over. Anything else is set aside.
    private var known: SHA256.Digest?
    /// Objects that no saved index names yet.
    private var fresh = Set<ID>()
    /// Objects that a change names which was sealed and not saved yet. They outlive locking.
    private var held = Set<ID>()
    /// The state of the vault that such a change was made from.
    private var base: SHA256.Digest?
    /// While a safe copy is being made, no object is deleted.
    private var copying = 0
    private var lockFile: Int32 = -1

    public init(home: URL, rounds: UInt32 = 2_000_000, disk: Disk = Disk(), now: @escaping @Sendable () -> Date = { Date() }) {
        (self.home, self.rounds, self.disk, self.now) = (home, rounds, disk, now)
    }
    deinit { if lockFile >= 0 { close(lockFile) } }
    public var isOpen: Bool { turn.withLock { opened != nil } }

    /// False when another running app has this folder.
    public func claim() throws -> Bool {
        try turn.withLock {
            guard lockFile < 0 else { return true }
            try disk.folder(home)
            chmod(home.path, 0o700)
            let f = Darwin.open(home.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard f >= 0 else { throw Disk.fault("The folder of the app cannot be used") }
            guard flock(f, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(f)
                if code == EWOULDBLOCK { return false }
                throw Disk.fault("The folder of the app cannot be used", code)
            }
            lockFile = f
            try? tidyFolders()
            return true
        }
    }

    // MARK: Looking

    private enum Found { case missing, damaged, unreadable(Trouble), good(MainFile) }
    private func find(_ url: URL) throws -> Found {
        let d: Data?
        do { d = try Disk.read(url, most: MainFile.most) } catch Trouble.tooLarge { return .damaged } catch let t as Trouble { return .unreadable(t) }
        guard let d else { return .missing }
        do { return .good(try MainFile(d)) } catch Trouble.newer { throw Trouble.newer } catch { return .damaged }
    }
    private func names(_ u: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? [] }
    private static func isObject(_ n: String) -> Bool { n.hasSuffix(".nvo") && Data(hex: String(n.dropLast(4)), count: 16) != nil }
    /// Files that were set aside inside the vault's folder.
    private var aside: [String] { names(folder).filter { $0.hasSuffix(".nvault") && $0 != "main.nvault" && $0 != "second.nvault" } }
    /// Whole vaults that were set aside.
    public var earlierVaults: [URL] { names(home).filter { $0.hasPrefix("Vault before ") }.sorted().map { home.appendingPathComponent($0) } }

    public func look() -> Look {
        turn.withLock {
            do {
                let both = [try find(mainFile), try find(secondFile)]
                let good = both.compactMap { if case .good(let m) = $0 { m } else { nil } }
                if let m = good.max(by: { $0.revision < $1.revision }) { return .locked(hasRecovery: m.has(.recovery), hasTouch: FileManager.default.fileExists(atPath: touchURL.path)) }
                for case .unreadable(let t) in both { return .trouble(t) }
                if both.contains(where: { if case .damaged = $0 { true } else { false } }) { return .trouble(.damaged) }
                return names(objectFolder).contains(where: Self.isObject) || !aside.isEmpty ? .trouble(.missing) : .fresh
            } catch let t as Trouble { return .trouble(t) } catch { return .trouble(.unreadable(error.localizedDescription)) }
        }
    }

    // MARK: Opening

    /// Slow. `evenOlder`: the user agreed to go on with the older file, the only one that this password fits.
    public func open(_ secret: Secret, evenOlder: Bool = false) throws -> Opened {
        try turn.withLock {
            let main = try find(mainFile), second = try find(secondFile)
            var good: [MainFile] = []
            for f in [main, second] { if case .good(let m) = f { good.append(m) } }
            // The newest counts, the main file if they are equal
            if good.count == 2, good[1].revision > good[0].revision { good.swapAt(0, 1) }
            guard let first = good.first else { if case (.missing, .missing) = (main, second) { throw Trouble.missing }; for case .unreadable(let t) in [main, second] { throw t }; throw Trouble.damaged }
            var notes: [Note] = [], used = first, key: SymmetricKey, contents: Contents
            do {
                key = try first.vaultKey(secret)
                contents = try first.contents(key)
            } catch let t as Trouble where t == .wrong || t == .damaged {
                // A key from Touch ID may be an old one: it must never bring back an old file
                if case .key = secret { throw Trouble.wrong }
                guard good.count == 2, good[1].bytes != first.bytes, !(t == .wrong && good[1].slots == first.slots),
                      let k = try? good[1].vaultKey(secret), let c = try? good[1].contents(k) else { throw t }
                if t == .wrong, !evenOlder { throw Trouble.onlyOlder }
                (used, key, contents) = (good[1], k, c)
                notes.append(t == .wrong ? .usedOlder : .damagedCopy)
            }
            opened = Open(main: used, key: key)
            fresh = []
            // Put both files in order. What is not simply an older state of the same vault is set aside, never written over
            func isOlder(_ f: Found) -> Bool { if case .good(let m) = f { m.id == used.id && m.revision < used.revision } else { false } }
            func isUsed(_ f: Found) -> Bool { if case .good(let m) = f { m.bytes == used.bytes } else { false } }
            for f in [main, second] { switch f { case .missing: notes.append(.missingCopy); case .damaged, .unreadable: notes.append(.damagedCopy); case .good: break } }
            if isOlder(main) { notes.append(.oldMain) }
            known = nil
            if case .good(let m) = main, isUsed(main) || isOlder(main) { known = SHA256.hash(data: m.bytes) }
            do {
                if !isUsed(main) { _ = try writeMain(used) }
                try writeSecond(used)
                try clean(contents, atStart: true)
            } catch { notes.append(.notRepaired(error.localizedDescription)) }
            let lacking = contents.objects.count { !isThere($0) }
            if lacking > 0 { notes.append(.lacking(lacking)) }
            return Opened(contents: contents, notes: notes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
        }
    }
    public func lock() { turn.withLock { (opened, fresh) = (nil, []) } }
    /// Slow. Whether this is the right password or code now.
    public func check(_ secret: Secret) throws -> Bool {
        guard let o = turn.withLock({ opened }) else { throw Trouble.notOpen }
        do { _ = try o.main.vaultKey(secret); return true } catch Trouble.wrong { return false }
    }

    // MARK: Saving

    private func stamp() -> String {
        let f = DateFormatter()
        (f.locale, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd HH.mm.ss")
        return f.string(from: now())
    }
    private func free(_ start: String, _ end: String, in place: URL) -> URL {
        let s = "\(start) \(stamp())"
        for n in 1... {
            let u = place.appendingPathComponent(n == 1 ? s + end : "\(s) \(n)\(end)")
            if (try? FileManager.default.attributesOfItem(atPath: u.path)) == nil { return u }
        }
        fatalError("no free name")
    }
    /// True when the file there was not the known one and was set aside.
    private func writeMain(_ m: MainFile) throws -> Bool {
        var isStrange = false
        do { if let d = try Disk.read(mainFile, most: MainFile.most) { isStrange = SHA256.hash(data: d) != known } } catch { isStrange = true }
        if isStrange { try disk.move(mainFile, to: free("main set aside", ".nvault", in: folder)) }
        try disk.write(m.bytes, to: mainFile)
        known = SHA256.hash(data: m.bytes)
        return isStrange
    }
    private func writeSecond(_ m: MainFile) throws {
        switch try find(secondFile) {
        case .missing: break
        case .good(let s) where s.bytes == m.bytes: return
        case .good(let s) where s.id == m.id && s.revision < m.revision: break
        default: try disk.move(secondFile, to: free("second set aside", ".nvault", in: folder))
        }
        try disk.write(m.bytes, to: secondFile)
    }
    /// Deletes objects that neither file names.
    private func clean(_ c: Contents, atStart: Bool = false) throws {
        guard copying == 0, aside.isEmpty else { return }
        let used = Set(c.objects.map(\.id))
        for n in names(objectFolder) where Self.isObject(n) && !used.contains(String(n.dropLast(4))) && !fresh.contains(String(n.dropLast(4))) && !held.contains(String(n.dropLast(4))) { try disk.remove(objectFolder.appendingPathComponent(n)) }
        guard atStart else { return }
        for f in [folder, objectFolder] { for n in names(f) where n.hasPrefix(".new-") { try disk.remove(f.appendingPathComponent(n)) } }
    }
    private func write(_ c: Contents, _ slots: [Slot], _ key: SymmetricKey) throws -> [Note] {
        guard let o = opened else { throw Trouble.notOpen }
        let m = try MainFile.make(c, id: o.main.id, revision: o.main.revision + 1, slots: slots, vaultKey: key)
        var notes: [Note] = []
        if try writeMain(m) { notes.append(.changedElsewhere) }
        opened = Open(main: m, key: key)
        fresh.subtract(c.objects.map(\.id))
        held = []
        do { try writeSecond(m); try clean(c) } catch { notes.append(.secondFailed(error.localizedDescription)) }
        return notes
    }
    /// When this returns, the change is on the disk.
    public func save(_ c: Contents) throws -> [Note] {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            return try write(c, o.main.slots, o.key)
        }
    }
    /// For a change that could not be saved before locking: encrypted, to be kept in the memory.
    public func sealed(_ c: Contents) throws -> Data {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            let d = try MainFile.make(c, id: o.main.id, revision: o.main.revision + 1, slots: o.main.slots, vaultKey: o.key).bytes
            (held, base) = (Set(c.objects.map(\.id)), SHA256.hash(data: o.main.bytes))
            return d
        }
    }
    /// Saves such a change without opening the vault. It must be the very next state of the vault on the disk.
    public func save(sealed d: Data) throws {
        try turn.withLock {
            let m = try MainFile(d)
            guard opened == nil, case .good(let old) = try find(mainFile), SHA256.hash(data: old.bytes) == base else { throw Trouble.damaged }
            known = SHA256.hash(data: old.bytes)
            _ = try writeMain(m)
            held = []
            // If this fails, the next opening does it
            try? writeSecond(m)
        }
    }
    /// Nil when the vault on the disk is not the one that it was made from.
    public func unsealed(_ d: Data) -> Contents? {
        turn.withLock {
            guard let o = opened, let m = try? MainFile(d), SHA256.hash(data: o.main.bytes) == base else { return nil }
            return try? m.contents(o.key)
        }
    }

    /// For a sealed change that does not fit any more: a file of its own, which opens like any main file.
    public func setAside(sealed d: Data) throws { try turn.withLock { try disk.write(d, to: free("change set aside", ".nvault", in: folder)) } }

    // MARK: Files in the vault

    private func url(_ id: ID) -> URL { objectFolder.appendingPathComponent(id + ".nvo") }
    private func isThere(_ o: Object) -> Bool { ((try? FileManager.default.attributesOfItem(atPath: url(o.id).path)[.size]) as? Int) == ObjectFile.size(o.size) }
    /// Slow. It belongs to the vault only when a saved index names it.
    public func put(_ d: Data) throws -> Object {
        guard let id = turn.withLock({ opened?.main.id }) else { throw Trouble.notOpen }
        let (o, bytes) = try ObjectFile.make(d, vault: id)
        turn.withLock { _ = fresh.insert(o.id) }
        try disk.folder(objectFolder)
        try disk.write(to: url(o.id), { try $0(bytes) }) { new in
            guard let back = try Disk.read(new, most: ObjectFile.most), try ObjectFile.open(back, o, vault: id) == d else { throw Trouble.unreadable("The disk gave back something else than was written.") }
        }
        return o
    }
    /// Slow.
    public func get(_ o: Object) throws -> Data {
        guard let id = turn.withLock({ opened?.main.id }) else { throw Trouble.notOpen }
        guard let d = try Disk.read(url(o.id), most: ObjectFile.most) else { throw Trouble.missing }
        return try ObjectFile.open(d, o, vault: id)
    }

    // MARK: Password, recovery sheet, Touch ID

    /// Slow. `renew`: also a new vault key; the recovery sheet and Touch ID end.
    public func change(password: String, renew: Bool, _ c: Contents) throws -> [Note] {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            let key = renew ? SymmetricKey(size: .bits256) : o.key
            let slot = try Slot.make(.password, secret: Password.bytes(password), rounds: rounds, vaultKey: key, start: o.main.start)
            let notes = try write(c, [slot] + (renew ? [] : o.main.slots.filter { $0.kind == .recovery }), key)
            if renew { try? removeTouch() }
            return notes
        }
    }
    /// Slow. The code is valid when this returns, and an older one no longer.
    public func newRecovery(_ c: Contents, code: RecoveryCode = RecoveryCode()) throws -> (RecoveryCode, [Note]) {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            let slot = try Slot.make(.recovery, secret: Data(code.secret.utf8), rounds: rounds, vaultKey: o.key, start: o.main.start)
            return (code, try write(c, o.main.slots.filter { $0.kind == .password } + [slot], o.key))
        }
    }
    public var hasRecovery: Bool { turn.withLock { opened?.main.has(.recovery) ?? false } }
    public var hasTouch: Bool { FileManager.default.fileExists(atPath: touchURL.path) }
    /// `make` gets the vault key and the vault's id and gives back the bytes of the file.
    public func setTouch(_ make: (SymmetricKey, Data) throws -> Data) throws {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            try disk.write(try make(o.key, o.main.id), to: touchURL)
        }
    }
    /// The file for Touch ID and the id of the vault it is for.
    public func touch() throws -> (Data, Data) {
        try turn.withLock {
            guard let d = try Disk.read(touchURL, most: 100_000) else { throw Trouble.missing }
            let good = [try find(mainFile), try find(secondFile)].compactMap { if case .good(let m) = $0 { m } else { nil } }
            guard let m = good.max(by: { $0.revision < $1.revision }) else { throw Trouble.damaged }
            return (d, m.id)
        }
    }
    public func removeTouch() throws { try disk.remove(touchURL) }

    // MARK: A new vault, a safe copy, bringing one back

    /// Slow. A vault that is there is set aside whole, but only when `replacing`.
    public func create(password: String, replacing: Bool = false) throws -> Opened {
        try turn.withLock {
            let id = Crypto.random(16), key = SymmetricKey(size: .bits256), c = Contents()
            let slot = try Slot.make(.password, secret: Password.bytes(password), rounds: rounds, vaultKey: key, start: MainFile.start(id))
            let m = try MainFile.make(c, id: id, revision: 1, slots: [slot], vaultKey: key)
            // The password itself has to open it, not only the key
            _ = try m.vaultKey(.password(password))
            try build(replacing: replacing) { _ in m } then: { (opened, known, fresh) = (Open(main: m, key: key), SHA256.hash(data: m.bytes), []) }
            return Opened(contents: c, notes: [])
        }
    }
    /// Slow. Also reads the copy again, completely.
    public func writeCopy(to target: URL, stop: @Sendable () -> Bool = { false }, progress: @Sendable (Double) -> Void = { _ in }) throws {
        let (o, c) = try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            copying += 1
            return (o, try o.main.contents(o.key))
        }
        defer { turn.withLock { copying -= 1 } }
        let own = home.resolvingSymlinksInPath().path, there = target.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard there != own, !there.hasPrefix(own + "/") else { throw Trouble.unreadable("That folder belongs to the app itself. Choose another place.") }
        var names: [ID: String] = [:]
        for i in c.items { for f in i.files { for x in [f.content] + (f.words.map { [$0] } ?? []) { names[x.id] = "“\(f.name)” in “\(i.name)”" } } }
        try SafeCopy.write(to: target, o.main, c, disk: disk, object: { x in
            let why = "\(names[x.id] ?? "A file") is damaged or missing in the vault. Delete it there, or bring it back from an older safe copy, and try again."
            guard let d = try Disk.read(url(x.id), most: ObjectFile.most) else { throw Trouble.damagedFile(why) }
            do { _ = try ObjectFile.open(d, x, vault: o.main.id) } catch { throw Trouble.damagedFile(why) }
            return d
        }, key: o.key, stop: stop, progress: progress)
    }
    /// Slow, and it holds nothing up meanwhile. The vault that was there is set aside whole.
    public func restore(from url: URL, _ secret: Secret, stop: @Sendable () -> Bool = { false }) throws -> Opened {
        var result: (MainFile, Contents, SymmetricKey)!
        try build(replacing: true) { new in
            result = try SafeCopy.read(url, secret) { o, d in
                if stop() { throw Trouble.stopped }
                try disk.write(d, to: new.appendingPathComponent("objects/\(o.id).nvo"))
            }
            if stop() { throw Trouble.stopped }
            return result.0
        } then: {
            (opened, known, fresh) = (Open(main: result.0, key: result.2), SHA256.hash(data: result.0.bytes), [])
        }
        return Opened(contents: result.1, notes: [])
    }

    /// In a folder of its own, which takes the place of `Vault` in one step when it is complete.
    private func build(replacing: Bool, _ fill: (URL) throws -> MainFile, then: () -> Void) throws {
        guard replacing || look() == .fresh else { throw Trouble.exists }
        let new = free("Vault new", "", in: home), mark = new.appendingPathComponent("unfinished")
        do {
            try disk.folder(new)
            try disk.write(Data(), to: mark)
            try disk.folder(new.appendingPathComponent("objects"))
            let m = try fill(new)
            for n in ["main.nvault", "second.nvault"] { try disk.write(m.bytes, to: new.appendingPathComponent(n)) }
            try disk.remove(mark)
        } catch {
            try? disk.removeFolder(new)
            throw error
        }
        try turn.withLock {
            guard FileManager.default.fileExists(atPath: folder.path) else { try disk.move(new, to: folder); return then() }
            try disk.swap(new, folder)
            then()
            // Now the old one has the other name. If this fails, the next start does it
            try? disk.move(new, to: free("Vault before", "", in: home))
        }
    }
    /// What a stop left behind while a vault was being built.
    private func tidyFolders() throws {
        for n in names(home) where n.hasPrefix("Vault new ") {
            let u = home.appendingPathComponent(n), has = names(u)
            if has.contains("unfinished") || (has.allSatisfy { $0 == "objects" || $0.hasPrefix(".new-") } && names(u.appendingPathComponent("objects")).isEmpty) { try disk.removeFolder(u) } else { try disk.move(u, to: free("Vault before", "", in: home)) }
        }
    }
}
