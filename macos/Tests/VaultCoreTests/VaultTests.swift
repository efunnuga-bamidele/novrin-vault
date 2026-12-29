import AppKit
import CryptoKit
import Foundation
import Testing
@testable import VaultCore

@Suite struct VaultTests {
    /// Three saves: "one", then "two", then a third item. Both main files are the same.
    private func filled(_ p: Place) throws -> (Contents, RecoveryCode) {
        let v = p.vault()
        #expect(v.look() == .fresh)
        var c = try v.create(password: right).contents
        c.items = [try v.item("one", ["first text", "more text"])]
        #expect(try v.save(c).isEmpty)
        c.items.append(try v.item("two", ["second text"]))
        #expect(try v.save(c).isEmpty)
        let (code, notes) = try v.newRecovery(c)
        #expect(notes.isEmpty && v.hasRecovery)
        return (c, code)
    }
    private func texts(_ v: Vault, _ c: Contents) throws -> [String] { try c.items.flatMap(\.files).map { String(decoding: try v.get($0.content), as: UTF8.self) } }

    @Test func roundTrip() throws {
        let p = Place(), (c, code) = try filled(p)
        let v = p.vault()
        #expect(v.look() == .locked(hasRecovery: true, hasTouch: false))
        #expect(trouble { _ = try v.open(.password(other)) } == .wrong && !v.isOpen)
        #expect(trouble { _ = try v.save(c) } == .notOpen && trouble { _ = try v.put(Data()) } == .notOpen)
        let o = try v.open(.password(right))
        #expect(o.contents == c && o.notes.isEmpty)
        #expect(try texts(v, c) == ["first text", "more text", "second text"])
        #expect(try v.check(.password(right)) && !v.check(.password(other)))
        v.lock()
        #expect(!v.isOpen && trouble { _ = try v.get(c.objects[0]) } == .notOpen)
        #expect(try v.open(.recovery(code)).contents == c)
        // Only the user may read any of it
        for f in Place.files(p.home).keys { #expect((try FileManager.default.attributesOfItem(atPath: p.home.appendingPathComponent(f).path)[.posixPermissions] as? Int) == 0o600, "\(f)") }
        #expect((try FileManager.default.attributesOfItem(atPath: v.folder.path)[.posixPermissions] as? Int) == 0o700)
    }
    @Test func onlyOneApp() throws {
        let p = Place(), a = p.vault(), b = p.vault()
        #expect(try a.claim() && !b.claim())
    }
    @Test func aSecondVaultNeedsAYes() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        #expect(trouble { _ = try v.create(password: other) } == .exists)
        #expect(try v.open(.password(right)).contents == c)
        v.lock()
        _ = try v.create(password: other, replacing: true)
        #expect(v.earlierVaults.count == 1)
        // The old one is whole
        let q = Place()
        try FileManager.default.createDirectory(at: q.home, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: v.earlierVaults[0], to: q.vault().folder)
        let w = q.vault()
        #expect(try texts(w, w.open(.password(right)).contents).count == 3)
    }

    // MARK: Damage

    @Test(arguments: ["main.nvault", "second.nvault"]) func oneDamagedFile(_ name: String) throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault(), u = v.folder.appendingPathComponent(name)
        let bad = flip(try Data(contentsOf: u), 300)
        try bad.write(to: u)
        #expect(trouble { _ = try v.open(.password(other)) } == .wrong)
        #expect(try Data(contentsOf: u) == bad)
        let o = try v.open(.password(right))
        #expect(o.contents == c && o.notes == [.damagedCopy])
        // Kept, and both files are whole again
        let all = Place.files(v.folder)
        #expect(all.filter { $0.key.contains("set aside") }.map(\.value) == [bad])
        #expect(all["main.nvault"] == all["second.nvault"])
        // Nothing is cleaned away while that file is there
        var d = c; d.items.removeLast()
        _ = try v.save(d)
        #expect(Place.files(v.objectFolder).count == 3)
    }
    @Test(arguments: ["main.nvault", "second.nvault"]) func oneMissingFile(_ name: String) throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        try FileManager.default.removeItem(at: v.folder.appendingPathComponent(name))
        let o = try v.open(.password(right))
        #expect(o.contents == c && o.notes == [.missingCopy])
        #expect(try Data(contentsOf: v.mainFile) == Data(contentsOf: v.secondFile))
    }
    /// Changed by somebody who also makes the checksum right.
    @Test func forgedMain() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        var d = flip(try Data(contentsOf: v.mainFile), 30)
        d = d.dropLast(32) + Data(SHA256.hash(data: d.dropLast(32)))
        try d.write(to: v.mainFile)
        let o = try v.open(.password(right))
        #expect(o.contents == c && o.notes == [.damagedCopy])
        #expect(Place.files(v.folder).filter { $0.key.contains("set aside") }.map(\.value) == [d])
    }
    @Test func bothDamagedOrNewer() throws {
        for newer in [false, true] {
            let p = Place(); _ = try filled(p)
            let v = p.vault()
            for u in [v.mainFile, v.secondFile] {
                var d = try Data(contentsOf: u)
                d[11] = 2
                if newer { d = d.dropLast(32) + Data(SHA256.hash(data: d.dropLast(32))) }
                try d.write(to: u)
                if newer { break }
            }
            let before = Place.files(p.home)
            #expect(v.look() == .trouble(newer ? .newer : .damaged))
            #expect(trouble { _ = try v.open(.password(right)) } == (newer ? .newer : .damaged))
            #expect(trouble { _ = try v.create(password: other) } == .exists)
            #expect(Place.files(p.home) == before)
        }
    }
    @Test func bothMissing() throws {
        let p = Place(); _ = try filled(p)
        let v = p.vault()
        for u in [v.mainFile, v.secondFile] { try FileManager.default.removeItem(at: u) }
        #expect(v.look() == .trouble(.missing) && trouble { _ = try v.create(password: other) } == .exists)
        #expect(Place.files(v.objectFolder).count == 3)
    }
    @Test func oldPartsAreNoticed() throws {
        let p = Place(), v = p.vault()
        var c = try v.create(password: right).contents
        c.items = [try v.item("one", ["first"])]
        _ = try v.save(c)
        let old = try Data(contentsOf: v.mainFile)
        c.items.append(try v.item("two", ["second"]))
        _ = try v.save(c)
        v.lock()
        try old.write(to: v.mainFile)
        let o = try v.open(.password(right))
        #expect(o.contents == c && o.notes == [.oldMain])
        #expect(try Data(contentsOf: v.mainFile) != old && texts(v, c) == ["first", "second"])
        // An object that is missing or was swapped
        v.lock()
        let a = v.objectFolder.appendingPathComponent(c.objects[0].id + ".nvo"), b = v.objectFolder.appendingPathComponent(c.objects[1].id + ".nvo")
        let (x, y) = (try Data(contentsOf: a), try Data(contentsOf: b))
        try x.write(to: b); try y.write(to: a)
        _ = try v.open(.password(right))
        for i in 0..<2 { #expect(trouble { _ = try v.get(c.objects[i]) } == .damaged) }
        v.lock()
        try FileManager.default.removeItem(at: a)
        #expect(try v.open(.password(right)).notes == [.lacking(1)])
        #expect(trouble { _ = try v.get(c.objects[0]) } == .missing)
    }
    @Test func oldSlotsDoNotFitANewIndex() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        _ = try v.open(.password(right))
        let old = try Data(contentsOf: v.mainFile)
        _ = try v.change(password: other, renew: false, c)
        var d = try Data(contentsOf: v.mainFile)
        // The old password slot on the new index
        d.replaceSubrange(37..<134, with: old[37..<134])
        d = d.dropLast(32) + Data(SHA256.hash(data: d.dropLast(32)))
        let m = try MainFile(d)
        #expect(trouble { _ = try m.contents(try m.vaultKey(.password(right))) } == .damaged)
    }
    @Test func anOldFileWithTheOldPassword() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        _ = try v.open(.password(right))
        let old = try Data(contentsOf: v.mainFile)
        var d = c; d.items.append(try v.item("three", ["third"]))
        _ = try v.save(d)
        _ = try v.change(password: other, renew: false, d)
        v.lock()
        try old.write(to: v.secondFile)
        // The new password: nothing to say, the second file is only behind
        #expect(try v.open(.password(other)).notes.isEmpty)
        v.lock()
        try old.write(to: v.mainFile)
        let before = Place.files(p.home)
        #expect(trouble { _ = try v.open(.password(right)) } == .onlyOlder && Place.files(p.home) == before)
        let o = try v.open(.password(right), evenOlder: true)
        #expect(o.contents == c && o.notes.contains(.usedOlder))
        // The newer state is kept, with its objects
        #expect(Place.files(v.folder).keys.contains { $0.hasPrefix("second set aside") } && Place.files(v.objectFolder).count == 4)
    }

    // MARK: Saving

    @Test func anotherProgramChangedIt() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        _ = try v.open(.password(right))
        try Data("something else".utf8).write(to: v.mainFile)
        var d = c; d.items[0].title = "new"
        #expect(try v.save(d) == [.changedElsewhere])
        #expect(try v.save(d).isEmpty)
        #expect(Place.files(v.folder).values.contains(Data("something else".utf8)))
        v.lock()
        #expect(try v.open(.password(right)).contents == d)
    }
    @Test func deletingTakesTheKeysAndTheFiles() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        _ = try v.open(.password(right))
        // Not yet named by an index: it stays
        let loose = try v.put(Data("loose".utf8))
        var d = c; d.items.removeFirst()
        _ = try v.save(d)
        #expect(Set(Place.files(v.objectFolder).keys) == Set([d.objects[0].id, loose.id].map { $0 + ".nvo" }))
        // The next start knows that nobody wants it
        v.lock()
        try Data("mine".utf8).write(to: v.objectFolder.appendingPathComponent("a note of the user.txt"))
        _ = try v.open(.password(right))
        #expect(Set(Place.files(v.objectFolder).keys) == [d.objects[0].id + ".nvo", "a note of the user.txt"])
    }
    @Test func changingThePassword() throws {
        let p = Place(), (c, code) = try filled(p), v = p.vault()
        _ = try v.open(.password(right))
        try v.setTouch { k, id in try Wrap.seal(k, vault: id, to: P256.KeyAgreement.PrivateKey().publicKey, stored: Data()) }
        #expect(try v.change(password: other, renew: false, c).isEmpty)
        v.lock()
        #expect(trouble { _ = try v.open(.password(right)) } == .wrong)
        #expect(try v.open(.recovery(code)).contents == c && v.hasTouch)
        let key = try MainFile(Data(contentsOf: v.mainFile)).vaultKey(.recovery(code))
        #expect(try v.change(password: right, renew: true, c).isEmpty)
        #expect(!v.hasTouch && !v.hasRecovery)
        v.lock()
        #expect(trouble { _ = try v.open(.recovery(code)) } == .wrong && trouble { _ = try v.open(.password(other)) } == .wrong && trouble { _ = try v.open(.key(key)) } == .wrong)
        #expect(try texts(v, v.open(.password(right)).contents).count == 3)
        #expect(try Data(contentsOf: v.mainFile) == Data(contentsOf: v.secondFile))
    }
    @Test func aNewSheetEndsTheOldOne() throws {
        let p = Place(), (c, old) = try filled(p), v = p.vault()
        _ = try v.open(.password(right))
        let (new, _) = try v.newRecovery(c)
        v.lock()
        #expect(trouble { _ = try v.open(.recovery(old)) } == .wrong)
        #expect(try v.open(.recovery(new)).contents == c)
    }
    @Test func touchKey() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault(), k = P256.KeyAgreement.PrivateKey()
        _ = try v.open(.password(right))
        try v.setTouch { try Wrap.seal($0, vault: $1, to: k.publicKey, stored: Data()) }
        v.lock()
        #expect(v.look() == .locked(hasRecovery: true, hasTouch: true))
        let (d, id) = try v.touch()
        #expect(try v.open(.key(try Wrap.open(try Wrap.file(d), vault: id, with: k))).contents == c)
        v.lock()
        // An old key must not bring back an old second file
        #expect(trouble { _ = try v.open(.key(SymmetricKey(size: .bits256))) } == .wrong)
    }
    @Test func changesKeptWhileLocked() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault()
        _ = try v.open(.password(right))
        var d = c; d.items[0].notes = "not saved yet"
        let s = try v.sealed(d)
        #expect(s.range(of: Data("not saved".utf8)) == nil)
        #expect(v.unsealed(s) == d)
        v.lock()
        #expect(v.unsealed(s) == nil)
        _ = try v.open(.password(right))
        #expect(v.unsealed(s) == d)
        _ = try v.save(c)
        #expect(v.unsealed(s) == nil)
    }

    // MARK: Stopping at every step

    private struct Stop: Error {}
    /// Runs `work` again and again, stopped one step later each time, and looks at what a new start finds.
    private func atEveryStep(_ prepare: (Place) throws -> Void, _ work: (Vault) throws -> Void, _ look: (Vault, _ ended: Bool, _ step: String) throws -> Void) throws -> Int {
        for n in 0... {
            let p = Place(), disk = Disk()
            try prepare(p)
            let v = p.vault(disk)
            var left = n, name = "end"
            disk.before = { s in if left == 0 { name = s; throw Stop() }; left -= 1 }
            var ended = false
            do { try work(v); ended = left > 0 || name == "end" } catch is Stop {} catch Trouble.stopped {}
            v.lock()
            let w = p.vault()
            _ = try w.claim()
            try look(w, ended, "\(n) \(name)")
            // After a tidy start nothing of the stopped run is left
            #expect(!Place.files(p.home).keys.contains { $0.contains(".new-") || $0.contains("unfinished") }, "\(n) \(name)")
            if name == "end" { return n }
        }
        return 0
    }
    @Test func stoppedWhileSaving() throws {
        var before = Contents(), after = Contents()
        var sawOld = false, sawNew = false
        let steps = try atEveryStep({ p in before = try filled(p).0 }, { v in
            var c = try v.open(.password(right)).contents
            // Something new, and something deleted for ever
            c.items.removeFirst()
            after = c
            let i = try v.item("three", ["third text"])
            after.items.append(i)
            _ = try v.save(after)
        }, { (w: Vault, ended: Bool, step: String) throws -> Void in
            let o = try w.open(.password(right))
            #expect(o.contents == before || o.contents == after, "\(step)")
            #expect(!ended || o.contents == after, "\(step)")
            #expect(o.notes.isEmpty, "\(step) \(o.notes)")
            #expect(try texts(w, o.contents).count == (o.contents == after ? 2 : 3), "\(step)")
            #expect(Place.files(w.objectFolder).count == o.contents.objects.count, "\(step)")
            if o.contents == after { sawNew = true } else { sawOld = true }
        })
        #expect(steps > 15 && sawOld && sawNew, "\(steps) \(sawOld) \(sawNew)")
    }
    @Test func stoppedWhileChangingThePassword() throws {
        var c = Contents()
        for renew in [false, true] {
            let steps = try atEveryStep({ p in c = try filled(p).0 }, { v in
                _ = try v.open(.password(right))
                _ = try v.change(password: other, renew: renew, c)
            }, { (w: Vault, ended: Bool, step: String) throws -> Void in
                // One of the two fits, never none and never both
                let a = trouble { _ = try w.open(.password(right)) }
                w.lock()
                let b = trouble { _ = try w.open(.password(other)) }
                #expect(a == nil && b == .wrong && !ended || a != nil && b == nil, "\(step) \(String(describing: a)) \(String(describing: b))")
            })
            #expect(steps > 8)
        }
    }
    @Test func stoppedWhileMakingOrBringingBack() throws {
        let q = Place(), (c, _) = try filled(q), copy = q.url.appendingPathComponent("copy.novrinvault")
        do { let v = q.vault(); _ = try v.open(.password(right)); try v.writeCopy(to: copy) }
        _ = try atEveryStep({ _ in }, { _ = try $0.create(password: right) }, { (w: Vault, ended: Bool, step: String) throws -> Void in
            if w.look() == .fresh { #expect(!ended, "\(step)") } else { #expect(try w.open(.password(right)).contents == Contents(), "\(step)") }
        })
        let steps = try atEveryStep({ p in _ = try p.vault().create(password: other) }, { _ = try $0.restore(from: copy, .password(right)) }, { (w: Vault, ended: Bool, step: String) throws -> Void in
            if let o = try? w.open(.password(right)) {
                #expect(try o.contents == c && texts(w, c).count == 3, "\(step)")
                #expect(w.earlierVaults.count == 1, "\(step)")
            } else { #expect(!ended, "\(step)"); #expect(try w.open(.password(other)).contents == Contents(), "\(step)") }
        })
        #expect(steps > 25)
    }

    // MARK: Safe copy

    @Test func safeCopy() throws {
        let p = Place(), (c, code) = try filled(p), v = p.vault(), copy = p.url.appendingPathComponent("copy.novrinvault")
        _ = try v.open(.password(right))
        #expect(trouble { try v.writeCopy(to: v.folder.appendingPathComponent("x.novrinvault")) } != nil)
        try v.writeCopy(to: copy)
        let q = Place(), w = q.vault()
        #expect(trouble { _ = try w.restore(from: copy, .password(other)) } == .wrong && w.look() == .fresh)
        #expect(try w.restore(from: copy, .recovery(code)).contents == c)
        #expect(try texts(w, c) == ["first text", "more text", "second text"])
        #expect(try w.save(c).isEmpty)
        w.lock()
        #expect(try w.open(.password(right)).notes.isEmpty)
        // Stopped by the user: no half file is left
        let half = p.url.appendingPathComponent("half.novrinvault")
        #expect(trouble { try v.writeCopy(to: half, stop: { true }) } == .stopped)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: p.url.path)) == ["home", "copy.novrinvault"])
    }
    @Test func everyByteOfASafeCopy() throws {
        let p = Place(), v = p.vault(), copy = p.url.appendingPathComponent("copy.novrinvault"), bad = p.url.appendingPathComponent("bad.novrinvault")
        var c = try v.create(password: right).contents
        c.items = [try v.item("one", ["a", "b"])]
        _ = try v.save(c)
        try v.writeCopy(to: copy)
        let d = try Data(contentsOf: copy)
        let main = 20 + Int(try Data(contentsOf: v.mainFile).count)
        // All of the frame, and samples of what is encrypted; each byte of that is in the other tests
        let frame = Array(0..<20) + Array(main..<main + 28) + Array((main + 28 + 65_608)..<(main + 52 + 65_608)) + Array(d.count - 32..<d.count)
        let samples = stride(from: 20, to: d.count, by: 1_499)
        for n in frame + Array(samples) {
            if (57..<61).contains(n) { continue }
            for mend in [false, true] where !(mend && n >= d.count - 32) {
                var e = flip(d, n)
                if mend { e = e.dropLast(32) + Data(SHA256.hash(data: e.dropLast(32))) }
                try e.write(to: bad)
                #expect(trouble { _ = try SafeCopy.read(bad, .password(right)) { _, _ in } } != nil, "byte \(n)")
            }
        }
        for e in [d + [0], d.dropLast(), d.prefix(10), Data()] { try e.write(to: bad); #expect(trouble { _ = try SafeCopy.read(bad, .password(right)) { _, _ in } } != nil) }
        #expect(try SafeCopy.read(copy, .password(right)) { _, _ in }.1 == c)
    }
    @Test func aDamagedFileIsNamedInTheCopy() throws {
        let p = Place(), (c, _) = try filled(p), v = p.vault(), copy = p.url.appendingPathComponent("copy.novrinvault")
        _ = try v.open(.password(right))
        try Data("old copy".utf8).write(to: copy)
        let u = v.objectFolder.appendingPathComponent(c.objects[2].id + ".nvo")
        try flip(try Data(contentsOf: u), 5000).write(to: u)
        guard case .damagedFile(let s) = trouble({ try v.writeCopy(to: copy) }) else { Issue.record("no word"); return }
        #expect(s.contains("second text.txt") && s.contains("two"))
        #expect(try Data(contentsOf: copy) == Data("old copy".utf8))
    }

    // MARK: Nothing in plain

    @Test func nothingInPlain() throws {
        let p = Place(), v = p.vault(), mark = "Zebrafink-Ausweis"
        var c = try v.create(password: "Zebrafink-Ausweis password").contents
        var i = try v.item(mark, [mark + " content"])
        i.fields = [Field(mark, mark, isPrivate: true)]; i.notes = mark; i.labels = [mark]; i.codes = [Code(mark)]; i.expires = Day(2027, 5, 6)
        i.files[0].words = try v.put(Data(mark.utf8))
        c.items = [i]
        _ = try v.save(c)
        let (code, _) = try v.newRecovery(c)
        _ = try v.change(password: "Zebrafink-Ausweis password 2", renew: false, c)
        try v.writeCopy(to: p.url.appendingPathComponent("copy.novrinvault"))
        // Leftovers of a stopped save as well
        let disk = Disk(); var n = 0
        let w = Vault(home: p.home, rounds: 10_000, disk: disk)
        _ = try w.open(.password("Zebrafink-Ausweis password 2"))
        disk.before = { s in n += 1; if n == 4 { throw Trouble.stopped } }
        _ = trouble { _ = try w.put(Data(mark.utf8)) }
        let files = Place.files(p.url)
        #expect(files.keys.contains { $0.contains(".new-") } && files.count >= 6)
        var needles = [Data(mark.utf8), Data(mark.lowercased().utf8), mark.data(using: .utf16LittleEndian)!, mark.data(using: .utf16BigEndian)!, Data("2027-05-06".utf8), Data("fields".utf8), Data("passport".utf8), Data(code.secret.utf8), Data(code.secret.prefix(8).utf8)]
        needles += c.objects.flatMap { [$0.key, Data($0.key.base64EncodedString().utf8)] }
        for (name, d) in files { for x in needles { #expect(d.range(of: x) == nil, "\(name)") } }
        #expect(!files.keys.contains { $0.lowercased().contains("zebra") })
    }
}

@Suite struct ReadingTests {
    @Test func aPDFWithText() throws {
        let d = NSMutableData(), c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: nil, nil)!
        for t in ["Rental contract", "Page two"] {
            c.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: [CGRect(x: 0, y: 0, width: 400, height: 200)], count: MemoryLayout<CGRect>.size)] as CFDictionary)
            c.textPosition = CGPoint(x: 30, y: 100)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 30, nil)])), c)
            c.endPDFPage()
        }
        c.closePDF()
        #expect(Intake.form(of: d as Data) == .pdf)
        let p = try Pages(d as Data, .pdf)
        #expect(p.count == 2 && p.shape(0) == 0.5)
        #expect(p.words().contains("Rental contract") && p.words().contains("Page two"))
        let i = try #require(p.image(0, width: 800))
        #expect(i.width == 800 && i.height == 400)
        #expect(p.words(stop: { true }) == "")
    }
    @Test func aPicture() throws {
        let c = CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let d = NSMutableData(), to = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(to, c.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(to))
        #expect(Intake.form(of: d as Data) == .picture)
        let p = try Pages(d as Data, .picture)
        #expect(p.count == 1 && abs(p.shape(0) - 1 / 3) < 0.01 && p.image(0, width: 150)?.width == 150)
    }
    @Test func others() throws {
        #expect(Intake.form(of: Data("hello".utf8)) == .other && Intake.form(of: Data()) == .other)
        #expect((try? Pages(Data("%PDF-1.4 broken".utf8), .pdf)) == nil && (try? Pages(Data("x".utf8), .picture)) == nil)
        let p = Place(), u = p.url.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: u)
        #expect(try Intake.read(u) == Data("x".utf8))
        #expect((try? Intake.read(p.url)) == nil && (try? Intake.read(p.url.appendingPathComponent("none"))) == nil)
        // Reading leaves the original as it was
        #expect(try Data(contentsOf: u) == Data("x".utf8))
    }
}

/// A real program, killed at random while it saves.
@Suite(.serialized) struct KillTests {
    private static let hammer = Bundle(for: Place.self).bundleURL.deletingLastPathComponent().appendingPathComponent("VaultHammer")
    @Test func killedAtRandom() throws {
        let p = Place()
        do { _ = try p.vault().create(password: "hammer and nail 7") }
        var last = 0, rounds = 0
        for n in 0..<30 {
            let run = Process(), out = Pipe()
            (run.executableURL, run.arguments, run.standardOutput) = (Self.hammer, [p.home.path], out)
            try run.run()
            // First until it saves, then a random while: this does not depend on how busy the Mac is
            var seen = Data()
            while seen.split(separator: 10).count < 2 + n % 4 {
                let d = out.fileHandleForReading.availableData
                if d.isEmpty { break }
                seen += d
            }
            usleep(UInt32.random(in: 0...40_000))
            kill(run.processIdentifier, SIGKILL)
            run.waitUntilExit()
            seen += out.fileHandleForReading.readDataToEndOfFile()
            let lines = String(decoding: seen, as: UTF8.self).split(separator: "\n")
            #expect(!lines.contains { $0.hasPrefix("failed") }, "\(lines)")
            // Each run found all that the one before had finished
            let start = try #require(lines.first { $0.hasPrefix("open ") }.flatMap { Int($0.dropFirst(5)) })
            #expect(start >= last, "run \(n)")
            last = lines.compactMap { $0.hasPrefix("saved ") ? Int($0.dropFirst(6)) : nil }.last ?? start
            if last > start { rounds += 1 }
            let v = p.vault(), o = try v.open(.password("hammer and nail 7"))
            #expect(o.notes.isEmpty, "\(o.notes)")
            #expect((o.contents.items.compactMap { Int($0.title) }.max() ?? 0) >= last)
            for f in o.contents.items.flatMap(\.files) {
                let k = Int(f.name.dropFirst(5))!
                #expect(try v.get(f.content) == Data(repeating: UInt8(k % 251), count: 1 + k * 7919 % 200_000))
            }
        }
        #expect(rounds > 20)
    }
}

/// `tools/read-vault.py` was written from the design alone and uses nothing of Apple's.
@Suite struct SecondReaderTests {
    private struct Found: Decodable { let revision: Int, vault: String, index: Contents, objects: [String: String] }
    private func read(_ u: URL, _ secret: String, recovery: Bool = false) throws -> (Int32, Data) {
        let tool = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../tools/read-vault.py").standardizedFileURL
        let run = Process(), out = Pipe(), into = Pipe()
        run.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        run.arguments = ["-I", tool.path, "--pure", u.path] + (recovery ? ["--recovery"] : [])
        (run.standardOutput, run.standardInput, run.standardError) = (out, into, FileHandle.nullDevice)
        try run.run()
        try into.fileHandleForWriting.write(contentsOf: Data((secret + "\n").utf8))
        try into.fileHandleForWriting.close()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        run.waitUntilExit()
        return (run.terminationStatus, d)
    }
    @Test func bothReadTheSame() throws {
        let p = Place(), v = p.vault(), copy = p.url.appendingPathComponent("copy.novrinvault"), secret = "Käse und Brot 1234"
        var c = try v.create(password: secret).contents
        var i = try v.item("Reisepass „Ünïcode“ 🛂", ["one", "two"])
        i.expires = Day(2031, 2, 28); i.labels = ["a/b"]; i.codes = [Code("q-1", used: Day(2026, 1, 2))]; i.fields = Item(.passport, now: clock).fields; i.notes = "line\nline"; i.deleted = 5
        i.files[0].words = try v.put(Data("wörds".utf8))
        c.items = [i, Item(.note, title: "x", now: clock)]
        c.settings.lastCopy = 7
        _ = try v.save(c)
        let (code, _) = try v.newRecovery(c)
        try v.writeCopy(to: copy)
        var sums: [String: String] = [:]
        for o in c.objects { sums[o.id] = Data(SHA256.hash(data: try v.get(o))).hex }
        for (u, s, r) in [(v.folder, secret, false), (copy, secret, false), (copy, code.text, true)] {
            let (status, d) = try read(u, s, recovery: r)
            #expect(status == 0)
            let f = try JSONDecoder().decode(Found.self, from: d)
            #expect(f.revision == 3 && f.index == c && f.objects == sums)
        }
        let (status, d) = try read(copy, "Käse und Brot 1235")
        #expect(status == 3 && d.isEmpty)
        try flip(try Data(contentsOf: copy), 400).write(to: copy)
        #expect(try read(copy, secret).0 == 2)
    }
}
