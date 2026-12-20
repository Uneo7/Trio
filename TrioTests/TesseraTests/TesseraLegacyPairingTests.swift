import Foundation
import TesseraKit
import Testing

@testable import Trio

@Suite("TesseraLegacyPairing", .serialized) struct TesseraLegacyPairingTests {
    let defaults: UserDefaults
    let suiteName: String
    let store: TesseraDeviceStateStore

    private let descriptor = DeviceDescriptor(
        identifier: "fake.tessera.pump",
        kind: .pump,
        displayName: "Fake Tessera Pump",
        legacyIdentifiers: ["FakeLoopKitPump"]
    )

    init() throws {
        suiteName = "tessera.pairing.tests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suiteName))
        store = TesseraDeviceStateStore(defaults: defaults)
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func legacy(
        identifier: String = "FakeLoopKitPump",
        state: [String: Any] = [
            "storageNamespace": "pump.1234",
            "pumpAddress": Data([1, 2, 3, 4, 5, 6]),
            "pumpSerial": "SN-1",
            "pairedAt": Date(timeIntervalSince1970: 1_700_000_000),
            "peripheralIdentifier": UUID().uuidString
        ]
    ) -> [String: Any] {
        ["managerIdentifier": identifier, "state": state]
    }

    private func migrate(_ raw: [String: Any]?) async -> String? {
        await TesseraLegacyPairing.migrate(
            descriptors: [descriptor],
            store: store,
            defaults: defaults,
            legacyState: { raw }
        )
    }

    @Test("A pairing of the old pump manager is carried over whole") func carriesPairing() async throws {
        defer { cleanUp() }
        let raw = legacy()
        #expect(await migrate(raw) == descriptor.identifier)

        let stored = try #require(await store.load(kind: .pump))
        #expect(stored.identifier == descriptor.identifier)
        let blob = try #require(stored.state)
        let carried = try #require(
            PropertyListSerialization.propertyList(from: blob, options: [], format: nil) as? [String: Any]
        )
        let state = try #require(raw["state"] as? [String: Any])
        #expect(carried["storageNamespace"] as? String == state["storageNamespace"] as? String)
        #expect(carried["pumpAddress"] as? Data == state["pumpAddress"] as? Data)
        #expect(carried["pairedAt"] as? Date == state["pairedAt"] as? Date)
        #expect(carried["peripheralIdentifier"] as? String == state["peripheralIdentifier"] as? String)
    }

    @Test("The serial stands in for a namespace that was never written") func serialIsANamespace() async {
        defer { cleanUp() }
        #expect(await migrate(legacy(state: ["pumpSerial": "SN-1", "pumpAddress": Data([1, 2])])) == descriptor.identifier)
    }

    @Test("A pairing without an address is left behind") func refusesPairingWithoutAddress() async {
        defer { cleanUp() }
        #expect(await migrate(legacy(state: ["storageNamespace": "pump.1234"])) == nil)
        #expect(await store.load(kind: .pump) == nil)
    }

    @Test("A pairing without a keychain namespace is left behind") func refusesPairingWithoutNamespace() async {
        defer { cleanUp() }
        #expect(await migrate(legacy(state: ["pumpAddress": Data([1, 2])])) == nil)
        #expect(await store.load(kind: .pump) == nil)
    }

    @Test("A pump of another manager is left alone") func ignoresOtherManagers() async {
        defer { cleanUp() }
        #expect(await migrate(legacy(identifier: "SomeOtherPumpManager")) == nil)
        #expect(await store.load(kind: .pump) == nil)
    }

    @Test("A device the store already holds is never overwritten") func keepsTheStoredDevice() async {
        defer { cleanUp() }
        await store.save(Data([9]), forDevice: "other.pump", kind: .pump)
        #expect(await migrate(legacy()) == nil)
        #expect(await store.load(kind: .pump)?.identifier == "other.pump")
    }

    @Test("A pump removed after the migration does not come back") func runsOnce() async {
        defer { cleanUp() }
        #expect(await migrate(legacy()) == descriptor.identifier)
        await store.clear(kind: .pump)
        #expect(await migrate(legacy()) == nil)
        #expect(await store.load(kind: .pump) == nil)
    }
}
