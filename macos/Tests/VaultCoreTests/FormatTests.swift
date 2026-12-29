import CryptoKit
import Foundation
import Testing
@testable import VaultCore

@Suite struct BlockTests {
    // The NIST and RFC numbers show that Apple's functions are called the right way round
    @Test func aes256gcm() throws {
        // McGrew and Viega, test case 16: 256-bit key with additional data
        let key = SymmetricKey(data: hex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308"))
        let plain = hex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
        let aad = hex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
        let text = hex("522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662")
        let tag = hex("76fc6ece0f4e1768cddf8853bb2d551b"), nonce = hex("cafebabefacedbaddecaf888")
        #expect(try Crypto.open(nonce: nonce, text: text, tag: tag, key, aad) == plain)
        let box = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        #expect(box.ciphertext == text && box.tag == tag)
    }
    @Test func pbkdf2sha512() throws {
        // Widely published; the long form of the first is in the tests of several libraries
        #expect(try Crypto.slowKey(Data("password".utf8), salt: Data("salt".utf8), rounds: 1) == SymmetricKey(data: hex("867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252")))
        #expect(try Crypto.slowKey(Data("password".utf8), salt: Data("salt".utf8), rounds: 4096) == SymmetricKey(data: hex("d197b1b33db0143e018b12f3d1d1479e6cdebdcc97c5c0f87f6902e072f457b5")))
    }
    @Test func hkdfAndSha() {
        // RFC 5869, test case 1
        let k = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(repeating: 11, count: 22)), salt: hex("000102030405060708090a0b0c"), info: hex("f0f1f2f3f4f5f6f7f8f9"), outputByteCount: 42)
        #expect(k == SymmetricKey(data: hex("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")))
        // Apple's form without a salt is the one with 32 zeros, as the RFC says
        let v = SymmetricKey(data: Data(repeating: 7, count: 32))
        #expect(Crypto.indexKey(v) == HKDF<SHA256>.deriveKey(inputKeyMaterial: v, salt: Data(count: 32), info: Data("novrin-vault 1 index".utf8), outputByteCount: 32))
        #expect(Data(SHA256.hash(data: Data("abc".utf8))).hex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    @Test func packing() throws {
        for n in [0, 1, 7, 8, 9, 55, 56, 57, 64, 200] {
            let d = Crypto.random(n), p = Crypto.pack(d, to: 64)
            #expect(p.count % 64 == 0 && p.count - 8 - n < 64)
            #expect(try Crypto.unpack(p, multiple: 64) == d)
            if p.count > n + 8 { #expect(trouble { _ = try Crypto.unpack(flip(p, p.count - 1), multiple: 64) } == .damaged) }
        }
        var huge = Crypto.pack(Data([1]), to: 64)
        huge.replaceSubrange(0..<8, with: Data(repeating: 255, count: 8))
        #expect(trouble { _ = try Crypto.unpack(huge, multiple: 64) } == .damaged)
        #expect(trouble { _ = try Crypto.unpack(Crypto.pack(Data([1]), to: 128), multiple: 64) } == .damaged)
        #expect(trouble { _ = try Crypto.unpack(Data(), multiple: 64) } == .damaged)
    }
    @Test func nothingIsUsedTwice() throws {
        let id = Crypto.random(16), key = SymmetricKey(size: .bits256), slot = try Slot.make(.password, secret: Data("x".utf8), rounds: 10_000, vaultKey: key, start: MainFile.start(id))
        var nonces = Set<Data>(), keys = Set<Data>()
        for n in 1...200 {
            let m = try MainFile.make(Contents(), id: id, revision: UInt64(n), slots: [slot], vaultKey: key)
            nonces.insert(m.bytes[134..<146])
            let (o, d) = try ObjectFile.make(Data([1]), vault: id)
            nonces.insert(d[44..<56]); keys.insert(o.key); keys.insert(Data(o.id.utf8))
        }
        #expect(nonces.count == 400 && keys.count == 400)
    }
}

@Suite struct SecretTests {
    @Test func recoveryCode() throws {
        for _ in 0..<200 {
            let c = RecoveryCode()
            #expect(c.secret.count == 32 && c.text.count == 44)
            #expect(RecoveryCode(typed: c.text) == c)
            #expect(RecoveryCode(typed: " " + c.text.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")) == c)
            #expect(RecoveryCode(typed: String(c.text.dropLast())) == nil)
            var a = Array(c.text); let n = [0, 10, 25, 43].randomElement()!; a[n] = a[n] == "7" ? "8" : "7"
            #expect(RecoveryCode(typed: String(a)) == nil)
        }
        #expect(RecoveryCode(typed: "") == nil && RecoveryCode(typed: "UUUU") == nil)
    }
    @Test func passwords() {
        for p in ["short", "aaaaaaaaaaaa", "1234567890", "Password12", "qwertzuiop", "abababababab"] { #expect(Password.problem(p) != nil, "\(p)") }
        for p in [right, other, "Müller-Straße 12", "password managers are fine 77"] { #expect(Password.problem(p) == nil, "\(p)") }
        let all = Set((0..<500).map { _ in Password.suggestion() })
        #expect(all.count == 500 && all.allSatisfy { $0.count == 29 && Password.problem($0) == nil })
    }
    @Test func sameLettersSameBytes() { #expect(Password.bytes("u\u{308}ber") == Password.bytes("\u{fc}ber")) }
    @Test func touchWrap() throws {
        // A key in the memory instead of the Secure Enclave: no finger, nothing kept
        let k = P256.KeyAgreement.PrivateKey(), id = Crypto.random(16), v = SymmetricKey(size: .bits256)
        let d = try Wrap.seal(v, vault: id, to: k.publicKey, stored: Data("here".utf8)), f = try Wrap.file(d)
        #expect(f.key == Data("here".utf8))
        #expect(try Wrap.open(f, vault: id, with: k) == v)
        #expect(throws: (any Error).self) { try Wrap.open(f, vault: Crypto.random(16), with: k) }
        #expect(throws: (any Error).self) { try Wrap.open(f, vault: id, with: P256.KeyAgreement.PrivateKey()) }
        for n in 0..<f.sealed.count { var g = f; g.sealed = flip(f.sealed, n); #expect(throws: (any Error).self) { try Wrap.open(g, vault: id, with: k) } }
        #expect(d.range(of: v.withUnsafeBytes { Data($0) }) == nil)
    }
}

@Suite struct ByteTests {
    private static let id = Crypto.random(16), key = SymmetricKey(size: .bits256)
    private static let code = RecoveryCode()
    private static func file(_ c: Contents = Contents(), revision: UInt64 = 5) throws -> MainFile {
        let start = MainFile.start(id)
        let slots = [try Slot.make(.password, secret: Password.bytes(right), rounds: 10_000, vaultKey: key, start: start), try Slot.make(.recovery, secret: Data(code.secret.utf8), rounds: 10_000, vaultKey: key, start: start)]
        return try MainFile.make(c, id: id, revision: revision, slots: slots, vaultKey: key)
    }
    private func mended(_ d: Data) -> Data { let b = Data(d.prefix(d.count - 32)); return b + Data(SHA256.hash(data: b)) }

    @Test func mainFile() throws {
        let m = try Self.file()
        #expect(try m.vaultKey(.password(right)) == Self.key && m.vaultKey(.recovery(Self.code)) == Self.key)
        #expect(trouble { _ = try m.vaultKey(.password(other)) } == .wrong && trouble { _ = try m.vaultKey(.recovery(RecoveryCode())) } == .wrong)
        #expect(try m.contents(Self.key) == Contents())
        #expect(trouble { _ = try m.contents(SymmetricKey(size: .bits256)) } == .damaged)
    }
    @Test func everyByteOfTheMainFile() throws {
        let m = try Self.file(), d = m.bytes
        var missed: [Int] = []
        for n in d.indices {
            // As the disk damages it
            if (try? MainFile(flip(d, n))) != nil { missed.append(n) }
            // As somebody changes it who also makes the checksum right: then the encryption has to notice
            guard n < d.count - 32 else { continue }
            if let f = try? MainFile(mended(flip(d, n, by: 128))), (try? f.contents(Self.key)) != nil { missed.append(n) }
        }
        #expect(missed.isEmpty)
        for n in [0, 1, 40, 200, d.count - 1] { #expect((try? MainFile(d.prefix(n))) == nil) }
        #expect((try? MainFile(d + [0])) == nil && (try? MainFile(mended(d + [0]))) == nil)
    }
    @Test func slotsAreBoundToTheVault() throws {
        // Each changed byte of the password slot ends the opening by password
        let d = try Self.file().bytes
        var opened: [Int] = []
        for n in Array(8..<28) + Array(37..<134) where n % 3 == 0 || n < 45 {
            // More rounds would only be slow
            if (38..<41).contains(n) { continue }
            if let f = try? MainFile(mended(flip(d, n))), (try? f.vaultKey(.password(right))) != nil { opened.append(n) }
        }
        #expect(opened.isEmpty)
    }
    @Test func newerIsNotDamaged() throws {
        var d = try Self.file().bytes
        d[11] = 2
        #expect(trouble { _ = try MainFile(d) } == .damaged)
        #expect(trouble { _ = try MainFile(mended(d)) } == .newer)
    }
    @Test func roundsHaveLimits() throws {
        var d = try Self.file().bytes
        for r in [UInt32(0), 9_999, 50_000_001, .max] {
            var b = Data(); b.add(r)
            d.replaceSubrange(38..<42, with: b)
            #expect(trouble { _ = try MainFile(mended(d)) } == .damaged)
        }
    }
    @Test func everyByteOfAnObject() throws {
        let text = Data("Policy 4711".utf8), (o, d) = try ObjectFile.make(text, vault: Self.id)
        #expect(d.count == 65_536 + 72)
        #expect(try ObjectFile.open(d, o, vault: Self.id) == text)
        #expect(d.indices.filter { (try? ObjectFile.open(flip(d, $0), o, vault: Self.id)) != nil }.isEmpty)
        #expect((try? ObjectFile.open(d, o, vault: Crypto.random(16))) == nil)
        #expect((try? ObjectFile.open(d + [0], o, vault: Self.id)) == nil && (try? ObjectFile.open(d.dropLast(), o, vault: Self.id)) == nil)
        // Another object under this name, and this one under another name
        let (p, e) = try ObjectFile.make(text, vault: Self.id)
        #expect((try? ObjectFile.open(e, o, vault: Self.id)) == nil && (try? ObjectFile.open(d, p, vault: Self.id)) == nil)
        for n in [0, 1, 65_528, 65_529, 200_000] { let d = Crypto.random(n), (o, e) = try ObjectFile.make(d, vault: Self.id); #expect(try ObjectFile.open(e, o, vault: Self.id) == d) }
    }
    @Test func aStrangeIndexIsRefused() throws {
        var i = Item(.note, now: clock)
        i.id = "../../../etc"
        var c = Contents(); c.items = [i]
        #expect(trouble { _ = try Self.file(c) } == .damaged)
        let a = Item(.note, now: clock)
        c.items = [a, a]
        #expect(trouble { _ = try c.encode() } == .damaged)
        #expect(trouble { _ = try Contents.decode(Data(#"{"format":2}"#.utf8)) } == .newer)
        #expect(trouble { _ = try Contents.decode(Data(#"{"format":1}"#.utf8)) } == .damaged)
    }
}
@Suite struct ModelTests {
    @Test func days() {
        #expect(Day(2027, 2, 29) == nil && Day(2028, 2, 29) != nil && Day(text: "2028-2-9") == nil && Day(text: "2028-02-09")?.text == "2028-02-09")
        let d = Day(2026, 12, 29)!
        #expect(d.adding(3).text == "2027-01-01" && d.adding(3).since(d) == 3 && d.adding(-400).since(d) == -400)
        for z in ["Pacific/Kiritimati", "America/Los_Angeles", "Africa/Lagos"].map({ TimeZone(identifier: $0)! }) { #expect(Day(d.noon(in: z), in: z) == d) }
    }
    @Test func codes() {
        #expect(Code.read("1. abcd-efgh\n 2) ijkl mnop \n\n• 12345678\nx1  y2\tz3").map(\.text) == ["abcd-efgh", "ijkl mnop", "12345678", "x1", "y2", "z3"])
        #expect(Code.read("12 34 56 78").map(\.text) == ["12 34 56 78"])
    }
    @Test func finding() {
        var i = Item(.insurance, title: "Haus Zürich", now: clock)
        i.fields[1].value = "AB 99-12"; i.labels = ["Home"]; i.codes = [Code("zebra-1")]; i.expires = Day(2027, 3, 4)
        var p = Paper(name: "scan.pdf", type: .pdf, content: Object(id: newID(), key: Data(count: 32), size: 0))
        p.words = Object(id: newID(), key: Data(count: 32), size: 0)
        i.files = [p]
        let h = Search.hay(i, words: [p.words!.id: "Water damage"])
        for q in ["zurich", "ab 99", "HOME", "zebra", "2027-03", "scan", "damage water", "insurance", ""] { #expect(Search.fits(h, q), "\(q)") }
        #expect(!Search.fits(h, "zurich fire"))
    }
    @Test func runsOut() {
        let today = Day(2026, 12, 29)!
        var c = Contents()
        for (n, days) in [-3, 0, 20, 31, 400].enumerated() { var i = Item(.passport, title: "P\(n)", now: clock); i.expires = today.adding(days); c.items.append(i) }
        c.items[2].deleted = 1
        #expect(Expiry.soon(c, today: today, days: 30).map(\.title) == ["P0", "P1"])
        #expect(Expiry.reminders(c, after: today).isEmpty)
        c.settings.reminds = true
        #expect(Expiry.reminders(c, after: today).map { $0.since(today) } == [1, 24, 370, 393])
        #expect(!Expiry.reminder.contains("P"))
    }
    @Test func labels() {
        var i = Item(.note, now: clock)
        for l in [" Work ", "work", "", "Home"] { i.add(label: l) }
        #expect(i.labels == ["Work", "Home"])
    }
    @Test func safeNames() {
        #expect(Intake.safeName("../../a:b\n.pdf") == "-.-..-a-b-.pdf" || !Intake.safeName("../../a:b\n.pdf").contains("/"))
        #expect(Intake.safeName("") == "File" && !Intake.safeName(".hidden").hasPrefix(".") && Intake.safeName(String(repeating: "x", count: 900)).count == 100)
    }
}
