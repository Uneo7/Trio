import Foundation
import TesseraKit
import Testing

@testable import Trio

@Suite("TesseraDeviceStateStore") struct TesseraDeviceStateStoreTests {
    private func makeStore() throws -> (TesseraDeviceStateStore, UserDefaults, String) {
        let name = "tessera.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (TesseraDeviceStateStore(defaults: defaults), defaults, name)
    }

    @Test("Nothing is stored until a device is saved")
    func emptyStore() async throws {
        let (store, defaults, name) = try makeStore()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(await store.load(kind: .pump) == nil)
        #expect(await store.load(kind: .cgm) == nil)
    }

    @Test("A device's identifier and state come back as they went in")
    func roundTrip() async throws {
        let (store, defaults, name) = try makeStore()
        defer { defaults.removePersistentDomain(forName: name) }

        await store.save(Data([1, 2, 3]), forDevice: "ypso", kind: .pump)
        let loaded = try #require(await store.load(kind: .pump))
        #expect(loaded.identifier == "ypso")
        #expect(loaded.state == Data([1, 2, 3]))
        #expect(await store.load(kind: .cgm) == nil)
    }

    @Test("A driver with nothing to restore is still remembered")
    func identifierWithoutState() async throws {
        let (store, defaults, name) = try makeStore()
        defer { defaults.removePersistentDomain(forName: name) }

        await store.save(Data([9]), forDevice: "ypso", kind: .pump)
        await store.save(nil, forDevice: "ypso", kind: .pump)
        let loaded = try #require(await store.load(kind: .pump))
        #expect(loaded.identifier == "ypso")
        #expect(loaded.state == nil)
    }

    @Test("The two kinds do not share a slot")
    func kindsAreSeparate() async throws {
        let (store, defaults, name) = try makeStore()
        defer { defaults.removePersistentDomain(forName: name) }

        await store.save(Data([1]), forDevice: "pump", kind: .pump)
        await store.save(Data([2]), forDevice: "sensor", kind: .cgm)
        await store.clear(kind: .pump)

        #expect(await store.load(kind: .pump) == nil)
        #expect(await store.load(kind: .cgm)?.identifier == "sensor")
    }
}
