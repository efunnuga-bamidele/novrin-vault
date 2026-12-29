import Foundation

public typealias ID = String
public enum Limits {
    public static let file = 200_000_000, index = 128 << 20, items = 20_000, words = 2_000_000, readPages = 60, pixels = 200_000_000
    public static let rounds: ClosedRange<UInt32> = 10_000...50_000_000
    static let indexStep = 16_384, objectStep = 65_536
}
public func newID() -> ID { Crypto.random(16).hex }

/// Everything in the vault except the files themselves. This is the index of the format.
public struct Contents: Codable, Equatable, Sendable {
    public var format = 1
    public var items: [Item] = []
    public var settings = Settings()
    public init() {}
    public var objects: [Object] { items.flatMap { $0.files.flatMap { [$0.content] + ($0.words.map { [$0] } ?? []) } } }

    static func decode(_ d: Data) throws -> Contents {
        struct Head: Decodable { let format: Int }
        let j = JSONDecoder()
        guard let h = try? j.decode(Head.self, from: d) else { throw Trouble.damaged }
        guard h.format == 1 else { throw h.format > 1 ? Trouble.newer : Trouble.damaged }
        guard let c = try? j.decode(Contents.self, from: d) else { throw Trouble.damaged }
        try c.check()
        return c
    }
    func encode() throws -> Data {
        // What a reader would refuse is never written
        try check()
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let d = try e.encode(self)
        guard d.count <= Limits.index else { throw Trouble.tooLarge("There is too much text in the vault.") }
        return d
    }
    func check() throws {
        guard items.count <= Limits.items else { throw Trouble.tooLarge("More than \(Limits.items) entries.") }
        var ids = Set<ID>(), objects = Set<ID>()
        for i in items {
            for id in [i.id] + i.fields.map(\.id) + i.codes.map(\.id) + i.files.map(\.id) { guard Data(hex: id, count: 16) != nil, ids.insert(id).inserted else { throw Trouble.damaged } }
        }
        for o in self.objects { guard Data(hex: o.id, count: 16) != nil, objects.insert(o.id).inserted, o.key.count == 32, (0...Limits.file).contains(o.size) else { throw Trouble.damaged } }
        guard settings.isRight else { throw Trouble.damaged }
    }
}
/// A file on the disk with the key that opens it.
public struct Object: Codable, Equatable, Sendable {
    public var id: ID, key: Data, size: Int
}
public struct Settings: Codable, Equatable, Sendable {
    /// Minutes without a key or click.
    public var lockAfter = 5
    /// Seconds until a copied text is taken off the clipboard.
    public var clearAfter = 30
    public var reminds = false, remindDays = 30
    public var lastCopy: Int?
    public static let locks = [1, 2, 5, 10, 15, 30, 60], clears = [10, 30, 60, 120], days = [7, 14, 30, 60, 90, 180]
    var isRight: Bool { (1...1440).contains(lockAfter) && (5...3600).contains(clearAfter) && (1...3650).contains(remindDays) }
}
public enum Kind: String, Codable, CaseIterable, Sendable {
    case passport, id, contract, certificate, insurance, codes, note, document
    public var title: String {
        switch self { case .id: "ID Card"; case .passport: "Passport"; case .contract: "Contract"; case .certificate: "Certificate"; case .insurance: "Insurance"; case .codes: "Recovery Codes"; case .note: "Note"; case .document: "Document" }
    }
    /// The form it starts with: name and whether it is covered.
    public var form: [(String, Bool)] {
        switch self {
        case .passport: [("Name", false), ("Number", true), ("Nationality", false), ("Born", true), ("Issued by", false)]
        case .id: [("Name", false), ("Number", true), ("Born", true), ("Issued by", false)]
        case .contract: [("With", false), ("Contract number", true), ("Notice period", false), ("Amount", false)]
        case .certificate: [("Name", false), ("Number", false), ("Issued by", false)]
        case .insurance: [("Company", false), ("Policy number", true), ("Phone", false)]
        case .codes: [("Service", false), ("Account", true)]
        case .note, .document: []
        }
    }
    public var hasDates: Bool { self != .codes && self != .note }
}
public struct Field: Codable, Equatable, Sendable, Identifiable {
    public var id = newID(), name: String, value = "", isPrivate: Bool
    public init(_ name: String, _ value: String = "", isPrivate: Bool = false) { (self.name, self.value, self.isPrivate) = (name, value, isPrivate) }
}
public struct Code: Codable, Equatable, Sendable, Identifiable {
    public var id = newID(), text: String, used: Day?
    public init(_ text: String, used: Day? = nil) { (self.text, self.used) = (text, used) }
    /// Codes as a website shows them: one in each line, sometimes numbered or several in a line with wide gaps.
    public static func read(_ s: String) -> [Code] {
        s.split(whereSeparator: \.isNewline).flatMap { line -> [Code] in
            String(line).replacingOccurrences(of: "\t", with: "  ").components(separatedBy: "  ").compactMap { part in
                var t = part.trimmingCharacters(in: .whitespaces)
                if let r = t.range(of: #"^(\d{1,2}[.):]|[•*·–-])\s+"#, options: .regularExpression) { t.removeSubrange(r) }
                return t.isEmpty ? nil : Code(t)
            }
        }
    }
}
public struct Paper: Codable, Equatable, Sendable, Identifiable {
    public enum Form: String, Codable, Sendable { case pdf, picture, other }
    public var id = newID(), name: String, type: Form, content: Object
    /// The text in it, for the search.
    public var words: Object?
    public var isRead = false
    public init(name: String, type: Form, content: Object) { (self.name, self.type, self.content) = (name, type, content) }
}
public struct Item: Codable, Equatable, Sendable, Identifiable {
    public var id = newID(), kind: Kind, title: String, notes = ""
    public var fields: [Field], labels: [String] = [], isFavourite = false
    public var begins: Day?, expires: Day?
    public var codes: [Code] = [], files: [Paper] = []
    public var created: Int, changed: Int, deleted: Int?
    public init(_ kind: Kind, title: String = "", now: Date) {
        (self.kind, self.title, created, changed) = (kind, title, Int(now.timeIntervalSince1970), Int(now.timeIntervalSince1970))
        fields = kind.form.map { Field($0.0, isPrivate: $0.1) }
    }
    public var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled \(kind.title)" : title }
    public var openCodes: Int { codes.count { $0.used == nil } }

    /// One label once, whatever its capitals.
    public mutating func add(label: String) {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty, !labels.contains(where: { $0.compare(l, options: .caseInsensitive) == .orderedSame }) else { return }
        labels.append(l)
    }
}

// MARK: Finding

public enum Search {
    public static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
    /// Everything in an item that can be found. `words`: object id to the text in a file.
    public static func hay(_ i: Item, words: [ID: String]) -> String {
        var all = [i.title, i.kind.title, i.notes] + i.labels
        for f in i.fields { all += [f.name, f.value] }
        all += i.codes.map(\.text)
        for f in i.files { all.append(f.name); if let w = f.words.flatMap({ words[$0.id] }) { all.append(w) } }
        all += [i.begins, i.expires].compactMap { $0?.text }
        return fold(all.joined(separator: "\n"))
    }
    /// Each word of the question, anywhere. Numbers are also found without their gaps.
    public static func fits(_ hay: String, _ question: String) -> Bool { fold(question).split(whereSeparator: \.isWhitespace).allSatisfy { hay.contains($0) } }
}
public enum Expiry {
    /// What has run out or does so within `days`, the first one first.
    public static func soon(_ c: Contents, today: Day, days: Int) -> [Item] {
        c.items.filter { i in i.deleted == nil && i.expires.map { $0.since(today) <= days } == true }.sorted { ($0.expires!, $0.name, $0.id) < ($1.expires!, $1.name, $1.id) }
    }
    /// The days for reminders: before the end by the chosen time, and by a week. Only days, nothing else leaves the vault.
    public static func reminders(_ c: Contents, after today: Day) -> [Day] {
        guard c.settings.reminds else { return [] }
        let ends = c.items.filter { $0.deleted == nil }.compactMap(\.expires)
        return Array(Set(ends.flatMap { [$0.adding(-c.settings.remindDays), $0.adding(-7)] }.filter { $0 > today }).sorted().prefix(40))
    }
    public static let reminder = "Something in your vault runs out soon. Open Novrin Vault to see what."
}
