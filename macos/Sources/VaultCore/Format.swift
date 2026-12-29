import CryptoKit
import Foundation

/// One way of opening: the vault key, encrypted for a password or a recovery code.
struct Slot: Equatable, Sendable {
    enum Kind: UInt8 { case password = 1, recovery = 2 }
    static let size = 97
    let kind: Kind, rounds: UInt32
    let salt, nonce, wrapped, tag: Data
    private static func head(_ k: Kind, _ rounds: UInt32, _ salt: Data) -> Data { var d = Data([k.rawValue]); d.add(rounds); d.append(salt); return d }
    var bytes: Data { Self.head(kind, rounds, salt) + nonce + wrapped + tag }

    static func make(_ kind: Kind, secret: Data, rounds: UInt32, vaultKey: SymmetricKey, start: Data) throws -> Slot {
        let salt = Crypto.random(32), key = try Crypto.slowKey(secret, salt: salt, rounds: rounds)
        let s = try vaultKey.withUnsafeBytes { try Crypto.seal(Data($0), key, start + head(kind, rounds, salt)) }
        return Slot(kind: kind, rounds: rounds, salt: salt, nonce: s.nonce, wrapped: s.text, tag: s.tag)
    }
    static func read(_ r: inout Reader) throws -> Slot {
        guard let kind = Kind(rawValue: try r.u8()) else { throw Trouble.damaged }
        let rounds = try r.u32()
        guard Limits.rounds.contains(rounds) else { throw Trouble.damaged }
        return Slot(kind: kind, rounds: rounds, salt: try r.take(32), nonce: try r.take(12), wrapped: try r.take(32), tag: try r.take(16))
    }
    func open(_ secret: Data, start: Data) throws -> SymmetricKey {
        let key = try Crypto.slowKey(secret, salt: salt, rounds: rounds)
        guard let k = try? Crypto.open(nonce: nonce, text: wrapped, tag: tag, key, start + Self.head(kind, rounds, salt)) else { throw Trouble.wrong }
        return SymmetricKey(data: k)
    }
}

/// `main.nvault`: slots and the encrypted index. Design 2.1.
struct MainFile: Sendable {
    static let magic = Data("NOVRINVM".utf8), most = Limits.index + 100_000
    let id: Data, revision: UInt64, slots: [Slot]
    private let aad, nonce, text, tag: Data
    /// The whole file.
    let bytes: Data

    static func start(_ id: Data) -> Data { var d = magic; d.add(UInt32(1)); d.append(id); return d }
    var start: Data { Self.start(id) }

    init(_ d: Data) throws {
        var r = Reader(d)
        guard d.count > 32 + 45, try r.take(8) == Self.magic else { throw Trouble.damaged }
        guard Data(SHA256.hash(data: d.prefix(d.count - 32))) == d.suffix(32) else { throw Trouble.damaged }
        guard try r.u32() == 1 else { throw Trouble.newer }
        id = try r.take(16)
        revision = try r.u64()
        let n = try r.u8()
        guard revision > 0, (1...2).contains(n) else { throw Trouble.damaged }
        slots = try (0..<n).map { _ in try Slot.read(&r) }
        guard slots.map(\.kind) == (n == 1 ? [.password] : [.password, .recovery]) else { throw Trouble.damaged }
        nonce = try r.take(12)
        let length = try r.u64()
        guard length <= UInt64(Self.most) else { throw Trouble.damaged }
        aad = Data(d.prefix(r.at - d.startIndex))
        text = try r.take(Int(length))
        tag = try r.take(16)
        guard r.left == 32 else { throw Trouble.damaged }
        bytes = d
    }

    static func make(_ c: Contents, id: Data, revision: UInt64, slots: [Slot], vaultKey: SymmetricKey) throws -> MainFile {
        let plain = Crypto.pack(try c.encode(), to: Limits.indexStep), nonce = Crypto.random(12)
        var d = start(id)
        d.add(revision)
        d.append(UInt8(slots.count))
        slots.forEach { d.append($0.bytes) }
        d.append(nonce)
        d.add(UInt64(plain.count))
        // The nonce is part of what is authenticated, so it is made first
        let b = try AES.GCM.seal(plain, using: Crypto.indexKey(vaultKey), nonce: AES.GCM.Nonce(data: nonce), authenticating: d)
        d.append(b.ciphertext)
        d.append(b.tag)
        d.append(Data(SHA256.hash(data: d)))
        let f = try MainFile(d)
        // Read again before it may replace anything
        guard try f.contents(vaultKey) == c else { throw Trouble.damaged }
        return f
    }

    func has(_ k: Slot.Kind) -> Bool { slots.contains { $0.kind == k } }
    /// Slow. `wrong` when the secret does not fit.
    func vaultKey(_ s: Secret) throws -> SymmetricKey {
        let kind: Slot.Kind, bytes: Data
        switch s {
        case .key(let k): return k
        case .password(let p): (kind, bytes) = (.password, Password.bytes(p))
        case .recovery(let c): (kind, bytes) = (.recovery, Data(c.secret.utf8))
        }
        guard let slot = slots.first(where: { $0.kind == kind }) else { throw Trouble.wrong }
        return try slot.open(bytes, start: start)
    }
    func contents(_ vaultKey: SymmetricKey) throws -> Contents {
        guard let plain = try? Crypto.open(nonce: nonce, text: text, tag: tag, Crypto.indexKey(vaultKey), aad) else { throw Trouble.damaged }
        return try Contents.decode(try Crypto.unpack(plain, multiple: Limits.indexStep))
    }
}

/// `objects/….nvo`: one file with a key of its own. Design 2.2.
enum ObjectFile {
    static let magic = Data("NOVRINVO".utf8), extra = 72
    static var most: Int { (Limits.file + 8) / Limits.objectStep * Limits.objectStep + Limits.objectStep + extra }
    private static func head(_ vault: Data, _ id: ID) throws -> Data {
        guard let i = Data(hex: id, count: 16) else { throw Trouble.damaged }
        var d = magic
        d.add(UInt32(1))
        return d + vault + i
    }
    static func size(_ content: Int) -> Int { (content + 8 + Limits.objectStep - 1) / Limits.objectStep * Limits.objectStep + extra }
    static func make(_ content: Data, vault: Data) throws -> (Object, Data) {
        guard content.count <= Limits.file else { throw Trouble.tooLarge("A file can have up to \(Limits.file / 1_000_000) MB.") }
        let key = SymmetricKey(size: .bits256), o = Object(id: newID(), key: key.withUnsafeBytes { Data($0) }, size: content.count)
        let head = try head(vault, o.id), s = try Crypto.seal(Crypto.pack(content, to: Limits.objectStep), key, head)
        return (o, head + s.nonce + s.text + s.tag)
    }
    static func open(_ d: Data, _ o: Object, vault: Data) throws -> Data {
        guard d.count == size(o.size), o.key.count == 32 else { throw Trouble.damaged }
        var r = Reader(d)
        let head = try head(vault, o.id)
        guard try r.take(44) == head else { throw Trouble.damaged }
        let nonce = try r.take(12), text = try r.take(r.left - 16), tag = try r.take(16)
        guard let plain = try? Crypto.open(nonce: nonce, text: text, tag: tag, SymmetricKey(data: o.key), head) else { throw Trouble.damaged }
        let content = try Crypto.unpack(plain, multiple: Limits.objectStep)
        guard content.count == o.size else { throw Trouble.damaged }
        return content
    }
}
