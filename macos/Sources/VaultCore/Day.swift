import Foundation

/// A day in the calendar, without a time or a zone.
public struct Day: Hashable, Comparable, Codable, Sendable {
    public let year, month, day: Int
    private static let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    /// Nil when there is no such day.
    public init?(_ y: Int, _ m: Int, _ d: Int) {
        let c = DateComponents(year: y, month: m, day: d)
        guard (1...9999).contains(y), (1...12).contains(m), (1...31).contains(d), let date = Self.calendar.date(from: c), Self.calendar.component(.day, from: date) == d else { return nil }
        (year, month, day) = (y, m, d)
    }
    public init(_ date: Date, in zone: TimeZone) {
        var c = Self.calendar
        c.timeZone = zone
        let p = c.dateComponents([.year, .month, .day], from: date)
        (year, month, day) = (min(9999, max(1, p.year!)), p.month!, p.day!)
    }
    public init?(text: String) {
        let p = text.split(separator: "-", omittingEmptySubsequences: false)
        guard p.map(\.count) == [4, 2, 2], text.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }) else { return nil }
        self.init(Int(p[0])!, Int(p[1])!, Int(p[2])!)
    }
    public var text: String { String(format: "%04d-%02d-%02d", year, month, day) }
    private var date: Date { Self.calendar.date(from: DateComponents(year: year, month: month, day: day))! }
    public func noon(in zone: TimeZone) -> Date {
        var c = Self.calendar
        c.timeZone = zone
        return c.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }
    public func adding(_ days: Int) -> Day { Day(Self.calendar.date(byAdding: .day, value: days, to: date)!, in: TimeZone(identifier: "UTC")!) }
    /// How many days from `other` to this one.
    public func since(_ other: Day) -> Int { Self.calendar.dateComponents([.day], from: other.date, to: date).day! }
    public static func < (a: Day, b: Day) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }
    public init(from d: any Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        guard let day = Day(text: s) else { throw Trouble.damaged }
        self = day
    }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode(text) }
}
