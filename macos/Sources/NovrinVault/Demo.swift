#if DEBUG
import AppKit
import CryptoKit
import NovrinKit
import SwiftUI
import VaultCore

/// Asks nobody: the key lies in the file. Only for invented vaults.
struct PretendFingers: Fingers {
    var isThere: Bool { true }
    func wrap(_ key: SymmetricKey, vault id: Data) throws -> Data { let k = P256.KeyAgreement.PrivateKey(); return try Wrap.seal(key, vault: id, to: k.publicKey, stored: k.rawRepresentation) }
    func unwrap(_ file: Data, vault id: Data) throws -> SymmetricKey { let f = try Wrap.file(file); return try Wrap.open(f, vault: id, with: try P256.KeyAgreement.PrivateKey(rawRepresentation: f.key)) }
}
@MainActor final class PretendReminders: Reminding { var days: [Day] = []; func ask() async -> Bool { true }; func set(_ d: [Day], zone: TimeZone) { days = d } }

/// `NOVRIN_DEMO=1`, a picture or the self-test: invented papers in a folder of their own, with a clipboard of their own. The password is `demo of the vault`.
@MainActor enum Demo {
    private static let e = ProcessInfo.processInfo.environment
    static let password = "demo of the vault"
    static let folder: AppFolder? = {
        if let own = SelfTest.folder { return AppFolder(url: own.appendingPathComponent("data", isDirectory: true)) }
        guard e["NOVRIN_DEMO"] != nil || e["NOVRIN_SNAPSHOT"] != nil else { return nil }
        return AppFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent("novrin-vault-demo-\(getpid())", isDirectory: true))
    }()
    static let board = NSPasteboard(name: .init("org.novrin.vault.demo.\(getpid())"))
    static let reminders = PretendReminders()
    static let world = World(now: { Date(timeIntervalSince1970: 1_798_538_400) }, zone: { TimeZone(identifier: "Europe/London")! }, rounds: 10_000, fingers: PretendFingers(), reminders: reminders)
    /// Only ever the folder made above.
    static func cleanUp() { board.releaseGlobally(); if SelfTest.folder == nil, let f = folder?.url, f.lastPathComponent.hasPrefix("novrin-vault-demo-") { try? FileManager.default.removeItem(at: f) } }

    static func pdf(_ lines: [String]) -> Data {
        let d = NSMutableData(), c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: nil, nil)!
        for page in 1...2 {
            c.beginPDFPage(nil)
            for (n, l) in (lines + ["", "Page \(page) of 2"]).enumerated() {
                c.textPosition = CGPoint(x: 70, y: 700 - Double(n) * 30)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: [.font: NSFont.systemFont(ofSize: n == 0 ? 26 : 14, weight: n == 0 ? .semibold : .regular)])), c)
            }
            c.endPDFPage()
        }
        c.closePDF()
        return d as Data
    }
    static func picture() -> Data {
        let v = ImageRenderer(content: ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(red: 0.75, green: 0.87, blue: 0.95), Color(red: 0.95, green: 0.9, blue: 0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(alignment: .top, spacing: 26) {
                Image(systemName: "person.crop.rectangle.fill").font(.system(size: 130)).foregroundStyle(.gray)
                VStack(alignment: .leading, spacing: 12) { Text("SPECIMEN ID CARD").font(.system(size: 30, weight: .bold)); Text("Ada Example").font(.system(size: 28)); Text("X12-345-678").font(.system(size: 26, design: .monospaced)) }
            }.foregroundStyle(.black).padding(40)
        }.frame(width: 720, height: 420))
        return NSBitmapImageRep(cgImage: v.cgImage!).representation(using: .png, properties: [:])!
    }
    static func fill(_ own: AppFolder) {
        let scene = e["NOVRIN_SCENE"] ?? ""
        guard scene != "fresh", SelfTest.folder == nil else { return }
        let v = Vault(home: own.url, rounds: 10_000, now: world.now)
        var c = try! v.create(password: password).contents
        let now = world.now(), today = world.today
        func add(_ k: Kind, _ t: String, _ values: [String], labels: [String] = [], days: Int? = nil, star: Bool = false, _ more: (inout Item) -> Void = { _ in }) {
            var i = Item(k, title: t, now: now)
            for (n, x) in values.enumerated() where n < i.fields.count { i.fields[n].value = x }
            (i.labels, i.expires, i.isFavourite) = (labels, days.map(today.adding), star)
            more(&i)
            c.items.append(i)
        }
        add(.passport, "Passport Ada", ["Ada Example", "P00 123 456", "Utopian", "1 March 1984", "City of Utopia"], labels: ["Travel", "Ada"], days: 21, star: true) { $0.begins = today.adding(-3630); $0.notes = "The new photo is in the drawer." }
        add(.id, "ID card Ada", ["Ada Example", "X12-345-678", "1 March 1984", "City of Utopia"], labels: ["Ada"], days: 900) { i in i.files = [Paper(name: "id-card.png", type: .picture, content: try! v.put(picture()))] }
        add(.contract, "Flat, Harbour Street 5", ["Harbour Homes Ltd", "HH-2201", "3 months", "1,150 a month"], labels: ["Home"], days: 400, star: true) { i in i.files = [Paper(name: "Rental contract.pdf", type: .pdf, content: try! v.put(pdf(["Rental contract", "Between Harbour Homes Ltd and Ada Example", "The flat has three rooms, a kitchen and a bath.", "The rent is due on the first day of each month."])))] }
        add(.insurance, "Household insurance", ["Utopia Mutual", "UM 77 1234", "0800 000 000"], labels: ["Home"], days: 5)
        add(.codes, "Mail account", ["Example Mail", "ada@example.org"], labels: ["Online"], star: true) { i in i.codes = ["7hq2-kd93", "m4tt-0pzx", "9w1c-rr5e", "b8ny-64qa", "zz3f-h2lm", "05vk-u7js"].enumerated().map { Code($1, used: $0 < 2 ? today.adding(-40) : nil) } }
        add(.certificate, "First aid course", ["Ada Example", "FA-9", "Red Cross Utopia"], days: -12)
        add(.note, "Where the spare keys are", []) { $0.notes = "With the neighbour on the second floor." }
        add(.document, "Old gym contract", []) { $0.deleted = Int(now.timeIntervalSince1970) }
        _ = try! v.save(c)
        _ = try! v.newRecovery(c)
        v.lock()
        if scene == "damaged" { for u in [v.mainFile, v.secondFile] { try! Data("not a vault".utf8).write(to: u) } }
    }
}

/// `NOVRIN_SNAPSHOT=out.png` draws the window with invented papers into a file and quits, without showing it.
/// `NOVRIN_SCENE` names the page, `NOVRIN_SIZE` is `1200x740` or `smallest`, `NOVRIN_LOOK` is `light` or `dark`.
@MainActor enum Snapshot {
    static func runIfAsked(_ app: AppDelegate) -> Bool {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["NOVRIN_SNAPSHOT"] else { return false }
        Task {
            let m = app.model, w = app.window, scene = e["NOVRIN_SCENE"] ?? "all"
            w.setFrameAutosaveName("")
            let size = e["NOVRIN_SIZE"] == "smallest" ? [w.contentMinSize.width, w.contentMinSize.height] : (e["NOVRIN_SIZE"] ?? "1200x740").split(separator: "x").compactMap { Double($0) }
            w.setContentSize(NSSize(width: size[0], height: size[1]))
            (w.alphaValue, w.ignoresMouseEvents) = (0, true)
            w.orderFrontRegardless()
            if !["fresh", "locked", "damaged"].contains(scene) { await m.open(.password(Demo.password)) }
            @MainActor func find(_ s: String) -> Item { m.contents.items.first { $0.title.hasPrefix(s) }! }
            switch scene {
            case "item": m.chosen = find("Passport").id
            case "codes": m.chosen = find("Mail").id
            case "edit": m.chosen = find("Mail").id; m.startEditing()
            case "pdf": m.chosen = find("Flat").id; m.viewing = find("Flat").files[0].id
            case "picture": m.chosen = find("ID").id; m.viewing = find("ID").files[0].id
            case "soon": m.section = .soon
            case "deleted": m.section = .deleted
            case "settings": m.section = .settings
            case "export": m.chosen = find("Flat").id; m.question = .export(item: find("Flat").id, file: find("Flat").files[0].id)
            case "sheet": m.section = .settings; await m.makeSheet()
            case "password": m.section = .settings; m.question = .password(.change)
            case "paper":
                let v = SheetPaper(RecoveryCode(), m.today), r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                Demo.cleanUp(); exit(0)
            default: break
            }
            try? await Task.sleep(for: .seconds(1))
            if let y = e["NOVRIN_SCROLL"].flatMap(Double.init) {
                @MainActor func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
                if let s = all(w.contentView!).first(where: { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 40 }) { s.contentView.scroll(to: NSPoint(x: 0, y: y)); s.reflectScrolledClipView(s.contentView) }
                try? await Task.sleep(for: .seconds(0.4))
            }
            if let view = w.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            Demo.cleanUp()
            exit(0)
        }
        return true
    }
}
enum SelfTest {
    static let folder: URL? = nil
    @MainActor static func runIfAsked(_ app: AppDelegate) -> Bool { false }
}
#endif
