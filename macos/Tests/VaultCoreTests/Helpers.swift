import Foundation
import Testing
@testable import VaultCore

let clock = Date(timeIntervalSince1970: 1_798_500_000)
let right = "a lamp in the harbour 9", other = "quiet otters read maps 4"

/// A folder of its own, deleted at the end.
final class Place {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("novrin-vault-test-\(UUID().uuidString)", isDirectory: true)
    var home: URL { url.appendingPathComponent("home", isDirectory: true) }
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    func vault(_ disk: Disk = Disk()) -> Vault { Vault(home: home, rounds: 10_000, disk: disk, now: { clock }) }
    /// Every file with its bytes.
    static func files(_ u: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        for case let f as URL in FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)! where (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            out[String(f.resolvingSymlinksInPath().path.dropFirst(u.resolvingSymlinksInPath().path.count + 1))] = try! Data(contentsOf: f)
        }
        return out
    }
}
extension Vault {
    func item(_ title: String, _ texts: [String]) throws -> Item {
        var i = Item(.document, title: title, now: clock)
        i.files = try texts.map { Paper(name: $0 + ".txt", type: .other, content: try put(Data($0.utf8))) }
        return i
    }
}
func flip(_ d: Data, _ n: Int, by x: UInt8 = 1) -> Data { var e = d; e[e.startIndex + n] ^= x; return e }
func trouble(_ body: () throws -> Void) -> Trouble? { do { try body(); return nil } catch { return error as? Trouble ?? .unreadable("\(error)") } }
func hex(_ s: String) -> Data { let t = s.filter { !$0.isWhitespace }; return Data(hex: t, count: t.count / 2)! }
