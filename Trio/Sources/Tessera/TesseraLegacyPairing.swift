import Foundation
import TesseraKit

/// A pump paired before this path keeps its state in a property list of the previous pump manager. The device store
/// does not know that file, thus the pump looks gone. This moves that state one time.
enum TesseraLegacyPairing {
    /// The property list of the previous pump manager: `managerIdentifier`, and the `state` of the manager.
    static let storageKey = "PumpManagerState"
    static let migratedKey = "tessera.pump.legacyPairingMigrated"

    static func storedPumpManager() -> [String: Any]? {
        PersistedProperty<[String: Any]>(key: storageKey).wrappedValue
    }

    /// Returns the device that received the pairing, or nil when there was nothing to move.
    ///
    /// Does this one time. If a person removes the pump, the next start must not bring it back.
    @discardableResult static func migrate(
        descriptors: [DeviceDescriptor],
        store: any DeviceStateStoring,
        defaults: UserDefaults = .standard,
        legacyState: () -> [String: Any]? = storedPumpManager
    ) async -> String? {
        guard !defaults.bool(forKey: migratedKey) else { return nil }
        guard await store.load(kind: .pump) == nil,
              let raw = legacyState(),
              let identifier = raw["managerIdentifier"] as? String,
              let descriptor = descriptors.first(where: { $0.answers(to: identifier) }),
              let state = raw["state"] as? [String: Any]
        else { return nil }

        // Set when a device of this build answers to the stored pump. A build with no driver for it must be able
        // to move the pairing later.
        defaults.set(true, forKey: migratedKey)

        guard carriesPairing(state),
              let blob = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
        else {
            info(.pump, "The stored pairing of \(identifier) is not complete. Pair the pump again.")
            return nil
        }

        await store.save(blob, forDevice: descriptor.identifier, kind: .pump)
        info(.pump, "Moved the pairing of \(identifier) to \(descriptor.identifier)")
        return descriptor.identifier
    }

    /// The pairing is of use only complete: the address of the pump, and the namespace that holds the session and
    /// the keys. A pump that answers nothing is worse than a pump that the person pairs again.
    static func carriesPairing(_ state: [String: Any]) -> Bool {
        let namespace = (state["storageNamespace"] as? String) ?? (state["pumpSerial"] as? String)
        guard let namespace, !namespace.isEmpty else { return false }
        guard let address = state["pumpAddress"] as? Data, !address.isEmpty else { return false }
        return true
    }
}
