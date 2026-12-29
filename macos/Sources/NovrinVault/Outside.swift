import CryptoKit
import Foundation
import LocalAuthentication
import UserNotifications
import VaultCore

/// Touch ID. Tests and trials bring one that asks nobody.
protocol Fingers: Sendable {
    var isThere: Bool { get }
    func wrap(_ key: SymmetricKey, vault id: Data) throws -> Data
    /// Slow: it waits for the finger.
    func unwrap(_ file: Data, vault id: Data) throws -> SymmetricKey
}
/// The key never leaves the Secure Enclave of this Mac, and works only with the fingers registered now.
struct RealFingers: Fingers {
    var isThere: Bool { SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }
    func wrap(_ key: SymmetricKey, vault id: Data) throws -> Data {
        guard let a = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil) else { throw Trouble.unreadable("Touch ID cannot be used.") }
        let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: a)
        return try Wrap.seal(key, vault: id, to: k.publicKey, stored: k.dataRepresentation)
    }
    func unwrap(_ file: Data, vault id: Data) throws -> SymmetricKey {
        let c = LAContext()
        c.localizedReason = "open your vault"
        c.localizedFallbackTitle = ""
        let f = try Wrap.file(file)
        return try Wrap.open(f, vault: id, with: try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: f.key, authenticationContext: c))
    }
}

/// Reminders of macOS. They get days and one sentence that names nothing.
@MainActor protocol Reminding { func ask() async -> Bool; func set(_ days: [Day], zone: TimeZone) }
struct RealReminders: Reminding {
    /// Without a bundle, as in `swift run`, macOS ends a program that asks for this.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }
    func ask() async -> Bool { guard let center else { return false }; return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false }
    func set(_ days: [Day], zone: TimeZone) {
        guard let center else { return }
        center.removeAllPendingNotificationRequests()
        for (n, d) in days.enumerated() {
            let c = UNMutableNotificationContent()
            (c.title, c.body) = ("Novrin Vault", Expiry.reminder)
            let when = DateComponents(calendar: Calendar(identifier: .gregorian), year: d.year, month: d.month, day: d.day, hour: 10)
            center.add(UNNotificationRequest(identifier: "reminder-\(n)", content: c, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
    }
}
/// The clock, the place and what lies outside the window.
struct World {
    var now: @Sendable () -> Date = { Date() }
    var zone: () -> TimeZone = { .autoupdatingCurrent }
    var rounds: UInt32 = 2_000_000
    var fingers: any Fingers = RealFingers()
    var reminders: any Reminding = RealReminders()
    var today: Day { Day(now(), in: zone()) }
}
