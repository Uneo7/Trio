import CoreData
import Foundation
import TesseraKit
import Testing

@testable import Trio

@Suite("TesseraPumpService", .serialized) struct TesseraPumpServiceTests {
    let stack: CoreDataStack
    let eventStore: TesseraPumpEventStore
    let deviceState: TesseraDeviceStateStore
    let defaults: UserDefaults
    let suiteName: String
    let loop = FakeTesseraLoop()
    let alerts = FakeTesseraAlerts()

    init() async throws {
        let stack = try await CoreDataStack.createForTests()
        self.stack = stack
        eventStore = TesseraPumpEventStore(makeContext: { stack.newTaskContext() })
        suiteName = "tessera.service.tests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suiteName))
        deviceState = TesseraDeviceStateStore(defaults: defaults)
    }

    private func makeService(_ driver: FakeTesseraPumpDriver?) -> TesseraPumpService {
        var registry = DeviceRegistry()
        if let driver {
            registry.register(pump: driver.descriptor) { _ in driver }
        }
        return TesseraPumpService(
            registry: registry,
            eventStore: eventStore,
            deviceState: deviceState,
            loop: loop,
            alerts: alerts
        )
    }

    private func pumpRows() async throws -> [(syncIdentifier: String?, type: String?, isMutable: Bool)] {
        let context = stack.newTaskContext()
        return try await context.perform {
            let request = PumpEventStored.fetchRequest() as NSFetchRequest<PumpEventStored>
            request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
            return try context.fetch(request).map { ($0.syncIdentifier, $0.type, $0.isMutable) }
        }
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test("With no pump stored there is nothing to bring back") func restoreWithoutStoredPump() async throws {
        defer { cleanUp() }
        let service = makeService(FakeTesseraPumpDriver())
        #expect(try await service.restore() == nil)
        #expect(await service.coordinator == nil)
    }

    @Test("A pump no driver in this build answers to is left alone") func restoreWithoutDriver() async throws {
        defer { cleanUp() }
        await deviceState.save(nil, forDevice: "some.other.pump", kind: .pump)
        let service = makeService(FakeTesseraPumpDriver())
        #expect(try await service.restore() == nil)
    }

    @Test("A stored pump comes back and is told what is already stored") func restoreStoredPump() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let settled = Date().addingTimeInterval(-3600)
        _ = try await eventStore.reconcile(
            [DoseEvent(syncIdentifier: "old", kind: .suspend, startDate: settled)],
            withdrawn: []
        )
        await deviceState.save(Data([7]), forDevice: driver.descriptor.identifier, kind: .pump)

        let service = makeService(driver)
        let coordinator = try #require(try await service.restore())
        #expect(await coordinator.descriptor.identifier == driver.descriptor.identifier)
        let pushed = try #require(await driver.filterStarts.first ?? nil)
        #expect(abs(pushed.timeIntervalSince(settled)) < 1)
    }

    @Test("A pump stored under a driver's old identifier still comes back") func restoreLegacyIdentifier() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver(legacyIdentifiers: ["YpsoPumpManager"])
        await deviceState.save(nil, forDevice: "YpsoPumpManager", kind: .pump)
        let service = makeService(driver)
        #expect(try await service.restore() != nil)
    }

    @Test("A pump just set up is remembered") func attachPersists() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)
        #expect(await deviceState.load(kind: .pump)?.identifier == driver.descriptor.identifier)
        await service.stop()
    }

    @Test("A dose the driver publishes reaches Core Data and asks for a loop") func dosesReachCoreData() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)

        await driver.emit(.doses([
            DoseEvent(
                syncIdentifier: "d1",
                kind: .bolus(requested: .init(milliunits: 1500), delivered: .zero, automatic: true),
                startDate: Date().addingTimeInterval(-30),
                isMutable: true
            )
        ], withdrawn: []))

        #expect(await eventually { (try? await pumpRows().count) == 1 })
        let rows = try await pumpRows()
        #expect(rows.first?.syncIdentifier == "d1")
        #expect(rows.first?.isMutable == true)
        #expect(await eventually { await loop.pumpChanges > 0 })
        await service.stop()
    }

    @Test("A bolus that closes replaces its own row instead of adding one") func mutableDoseIsReplaced() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)
        let start = Date().addingTimeInterval(-60)

        await driver.emit(.doses([
            DoseEvent(
                syncIdentifier: "d2",
                kind: .bolus(requested: .init(milliunits: 1000), delivered: .zero, automatic: false),
                startDate: start,
                isMutable: true
            )
        ], withdrawn: []))
        #expect(await eventually { (try? await pumpRows().count) == 1 })

        await driver.emit(.doses([
            DoseEvent(
                syncIdentifier: "d2",
                kind: .bolus(requested: .init(milliunits: 1000), delivered: .init(milliunits: 1000), automatic: false),
                startDate: start,
                isMutable: false
            )
        ], withdrawn: []))
        #expect(await eventually { (try? await pumpRows().first?.isMutable) == false })
        #expect(try await pumpRows().count == 1)
        await service.stop()
    }

    @Test("A driver's state is saved as it changes") func stateIsSaved() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)

        await driver.emit(.stateChanged(Data([4, 2])))
        #expect(await eventually { await deviceState.load(kind: .pump)?.state == Data([4, 2]) })
        await service.stop()
    }

    @Test("A driver's alert reaches the app's alert seam") func alertsAreRelayed() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)

        let identifier = DeviceAlert.Identifier(
            deviceIdentifier: driver.descriptor.identifier,
            alertIdentifier: "occlusion"
        )
        await driver.emit(.alert(.issued(DeviceAlert(
            identifier: identifier,
            foregroundContent: nil,
            backgroundContent: .init(title: "Occlusion", body: "Delivery stopped", acknowledgeActionLabel: "OK"),
            fault: .init(kind: .occlusion)
        ))))

        #expect(await eventually { await alerts.events.count == 1 })
        await service.stop()
    }

    @Test("Forgetting the pump releases the driver and the stored state") func detachClearsEverything() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)

        await service.detach()
        #expect(await driver.deleted)
        #expect(await deviceState.load(kind: .pump) == nil)
        #expect(await service.coordinator == nil)
    }

    @Test("A driver that asks to be removed is removed") func driverWantsDeletion() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)

        await driver.emit(.wantsDeletion)
        #expect(await eventually { await service.coordinator == nil })
        #expect(await driver.deleted)
        // The stored state is cleared on the same path, not with the coordinator.
        #expect(await eventually { await deviceState.load(kind: .pump) == nil })
    }

    @Test("A pump status reaches the status store") func statusIsRecorded() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        let service = makeService(nil)
        _ = await service.attach(driver)

        await driver.emit(.status(TesseraKit.PumpStatus(mode: .suspended)))

        let context = stack.newTaskContext()
        #expect(await eventually {
            let states: [String?] = (try? await context.perform {
                try context.fetch(PumpStatusStored.fetchLast()).map(\.basalDeliveryState)
            }) ?? []
            return states.first == "suspended"
        })
        await service.stop()
    }

    @Test("The service offers the pumps this build registers") func testOfferedPumps() async {
        let driver = FakeTesseraPumpDriver()
        let service = makeService(driver)

        #expect(service.offeredPumps.map(\.identifier) == [driver.descriptor.identifier])
    }

    @Test("A driver made for setup is not attached") func testSetupDriverIsNotAttached() async throws {
        let driver = FakeTesseraPumpDriver()
        let service = makeService(driver)

        let made = try await service.makePumpForSetup(identifier: driver.descriptor.identifier)

        #expect(made != nil)
        #expect(await service.coordinator == nil)
        #expect(await deviceState.load(kind: .pump) == nil)
    }

    @Test("No driver answers an identifier this build does not carry") func testSetupUnknownIdentifier() async throws {
        let service = makeService(FakeTesseraPumpDriver())

        #expect(try await service.makePumpForSetup(identifier: "nobody") == nil)
    }

    @Test("The service answers with the picture the registry holds") func serviceArtwork() async throws {
        defer { cleanUp() }
        let driver = FakeTesseraPumpDriver()
        var registry = DeviceRegistry()
        registry.register(
            pump: driver.descriptor,
            artwork: { DeviceArtwork(format: .png, data: Data([1, 2, 3])) }
        ) { _ in driver }
        let service = TesseraPumpService(
            registry: registry,
            eventStore: eventStore,
            deviceState: deviceState,
            loop: loop,
            alerts: alerts
        )

        #expect(await service.artwork(for: driver.descriptor.identifier)?.format == .png)
        #expect(await service.artwork(for: "no.such.device") == nil)
    }
}
