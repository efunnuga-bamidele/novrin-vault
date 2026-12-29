import CryptoKit
import Foundation

/// The whole vault as one file. Everything in it is encrypted already. Design 2.5.
enum SafeCopy {
    static let magic = Data("NOVRINVC".utf8)

    static func write(to url: URL, _ main: MainFile, _ c: Contents, disk: Disk, object: (Object) throws -> Data, key: SymmetricKey, stop: () -> Bool, progress: (Double) -> Void) throws {
        let all = c.objects.sorted { $0.id < $1.id }, whole = Double(max(1, all.reduce(0) { $0 + ObjectFile.size($1.size) })) * 2
        var done = 0.0
        func tick(_ o: Object) throws { done += Double(ObjectFile.size(o.size)); progress(done / whole); if stop() { throw Trouble.stopped } }
        try disk.write(to: url, { put in
            var sum = SHA256()
            func add(_ d: Data) throws { sum.update(data: d); try put(d) }
            var head = magic
            head.add(UInt32(1))
            head.add(UInt64(main.bytes.count))
            try add(head)
            try add(main.bytes)
            var n = Data()
            n.add(UInt32(all.count))
            try add(n)
            for o in all {
                try autoreleasepool {
                    let d = try object(o)
                    var h = Data(hex: o.id, count: 16)!
                    h.add(UInt64(d.count))
                    try add(h)
                    try add(d)
                    try tick(o)
                }
            }
            try put(Data(sum.finalize()))
        }, check: { new in _ = try read(new, .key(key)) { o, _ in try tick(o) } })
    }

    /// Reads and checks everything. `each` gets every object file after it was opened once.
    static func read(_ url: URL, _ secret: Secret, each: (Object, Data) throws -> Void) throws -> (MainFile, Contents, SymmetricKey) {
        let r = try Stream(url)
        guard try r.take(8) == magic else { throw Trouble.damaged }
        guard try r.u32() == 1 else { throw Trouble.newer }
        let length = try r.u64()
        guard length <= UInt64(MainFile.most) else { throw Trouble.damaged }
        let main = try MainFile(try r.take(length)), key = try main.vaultKey(secret), c = try main.contents(key)
        let all = c.objects.sorted { $0.id < $1.id }
        guard try r.u32() == all.count else { throw Trouble.damaged }
        for o in all {
            try autoreleasepool {
                guard try r.take(16).hex == o.id, try r.u64() == UInt64(ObjectFile.size(o.size)) else { throw Trouble.damaged }
                let d = try r.take(UInt64(ObjectFile.size(o.size)))
                _ = try ObjectFile.open(d, o, vault: main.id)
                try each(o, d)
            }
        }
        let sum = r.digest
        guard try r.take(32) == sum, r.left == 0 else { throw Trouble.damaged }
        return (main, c, key)
    }

    /// Reads a file in order. Not mapped into memory: a disk that is pulled out would end the app.
    private final class Stream {
        private let f: Int32, name: String
        private(set) var left: UInt64
        private var sum = SHA256()
        init(_ url: URL) throws {
            name = url.lastPathComponent
            f = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard f >= 0 else { throw errno == ENOENT ? Trouble.missing : Disk.fault("“\(name)” cannot be read") }
            var s = stat()
            guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { close(f); throw Trouble.unreadable("“\(name)” is not a file.") }
            left = UInt64(s.st_size)
        }
        deinit { close(f) }
        var digest: Data { Data(sum.finalize()) }
        func take(_ n: UInt64) throws -> Data {
            guard n <= left else { throw Trouble.damaged }
            let d = try Disk.read(f, count: Int(n), name: name)
            left -= n
            sum.update(data: d)
            return d
        }
        func u32() throws -> UInt32 { var r = Reader(try take(4)); return try r.u32() }
        func u64() throws -> UInt64 { var r = Reader(try take(8)); return try r.u64() }
    }
}
