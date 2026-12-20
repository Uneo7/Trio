import Foundation
import TesseraKit
import Testing

@testable import Trio

/// A pump that answers from a script. No device and no radio.
actor ScriptedPumpDriver: PumpDriver {
    nonisolated let descriptor = DeviceDescriptor(
        identifier: "scripted.tessera.pump",
        kind: .pump,
        displayName: "Scripted Pump"
    )

    struct Command: Equatable {
        var name: String
        var milliunits: Int?
        var seconds: Int?
    }

    private var continuation: AsyncStream<PumpEvent>.Continuation?
    private(set) var commands: [Command] = []
    private var holdBolus = false
    private var releaseRequested = false
    private var bolusRelease: CheckedContinuation<Void, Never>?

    var statusResult = TesseraKit.PumpStatus(mode: .running, basal: .scheduled, bolus: .idle)
    var capabilitiesResult: PumpCapabilities? = PumpCapabilities(
        maximumBasalScheduleEntries: 24,
        minimumBasalScheduleEntryDuration: 1800,
        providesHistory: true,
        isPatch: false,
        bolus: .uniform(
            minimum: InsulinAmount(milliunits: 50),
            maximum: InsulinAmount(milliunits: 25000),
            step: InsulinAmount(milliunits: 50)
        ),
        tempBasal: DeliveryGrid.uniform(
            minimum: InsulinRate(milliunitsPerHour: 50),
            maximum: InsulinRate(milliunitsPerHour: 35000),
            step: InsulinRate(milliunitsPerHour: 50)
        )
    )
    var bolusOutcome: DeliveryOutcome = .completed(nil)
    var tempBasalOutcome: DeliveryOutcome = .completed(nil)
    var cancelBolusOutcome: DeliveryOutcome = .completed(nil)
    var suspendOutcome: DeliveryOutcome = .completed(nil)
    var resumeOutcome: DeliveryOutcome = .completed(nil)

    func set(bolus: DeliveryOutcome) { bolusOutcome = bolus }
    func set(tempBasal: DeliveryOutcome) { tempBasalOutcome = tempBasal }
    func set(status: TesseraKit.PumpStatus) { statusResult = status }
    func set(capabilities: PumpCapabilities?) { capabilitiesResult = capabilities }

    func emit(_ event: PumpEvent) { continuation?.yield(event) }

    /// Keeps the next bolus inside the pump, so a test can read what the app
    /// shows while a bolus runs.
    func holdNextBolus() {
        holdBolus = true
        releaseRequested = false
    }

    func releaseBolus() {
        releaseRequested = true
        bolusRelease?.resume()
        bolusRelease = nil
    }

    func events() -> AsyncStream<PumpEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: PumpEvent.self)
        self.continuation = continuation
        return stream
    }

    func status() -> TesseraKit.PumpStatus { statusResult }
    func capabilities() -> PumpCapabilities? { capabilitiesResult }

    func refresh() -> TesseraKit.PumpStatus? {
        continuation?.yield(.readCompleted)
        return statusResult
    }

    /// The grid is the driver's answer, so the app and the pump round alike.
    func floorBolus(_ amount: InsulinAmount) -> InsulinAmount? {
        guard let grid = capabilitiesResult?.bolus else { return amount }
        return grid.floor(amount)
    }

    func floorBasalRate(_ rate: InsulinRate) -> InsulinRate? {
        guard let grid = capabilitiesResult?.tempBasal else { return rate }
        return grid.floor(rate)
    }

    func enactBolus(_ amount: InsulinAmount, activation: BolusActivation) async -> DeliveryOutcome {
        commands.append(Command(name: "bolus.\(activation.rawValue)", milliunits: amount.milliunits))
        if holdBolus, !releaseRequested {
            await withCheckedContinuation { bolusRelease = $0 }
        }
        holdBolus = false
        return bolusOutcome
    }

    func cancelBolus() -> DeliveryOutcome {
        commands.append(Command(name: "cancelBolus"))
        return cancelBolusOutcome
    }

    func enactTempBasal(_ rate: InsulinRate, duration: TimeInterval) -> DeliveryOutcome {
        commands.append(Command(name: "tempBasal", milliunits: rate.milliunitsPerHour, seconds: Int(duration)))
        return tempBasalOutcome
    }

    func cancelTempBasal() -> DeliveryOutcome {
        commands.append(Command(name: "cancelTempBasal"))
        return .completed(nil)
    }

    func suspend() -> DeliveryOutcome {
        commands.append(Command(name: "suspend"))
        return suspendOutcome
    }

    func resume() -> DeliveryOutcome {
        commands.append(Command(name: "resume"))
        return resumeOutcome
    }

    func syncBasalSchedule(_: [BasalScheduleEntry]) -> DeliveryOutcome { .completed(nil) }
    func syncDeliveryLimits(_: DeliveryLimits) -> DeliveryOutcome { .completed(nil) }
    func setEventFilterStart(_: Date?) {}
    func delete() {}
}

actor MemoryPumpEventStore: PumpEventStoring {
    private(set) var statuses: [TesseraKit.PumpStatus] = []

    func reconcile(_: [DoseEvent], withdrawn _: [String]) throws -> DoseReconciliation { DoseReconciliation() }
    func latestEventDate() -> Date? { nil }
    func record(_ status: TesseraKit.PumpStatus) { statuses.append(status) }
}

actor MemoryDeviceStateStore: DeviceStateStoring {
    private var stored: [DeviceKind: (identifier: String, state: Data?)] = [:]

    func save(_ state: Data?, forDevice identifier: String, kind: DeviceKind) {
        stored[kind] = (identifier, state)
    }

    func load(kind: DeviceKind) -> (identifier: String, state: Data?)? { stored[kind] }
    func clear(kind: DeviceKind) { stored[kind] = nil }
}

@Suite("TesseraPumpDosing") struct TesseraPumpDosingTests {
    private func makeDosing(
        _ driver: ScriptedPumpDriver,
        onUpdate: @escaping @Sendable(TesseraPumpUpdate) -> Void = { _ in }
    ) async -> TesseraPumpDosing {
        let service = TesseraPumpService(
            eventStore: MemoryPumpEventStore(),
            deviceState: MemoryDeviceStateStore(),
            loop: FakeTesseraLoop(),
            alerts: FakeTesseraAlerts(),
            diagnostics: { _ in }
        )
        await service.attach(driver)
        let dosing = TesseraPumpDosing(service: service, onUpdate: onUpdate)
        await dosing.refresh()
        return dosing
    }

    // MARK: - Units

    @Test("Units cross the seam as whole milliunits") func unitsBecomeMilliunits() async throws {
        let driver = ScriptedPumpDriver()
        let dosing = await makeDosing(driver)

        _ = await dosing.bolus(units: Decimal(string: "1.25")!, automatic: false)
        _ = await dosing.tempBasal(unitsPerHour: Decimal(string: "0.85")!, duration: 1800)

        let commands = await driver.commands
        #expect(commands == [
            .init(name: "bolus.manual", milliunits: 1250),
            .init(name: "tempBasal", milliunits: 850, seconds: 1800)
        ])
    }

    @Test("A Double that came from the app rounds to the milliunit it means") func doubleRoundsToMilliunits() async throws {
        let driver = ScriptedPumpDriver()
        let dosing = await makeDosing(driver)

        // 0.1 as a Double is 0.1000000000000000055…
        _ = await dosing.bolus(units: Decimal(0.1), automatic: true)

        let commands = await driver.commands
        #expect(commands == [.init(name: "bolus.automatic", milliunits: 100)])
    }

    @Test("A negative amount is refused and nothing is sent") func negativeAmountRefused() async throws {
        let driver = ScriptedPumpDriver()
        let dosing = await makeDosing(driver)

        let outcome = await dosing.bolus(units: -1, automatic: false)

        guard case let .refused(error) = outcome, case DosingError.outOfRange = error else {
            Issue.record("expected a refusal for an out of range amount")
            return
        }
        #expect(await driver.commands.isEmpty)
    }

    @Test("Rounding uses the pump's own grid") func roundsOnTheGrid() async throws {
        let driver = ScriptedPumpDriver()
        let dosing = await makeDosing(driver)

        #expect(dosing.floorBolus(units: Decimal(string: "1.27")!) == Decimal(string: "1.25")!)
        #expect(dosing.floorBasalRate(unitsPerHour: Decimal(string: "0.87")!) == Decimal(string: "0.85")!)
        #expect(dosing.floorBolus(units: Decimal(string: "0.02")!) == 0)
    }

    // MARK: - Outcomes

    @Test("An uncertain delivery stays uncertain") func uncertainStaysUncertain() async throws {
        let driver = ScriptedPumpDriver()
        await driver.set(bolus: .uncertain)
        let dosing = await makeDosing(driver)

        let outcome = await dosing.bolus(units: 1, automatic: false)

        guard case .uncertain = outcome else {
            Issue.record("expected an uncertain outcome")
            return
        }
        let error = try #require(outcome.error)
        let result = BolusEnactmentResult.failure(message: "m", error: error)
        guard case .uncertainDelivery = result else {
            Issue.record("expected the bolus result to report an uncertain delivery")
            return
        }
        #expect(TrioAlertClassifier.categorize(error: error) == .deliveryUncertain)
    }

    @Test("A refusal is not an error") func refusalIsNotAnError() async throws {
        let driver = ScriptedPumpDriver()
        await driver.set(bolus: .refused(.notReady))
        let dosing = await makeDosing(driver)

        let outcome = await dosing.bolus(units: 1, automatic: false)

        guard case let .refused(error) = outcome, case let DosingError.refused(reason) = error else {
            Issue.record("expected a refusal")
            return
        }
        #expect(reason == "notReady")
    }

    @Test("A command after an uncertain delivery is refused, and the refusal says why") func priorUncertaintyRefuses() async throws {
        let driver = ScriptedPumpDriver()
        await driver.set(bolus: .uncertain)
        let dosing = await makeDosing(driver)

        _ = await dosing.bolus(units: 1, automatic: false)
        let second = await dosing.tempBasal(unitsPerHour: 1, duration: 1800)

        guard case let .refused(error) = second, case DosingError.priorDeliveryUncertain = error else {
            Issue.record("expected the second command to be refused")
            return
        }
        #expect(TrioAlertClassifier.categorize(error: error) == .deliveryUncertain)
        #expect(await driver.commands.count == 1)
    }

    // MARK: - Stop paths

    @Test("A stop path runs although a command is in flight") func stopPathIsNeverRefused() async throws {
        let driver = ScriptedPumpDriver()
        let dosing = await makeDosing(driver)

        let cancel = await dosing.cancelBolus()
        let suspend = await dosing.suspend()

        if case .enacted = cancel {} else { Issue.record("cancel must be enacted") }
        if case .enacted = suspend {} else { Issue.record("suspend must be enacted") }
        #expect(await driver.commands == [.init(name: "cancelBolus"), .init(name: "suspend")])
    }

    @Test("A temp basal of no length cancels the temp basal that runs") func zeroDurationCancels() async throws {
        let driver = ScriptedPumpDriver()
        let dosing = await makeDosing(driver)

        _ = await dosing.tempBasal(unitsPerHour: 0, duration: 0)

        #expect(await driver.commands == [.init(name: "cancelTempBasal")])
    }

    // MARK: - State

    @Test("The snapshot becomes the state the loop reads") func stateFollowsTheSnapshot() async throws {
        let driver = ScriptedPumpDriver()
        let ends = Date().addingTimeInterval(1800)
        await driver.set(status: TesseraKit.PumpStatus(
            mode: .running,
            basal: .temporary(rate: InsulinRate(milliunitsPerHour: 750), startedAt: Date(), endsAt: ends),
            bolus: .idle
        ))
        let dosing = await makeDosing(driver)

        #expect(await eventually { if case .temporary = dosing.state.basal { return true } else { return false } })
        guard case let .temporary(temp) = dosing.state.basal else {
            Issue.record("expected a temporary basal")
            return
        }
        #expect(temp.unitsPerHour == Decimal(string: "0.75")!)
        #expect(temp.endDate == ends)
        #expect(dosing.state.isSuspended == false)
        #expect(dosing.state.isBolusing == false)
    }

    @Test("A suspended pump reads as suspended") func suspendedReadsAsSuspended() async throws {
        let driver = ScriptedPumpDriver()
        await driver.set(status: TesseraKit.PumpStatus(mode: .suspended, basal: .unknown, bolus: .idle))
        let dosing = await makeDosing(driver)

        #expect(await eventually { dosing.state.isSuspended })
    }

    @Test("Bolus progress reaches the app as a fraction") func bolusProgressIsAFraction() async throws {
        let driver = ScriptedPumpDriver()
        let updates = UpdateRecorder()
        let dosing = await makeDosing(driver) { update in updates.add(update) }

        await driver.holdNextBolus()
        let running = Task { await dosing.bolus(units: 2, automatic: false) }

        #expect(await eventually { updates.fractions.contains(0) })
        await driver.releaseBolus()
        _ = await running.value
        #expect(await eventually { updates.fractions.last == .some(nil) })
    }

    @Test("No device means no path") func noDeviceMeansNoPath() async throws {
        let service = TesseraPumpService(
            eventStore: MemoryPumpEventStore(),
            deviceState: MemoryDeviceStateStore(),
            loop: FakeTesseraLoop(),
            alerts: FakeTesseraAlerts(),
            diagnostics: { _ in }
        )
        let dosing = TesseraPumpDosing(service: service)
        await dosing.refresh()

        #expect(dosing.isAttached == false)
        guard case let .refused(error) = await dosing.bolus(units: 1, automatic: false),
              case DosingError.noPump = error
        else {
            Issue.record("expected the bolus to be refused with no pump")
            return
        }
    }

    @Test("A pump attached after the app started is found again") func attachedLaterIsFound() async throws {
        let service = TesseraPumpService(
            eventStore: MemoryPumpEventStore(),
            deviceState: MemoryDeviceStateStore(),
            loop: FakeTesseraLoop(),
            alerts: FakeTesseraAlerts(),
            diagnostics: { _ in }
        )
        let dosing = TesseraPumpDosing(service: service)
        await dosing.refresh()
        #expect(dosing.isAttached == false)

        let driver = ScriptedPumpDriver()
        await service.attach(driver)
        await dosing.refresh()

        #expect(dosing.isAttached)
        _ = await dosing.bolus(units: 1, automatic: true)
        #expect(await driver.commands == [.init(name: "bolus.automatic", milliunits: 1000)])
    }
}

/// Records in the order the seam reports, so a test can read the sequence.
final class UpdateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Decimal?] = []

    var fractions: [Decimal?] { lock.withLock { recorded } }

    func add(_ update: TesseraPumpUpdate) {
        lock.withLock { recorded.append(update.bolusFraction) }
    }
}
