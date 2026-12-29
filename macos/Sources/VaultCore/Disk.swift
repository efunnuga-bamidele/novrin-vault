import Foundation

/// Does something slow on a thread of its own.
/// `Task.detached` has only as many threads as the Mac has cores: a few files on a server that does not answer would hold up everything else, also saving.
public func apart<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, any Error>) in
        let t = Thread { c.resume(with: Result { try autoreleasepool { try body() } }) }
        t.stackSize = 8 << 20
        t.qualityOfService = .userInitiated
        t.start()
    }
}

/// Every step that changes the disk. The tests stop it at each of them, as a crash would.
public final class Disk: @unchecked Sendable {
    /// Called before each step. After it has thrown once, nothing more is done.
    public var before: ((String) throws -> Void)?
    private var isDead = false
    private let turn = NSLock()
    public init() {}

    private func step(_ name: String) throws {
        try turn.withLock {
            if isDead { throw Trouble.stopped }
            do { try before?(name) } catch { isDead = true; throw error }
        }
    }
    static func fault(_ what: String, _ code: Int32 = errno) -> Trouble { .unreadable("\(what): \(String(cString: strerror(code))).") }

    /// Nil when there is no such file.
    public static func read(_ url: URL, most: Int) throws -> Data? {
        let f = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard f >= 0 else { if errno == ENOENT { return nil }; throw fault("“\(url.lastPathComponent)” cannot be read") }
        defer { close(f) }
        var s = stat()
        guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw Trouble.unreadable("“\(url.lastPathComponent)” is not a file.") }
        guard s.st_size <= most else { throw Trouble.tooLarge("“\(url.lastPathComponent)” is larger than \(most / 1_000_000) MB.") }
        return try read(f, count: Int(s.st_size), name: url.lastPathComponent)
    }
    static func read(_ f: Int32, count: Int, name: String) throws -> Data {
        var d = Data(count: count), at = 0
        while at < count {
            let n = d.withUnsafeMutableBytes { Darwin.read(f, $0.baseAddress! + at, min(count - at, 1 << 24)) }
            if n < 0 { if errno == EINTR { continue }; throw fault("“\(name)” cannot be read") }
            // Shorter than it said: somebody is changing it
            if n == 0 { throw Trouble.unreadable("“\(name)” changed while it was read.") }
            at += n
        }
        return d
    }

    public func folder(_ url: URL) throws {
        if (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory { return }
        try step("folder")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try sync(folder: url.deletingLastPathComponent())
    }
    /// On the disk itself, not only in its memory. Some disks and servers cannot do that; then as well as they can.
    private static func flush(_ f: Int32) throws { if fcntl(f, F_FULLFSYNC) != 0, fsync(f) != 0 { throw fault("The disk did not take it") } }
    private func sync(folder: URL) throws {
        let f = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard f >= 0 else { return }
        defer { close(f) }
        _ = fsync(f)
    }

    /// A file under a hidden name in the same folder, which becomes `url` in one step or never.
    public func write(to url: URL, _ parts: (_ put: (Data) throws -> Void) throws -> Void, check: (URL) throws -> Void) throws {
        let new = url.deletingLastPathComponent().appendingPathComponent(".new-\(UUID().uuidString)")
        try step("begin")
        let f = open(new.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard f >= 0 else { throw Self.fault("“\(url.lastPathComponent)” cannot be written") }
        var isOpen = true
        do {
            try parts { d in
                // In two pieces, so that the tests also see half a file
                for piece in [d.prefix(d.count / 2), d.suffix(d.count - d.count / 2)] where !piece.isEmpty {
                    try step("write")
                    try Self.write(piece, to: f)
                }
            }
            try step("flush")
            try Self.flush(f)
            isOpen = false
            guard close(f) == 0 else { throw Self.fault("“\(url.lastPathComponent)” cannot be written") }
            try check(new)
            try step("rename")
            guard rename(new.path, url.path) == 0 else { throw Self.fault("“\(url.lastPathComponent)” cannot be written") }
            try step("flush folder")
            try sync(folder: url.deletingLastPathComponent())
        } catch {
            if isOpen { close(f) }
            // After a stop nothing is tidied, as after a crash
            if (try? step("tidy")) != nil { unlink(new.path) }
            throw error
        }
    }
    public func write(_ d: Data, to url: URL) throws {
        try write(to: url, { try $0(d) }) { new in guard try Self.read(new, most: d.count) == d else { throw Trouble.unreadable("The disk gave back something else than was written.") } }
    }
    private static func write(_ d: Data, to f: Int32) throws {
        try d.withUnsafeBytes { b in
            var at = 0
            while at < b.count {
                let n = Darwin.write(f, b.baseAddress! + at, min(b.count - at, 1 << 24))
                if n < 0 { if errno == EINTR { continue }; throw fault("The file cannot be written") }
                at += n
            }
        }
    }
    /// Never over something that is there.
    func move(_ a: URL, to b: URL) throws {
        try step("move")
        guard renamex_np(a.path, b.path, UInt32(RENAME_EXCL)) == 0 else { throw Self.fault("“\(a.lastPathComponent)” cannot be renamed") }
        try step("flush folder")
        try sync(folder: b.deletingLastPathComponent())
    }
    func swap(_ a: URL, _ b: URL) throws {
        try step("swap")
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw Self.fault("“\(a.lastPathComponent)” cannot be put in place") }
        try step("flush folder")
        try sync(folder: b.deletingLastPathComponent())
    }
    func remove(_ url: URL) throws {
        try step("remove")
        guard unlink(url.path) == 0 || errno == ENOENT else { throw Self.fault("“\(url.lastPathComponent)” cannot be removed") }
    }
    func removeFolder(_ url: URL) throws { try step("remove"); try FileManager.default.removeItem(at: url) }
}
