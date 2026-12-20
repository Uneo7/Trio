import Foundation
import TesseraKit

final class TesseraDeviceStateStore: DeviceStateStoring {
    // UserDefaults is thread-safe, but it is not Sendable.
    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func identifierKey(_ kind: DeviceKind) -> String { "tessera.\(kind.rawValue).identifier" }
    static func stateKey(_ kind: DeviceKind) -> String { "tessera.\(kind.rawValue).state" }

    func save(_ state: Data?, forDevice identifier: String, kind: DeviceKind) async {
        defaults.set(identifier, forKey: Self.identifierKey(kind))
        if let state {
            defaults.set(state, forKey: Self.stateKey(kind))
        } else {
            defaults.removeObject(forKey: Self.stateKey(kind))
        }
    }

    func load(kind: DeviceKind) async -> (identifier: String, state: Data?)? {
        guard let identifier = defaults.string(forKey: Self.identifierKey(kind)) else { return nil }
        return (identifier, defaults.data(forKey: Self.stateKey(kind)))
    }

    func clear(kind: DeviceKind) async {
        defaults.removeObject(forKey: Self.identifierKey(kind))
        defaults.removeObject(forKey: Self.stateKey(kind))
    }
}
