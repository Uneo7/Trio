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
        guard !defaults.bool(forKey: migratedKey) else {
            debug(.pump, "legacy pairing: already done, nothing to move")
            return nil
        }
        guard await store.load(kind: .pump) == nil else {
            debug(.pump, "legacy pairing: a device is already stored, nothing to move")
            return nil
        }
        guard let raw = legacyState() else {
            debug(.pump, "legacy pairing: no stored pump manager on this phone")
            return nil
        }
        guard let identifier = raw["managerIdentifier"] as? String else {
            info(.pump, "legacy pairing: the stored pump manager names no manager")
            return nil
        }
        guard let descriptor = descriptors.first(where: { $0.answers(to: identifier) }) else {
            info(.pump, "legacy pairing: no device in this build answers to \(identifier)")
            return nil
        }
        guard let state = raw["state"] as? [String: Any] else {
            info(.pump, "legacy pairing: \(identifier) stored no state")
            return nil
        }
        info(.pump, "legacy pairing: moving \(identifier) to \(descriptor.identifier)")

        // Set when a device of this build answers to the stored pump. A build with no driver for it must be able
        // to move the pairing later.
        defaults.set(true, forKey: migratedKey)

        guard carriesPairing(state),
              let blob = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
        else {
            let address = state["pumpAddress"] != nil
            let namespace = state["storageNamespace"] != nil
            let serial = state["pumpSerial"] != nil
            info(
                .pump,
                "legacy pairing: the stored pairing of \(identifier) is not complete (address: \(address), namespace: \(namespace), serial: \(serial)). Pair the pump again."
            )
            return nil
        }

        await store.save(blob, forDevice: descriptor.identifier, kind: .pump)
        info(.pump, "legacy pairing: moved \(identifier) to \(descriptor.identifier), \(blob.count) bytes")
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
