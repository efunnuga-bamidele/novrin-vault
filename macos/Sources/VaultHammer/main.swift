import Foundation
import VaultCore

// Opens the vault in the given folder and saves without end. The tests kill it at random points.
// It prints a number only when that state is on the disk.
guard CommandLine.arguments.count == 2 else { exit(2) }
let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let vault = Vault(home: home, rounds: 10_000)
do {
    guard try vault.claim() else { exit(3) }
    var c = try vault.open(.password("hammer and nail 7")).contents
    var n = c.items.compactMap { Int($0.title) }.max() ?? 0
    print("open \(n)"); fflush(stdout)
    while true {
        n += 1
        var i = Item(.document, title: "\(n)", now: Date())
        let d = Data(repeating: UInt8(n % 251), count: 1 + n * 7919 % 200_000)
        i.files = [Paper(name: "file \(n)", type: .other, content: try vault.put(d))]
        c.items.append(i)
        // Some are deleted for ever again
        if c.items.count > 6 { c.items.removeFirst(3) }
        _ = try vault.save(c)
        print("saved \(n)"); fflush(stdout)
    }
} catch { print("failed \(error)"); exit(1) }
