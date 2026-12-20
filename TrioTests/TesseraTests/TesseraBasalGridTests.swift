import CoreData
import Foundation
import TesseraKit
import Testing

@testable import Trio

/// A driver that gives only a descriptor and its capabilities. The basal grid is read from these two.
private actor GridPumpDriver: PumpDriver {
    nonisolated let descriptor: DeviceDescriptor
    private let reported: PumpCapabilities?

    init(nominal: NominalPumpGrids? = nil, reported: PumpCapabilities? = nil) {
        descriptor = DeviceDescriptor(
            identifier: "grid.tessera.pump",
            kind: .pump,
            displayName: "Grid Pump",
            nominalGrids: nominal
        )
        self.reported = reported
    }

    func events() -> AsyncStream<PumpEvent> { AsyncStream { _ in } }
    func status() -> TesseraKit.PumpStatus { TesseraKit.PumpStatus(mode: .running) }
    func capabilities() -> PumpCapabilities? { reported }
    func refresh() -> TesseraKit.PumpStatus? { nil }
    func floorBolus(_ amount: InsulinAmount) -> InsulinAmount? { amount }
    func floorBasalRate(_ rate: InsulinRate) -> InsulinRate? { rate }
    func enactBolus(_: InsulinAmount, activation _: BolusActivation) -> DeliveryOutcome { .refused(.unsupported) }
    func cancelBolus() -> DeliveryOutcome { .refused(.unsupported) }
    func enactTempBasal(_: InsulinRate, duration _: TimeInterval) -> DeliveryOutcome { .refused(.unsupported) }
    func cancelTempBasal() -> DeliveryOutcome { .refused(.unsupported) }
    func suspend() -> DeliveryOutcome { .refused(.unsupported) }
    func resume() -> DeliveryOutcome { .refused(.unsupported) }
    func syncBasalSchedule(_: [BasalScheduleEntry]) -> DeliveryOutcome { .refused(.unsupported) }
    func syncDeliveryLimits(_: DeliveryLimits) -> DeliveryOutcome { .refused(.unsupported) }
    func setEventFilterStart(_: Date?) {}
    func delete() {}
}

@Suite("Basal schedule grid of the attached device", .serialized) struct TesseraBasalGridTests {
    let stack: CoreDataStack
    let defaults: UserDefaults
    let suiteName: String

    init() async throws {
        stack = try await CoreDataStack.createForTests()
        suiteName = "tessera.grid.tests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeService() -> TesseraPumpService {
        let stack = stack
        return TesseraPumpService(
            registry: DeviceRegistry(),
            eventStore: TesseraPumpEventStore(makeContext: { stack.newTaskContext() }),
            deviceState: TesseraDeviceStateStore(defaults: defaults),
            loop: FakeTesseraLoop(),
            alerts: FakeTesseraAlerts()
        )
    }

    private static func grid(from: Int, to: Int, step: Int) -> DeliveryGrid<InsulinRate> {
        DeliveryGrid.uniform(
            minimum: InsulinRate(milliunitsPerHour: from),
            maximum: InsulinRate(milliunitsPerHour: to),
            step: InsulinRate(milliunitsPerHour: step)
        )
    }

    @Test("With no device attached there is no grid") func noDevice() async {
        defer { cleanUp() }
        #expect(await makeService().basalScheduleGrid() == nil)
    }

    @Test("Before the pump answers, the grid of the registry is used") func nominalGrid() async {
        defer { cleanUp() }
        let service = makeService()
        let driver = GridPumpDriver(nominal: NominalPumpGrids(basalSchedule: Self.grid(from: 0, to: 300, step: 100)))
        _ = await service.attach(driver)
        let grid = await service.basalScheduleGrid()
        #expect(grid?.rates == [0, 0.1, 0.2, 0.3])
        #expect(grid?.minimumEntryDuration == nil)
        await service.stop()
    }

    @Test("The grid of the pump replaces it, with the shortest entry the pump holds") func reportedGrid() async {
        defer { cleanUp() }
        let service = makeService()
        let driver = GridPumpDriver(
            nominal: NominalPumpGrids(basalSchedule: Self.grid(from: 0, to: 300, step: 100)),
            reported: PumpCapabilities(
                maximumBasalScheduleEntries: 24,
                minimumBasalScheduleEntryDuration: 3600,
                providesHistory: true,
                isPatch: false,
                basalSchedule: Self.grid(from: 50, to: 200, step: 50),
                tempBasal: Self.grid(from: 0, to: 1000, step: 10)
            )
        )
        _ = await service.attach(driver)
        let grid = await service.basalScheduleGrid()
        // The temp basal grid is finer. It must not make the rates of a schedule more.
        #expect(grid?.rates == [0.05, 0.1, 0.15, 0.2])
        #expect(grid?.minimumEntryDuration == 3600)
        await service.stop()
    }
}
