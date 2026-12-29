import CommonCrypto
import CryptoKit
import Foundation

/// The building blocks, all from Apple. docs/design.md, sections 2 and 3, says how they are used.
public enum Crypto {
    public static func random(_ count: Int) -> Data {
        var d = Data(count: count)
        let status = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        // Without random bytes nothing may be encrypted
        precondition(status == errSecSuccess, "The system gave no random bytes")
        return d
    }
    /// PBKDF2-HMAC-SHA512, 32 bytes. Slow on purpose.
    public static func slowKey(_ secret: Data, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        defer { out.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
        let status = secret.withUnsafeBytes { s in
            salt.withUnsafeBytes { t in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), s.bindMemory(to: CChar.self).baseAddress, s.count, t.bindMemory(to: UInt8.self).baseAddress, t.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), rounds, &out, out.count)
            }
        }
        guard status == kCCSuccess else { throw Trouble.unreadable("The key could not be made (\(status)).") }
        return SymmetricKey(data: out)
    }
    public static func indexKey(_ vaultKey: SymmetricKey) -> SymmetricKey { HKDF<SHA256>.deriveKey(inputKeyMaterial: vaultKey, info: Data("novrin-vault 1 index".utf8), outputByteCount: 32) }

    /// Nonce, encrypted bytes and tag, always with a new random nonce.
    static func seal(_ plain: Data, _ key: SymmetricKey, _ aad: Data) throws -> (nonce: Data, text: Data, tag: Data) {
        let b = try AES.GCM.seal(plain, using: key, authenticating: aad)
        return (Data(b.nonce), b.ciphertext, b.tag)
    }
    static func open(nonce: Data, text: Data, tag: Data, _ key: SymmetricKey, _ aad: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: text, tag: tag), using: key, authenticating: aad)
    }

    // MARK: Packing, so that sizes say little

    static func pack(_ d: Data, to multiple: Int) -> Data {
        var out = Data(capacity: (d.count + 8 + multiple) / multiple * multiple)
        out.add(UInt64(d.count))
        out.append(d)
        out.append(Data(count: (multiple - out.count % multiple) % multiple))
        return out
    }
    static func unpack(_ d: Data, multiple: Int) throws -> Data {
        var r = Reader(d)
        let n = try r.u64()
        guard d.count % multiple == 0, n <= UInt64(d.count - 8), d.count - 8 - Int(n) < multiple else { throw Trouble.damaged }
        let content = try r.take(Int(n))
        guard try r.take(r.left).allSatisfy({ $0 == 0 }) else { throw Trouble.damaged }
        return content
    }
}

extension Data {
    mutating func add(_ n: UInt64) { Swift.withUnsafeBytes(of: n.bigEndian) { append(contentsOf: $0) } }
    mutating func add(_ n: UInt32) { Swift.withUnsafeBytes(of: n.bigEndian) { append(contentsOf: $0) } }
    public var hex: String { map { String(format: "%02x", $0) }.joined() }
    /// Exactly `count` bytes in small hex digits.
    public init?(hex s: String, count: Int) {
        let u = Array(s.utf8)
        guard u.count == 2 * count else { return nil }
        func digit(_ c: UInt8) -> UInt8? { switch c { case 48...57: c - 48; case 97...102: c - 87; default: nil } }
        self.init(capacity: count)
        for i in 0..<count { guard let a = digit(u[2 * i]), let b = digit(u[2 * i + 1]) else { return nil }; append(a << 4 | b) }
    }
}

/// Reads bytes in order and never past the end.
struct Reader {
    private let d: Data
    private(set) var at: Int
    init(_ d: Data) { (self.d, at) = (d, d.startIndex) }
    var left: Int { d.endIndex - at }
    mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, n <= left else { throw Trouble.damaged }
        defer { at += n }
        return Data(d[at..<at + n])
    }
    private mutating func number(_ n: Int) throws -> UInt64 { try take(n).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func u8() throws -> UInt8 { UInt8(try number(1)) }
    mutating func u32() throws -> UInt32 { UInt32(try number(4)) }
    mutating func u64() throws -> UInt64 { try number(8) }
}

public enum Trouble: Error, Equatable, LocalizedError {
    /// Wrong password, recovery code or finger.
    case wrong
    case damaged, newer, missing, notOpen, exists, stopped
    /// The password fits only the older of the two main files.
    case onlyOlder
    case unreadable(String), tooLarge(String), damagedFile(String)
    public var errorDescription: String? {
        switch self {
        case .wrong: "That does not open the vault."
        case .damaged: "The file is damaged or was changed."
        case .newer: "The file comes from a newer version of Novrin Vault."
        case .missing: "The file is not there."
        case .notOpen: "The vault is locked."
        case .exists: "There is a vault already."
        case .stopped: "It was stopped before the end."
        case .onlyOlder: "This password opens only the older of the two copies of the vault."
        case .unreadable(let s), .tooLarge(let s), .damagedFile(let s): s
        }
    }
}
