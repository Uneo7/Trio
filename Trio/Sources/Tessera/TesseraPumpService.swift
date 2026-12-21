import Foundation
import TesseraKit
import TesseraTrio

/// Nothing here knows a concrete driver. Tests run the full path through `PumpDriver`.
actor TesseraPumpService {
    private let registry: DeviceRegistry
    private let eventStore: any PumpEventStoring
    private let deviceState: any DeviceStateStoring
    private let loop: any LoopTriggering
    private let alerts: any DeviceAlertPresenting
    private let diagnostics: PumpCoordinator.Diagnostics
    private let limits: @Sendable() -> (maxBolus: Decimal, maxBasal: Decimal)?
    private let onAttach: @Sendable(String, Data?) -> Void
    private let readInterval: @Sendable() async -> TimeInterval
    private let onNotice: @Sendable(TesseraStatusReport.Highlight?) -> Void

    private(set) var coordinator: PumpCoordinator?
    private var currentDriver: (any PumpDriver)?
    private var watchTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?

    init(
        registry: DeviceRegistry = TesseraDeviceRegistry.make(),
        eventStore: any PumpEventStoring,
        deviceState: any DeviceStateStoring,
        loop: any LoopTriggering,
        alerts: any DeviceAlertPresenting,
        diagnostics: @escaping PumpCoordinator.Diagnostics = { entry in
            debug(.pump, "tessera: \(entry.message)")
        },
        limits: @escaping @Sendable() -> (maxBolus: Decimal, maxBasal: Decimal)? = { nil },
        onAttach: @escaping @Sendable(String, Data?) -> Void = { _, _ in },
        readInterval: @escaping @Sendable() async -> TimeInterval = { 10 },
        onNotice: @escaping @Sendable(TesseraStatusReport.Highlight?) -> Void = { _ in }
    ) {
        self.registry = registry
        self.eventStore = eventStore
        self.deviceState = deviceState
        self.loop = loop
        self.alerts = alerts
        self.diagnostics = diagnostics
        self.limits = limits
        self.onAttach = onAttach
        self.readInterval = readInterval
        self.onNotice = onNotice
    }

    var settings: (any DeviceSettings)? { currentDriver as? any DeviceSettings }

    var descriptor: DeviceDescriptor? {
        coordinator?.descriptor
    }

    /// The pumps this build can set up.
    nonisolated var offeredPumps: [DeviceDescriptor] { registry.pumpDescriptors }

    /// The picture of a device the registry holds. The caller passes an
    /// identifier it already has, so no screen names a pump.
    nonisolated func artwork(for identifier: String) async -> DeviceArtwork? {
        await registry.artwork(for: identifier)
    }

    /// A driver with no stored state, for a setup flow to walk. It is not
    /// attached: an unfinished setup must leave the app's pump as it was.
    func makePumpForSetup(identifier: String) async throws -> (any PumpDriver)? {
        try await registry.makePump(identifier: identifier, state: nil)
    }

    /// The driver states the level. Reading the log on a phone is how a fault
    /// is found, so a warning must not arrive as a debug line.
    static func log(_ entry: DeviceLogEntry) {
        let message = "tessera: \(entry.message)"
        switch entry.level {
        case .debug: debug(.pump, message)
        case .info: info(.pump, message)
        case .error,
             .warning: warning(.pump, message)
        }
    }

    /// Returns nil when the app stored no pump, or when no driver in this build answers to it.
    @discardableResult func restore() async throws -> PumpCoordinator? {
        guard coordinator == nil else { return coordinator }
        guard let stored = await deviceState.load(kind: .pump) else { return nil }
        guard let driver = try await registry.makePump(identifier: stored.identifier, state: stored.state) else {
            diagnostics(DeviceLogEntry(.warning, "no driver in this build answers to \(stored.identifier)"))
            return nil
        }
        return await start(driver, persist: false)
    }

    @discardableResult func attach(_ driver: any PumpDriver) async -> PumpCoordinator {
        await stop()
        return await start(driver, persist: true)
    }

    func detach() async {
        let driver = currentDriver
        await stop()
        currentDriver = nil
        await driver?.delete()
        await deviceState.clear(kind: .pump)
    }

    func stop() async {
        watchTask?.cancel()
        watchTask = nil
        readTask?.cancel()
        readTask = nil
        await coordinator?.stop()
        coordinator = nil
    }

    private func start(_ driver: any PumpDriver, persist: Bool) async -> PumpCoordinator {
        if persist {
            // A driver attached again keeps its saved state. The driver emits a new state when it has one.
            let stored = await deviceState.load(kind: .pump)
            let keep = stored?.identifier == driver.descriptor.identifier ? stored?.state : nil
            await deviceState.save(keep, forDevice: driver.descriptor.identifier, kind: .pump)
        }
        let coordinator = PumpCoordinator(
            driver: driver,
            store: eventStore,
            loop: loop,
            alerts: alerts,
            deviceState: deviceState,
            diagnostics: diagnostics
        )
        currentDriver = driver
        self.coordinator = coordinator
        await coordinator.start()
        watch(coordinator)
        await syncLimits(to: coordinator)
        await announce(driver.descriptor)
        readPeriodically(coordinator)
        return coordinator
    }

    private func readPeriodically(_ coordinator: PumpCoordinator) {
        readTask = Task { [weak self] in
            var wait: TimeInterval = 0
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                wait = await readInterval()
                guard !Task.isCancelled, await self.coordinator === coordinator else { return }
                guard await coordinator.refresh() == nil else { continue }
                Self.log(DeviceLogEntry(.warning, "the pump did not answer the timed read"))
            }
        }
    }

    private func announce(_ descriptor: DeviceDescriptor) async {
        let artwork = await registry.artwork(for: descriptor.identifier)
        onAttach(descriptor.displayName, artwork?.data)
    }

    /// A pump holding stale limits refuses a legal dose.
    func syncLimits(to coordinator: PumpCoordinator? = nil) async {
        guard let coordinator = coordinator ?? self.coordinator, let settings = limits() else { return }
        guard let bolus = TesseraInsulinUnits.amount(settings.maxBolus),
              let basal = TesseraInsulinUnits.rate(settings.maxBasal) else { return }
        switch await coordinator.syncDeliveryLimits(DeliveryLimits(maximumBolus: bolus, maximumBasalRate: basal)) {
        case .approximated,
             .completed:
            break
        case .refused(.unsupported):
            // A pump that holds no limits of its own. Trio applies them before
            // it sends anything, so nothing is lost.
            diagnostics(DeviceLogEntry(.debug, "the pump holds no delivery limits"))
        case let other:
            diagnostics(DeviceLogEntry(.warning, "the pump did not take the delivery limits: \(other)"))
        }
    }

    /// A driver can ask for its own removal. The request arrives on the event stream.
    func publishNotice(progress: Double? = nil) async {
        guard let noticing = currentDriver as? any PumpStatusNoticing else {
            onNotice(nil)
            return
        }
        onNotice(TesseraStatusReport.highlight(of: await noticing.statusNotice, progress: progress))
    }

    private func watch(_ coordinator: PumpCoordinator) {
        watchTask = Task { [weak self] in
            let snapshots = await coordinator.snapshots()
            for await snapshot in snapshots {
                if Task.isCancelled { return }
                await self?.publishNotice(progress: snapshot.readProgress)
                guard await coordinator.driverWantsDeletion else { continue }
                await self?.detach()
                return
            }
        }
    }
}
