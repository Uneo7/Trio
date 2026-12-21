import Foundation
import TesseraKit

/// What the app watches while a TesseraKit pump delivers.
struct TesseraPumpUpdate {
    var isSuspended: Bool
    /// The part of the bolus that is delivered, 0 to 1. `nil` when no bolus runs.
    var bolusFraction: Decimal?
    var bolus: BolusStatus
}

/// Drives a TesseraKit pump from the delivery seam.
///
/// Units cross here, one time: the app's `Decimal` units become whole
/// milliunits. No amount and no rate goes back through `Double`.
///
/// The commands are the coordinator's. One command at a time, the uncertainty
/// latch and the refusal rules are already its work, so this type adds none.
final class TesseraPumpDosing: PumpDosing, @unchecked Sendable {
    private let service: TesseraPumpService
    private let onUpdate: @Sendable(TesseraPumpUpdate) -> Void

    private let lock = NSLock()
    private var coordinator: PumpCoordinator?
    private var snapshot: PumpSnapshot?
    private var watchTask: Task<Void, Never>?

    init(service: TesseraPumpService, onUpdate: @escaping @Sendable(TesseraPumpUpdate) -> Void = { _ in }) {
        self.service = service
        self.onUpdate = onUpdate
    }

    deinit { watchTask?.cancel() }

    // MARK: - Attachment

    var isAttached: Bool {
        lock.withLock { coordinator != nil }
    }

    func refresh() async {
        let current = await service.coordinator
        let changed: Bool = lock.withLock {
            guard current !== coordinator else { return false }
            coordinator = current
            snapshot = nil
            return true
        }
        guard changed else { return }
        switch current {
        case nil:
            info(.pump, "tessera dosing: no pump is attached any more")
        case .some:
            info(.pump, "tessera dosing: a pump is attached, this path can dose")
        }
        watch(current)
        // Read the snapshot here too. The stream keeps only the newest value,
        // so a caller that reads the state at once must not find it empty.
        if let current { store(await current.snapshot) }
    }

    private func watch(_ coordinator: PumpCoordinator?) {
        let previous = lock.withLock { () -> Task<Void, Never>? in
            let previous = watchTask
            watchTask = nil
            return previous
        }
        previous?.cancel()
        guard let coordinator else {
            onUpdate(TesseraPumpUpdate(isSuspended: true, bolusFraction: nil, bolus: .noBolus))
            return
        }
        let task = Task { [weak self] in
            let snapshots = await coordinator.snapshots()
            for await snapshot in snapshots {
                guard let self, !Task.isCancelled else { return }
                self.store(snapshot)
            }
        }
        lock.withLock { watchTask = task }
    }

    private func store(_ snapshot: PumpSnapshot) {
        lock.withLock { self.snapshot = snapshot }
        onUpdate(TesseraPumpUpdate(
            isSuspended: snapshot.status.mode != .running,
            bolusFraction: Self.fraction(of: snapshot.bolusProgress),
            bolus: Self.bolusStatus(snapshot)
        ))
    }

    private static func bolusStatus(_ snapshot: PumpSnapshot) -> BolusStatus {
        if case .inProgress = snapshot.status.bolus { return .inProgress }
        if snapshot.bolusProgress != nil { return .inProgress }
        if case .commanding(.bolus) = snapshot.phase { return .initiating }
        return .noBolus
    }

    private static func fraction(of progress: BolusProgress?) -> Decimal? {
        guard let progress, progress.requested > .zero else { return nil }
        return progress.delivered.units / progress.requested.units
    }

    // MARK: - State

    var state: DosingPumpState {
        guard let snapshot = lock.withLock({ self.snapshot }) else { return .unavailable }
        return DosingPumpState(
            isBolusing: Self.isBolusing(snapshot),
            isSuspended: snapshot.status.mode != .running,
            basal: Self.basal(snapshot)
        )
    }

    private static func isBolusing(_ snapshot: PumpSnapshot) -> Bool {
        if case .inProgress = snapshot.status.bolus { return true }
        if snapshot.bolusProgress != nil { return true }
        if case .commanding(.bolus) = snapshot.phase { return true }
        return snapshot.stopsInFlight.contains(.cancelBolus)
    }

    /// The contract carries no origin on a running temp basal, so the app reads
    /// it as its own. This matches what the LoopKit path does with an unset flag.
    private static func basal(_ snapshot: PumpSnapshot) -> DosingBasal {
        switch snapshot.status.basal {
        case .unknown:
            return .unknown
        case .scheduled:
            return .scheduled
        case let .temporary(rate, _, endsAt, origin):
            guard let endsAt else { return .unknown }
            // A rate the pump reports as the user's own is never cancelled
            // as if the loop had set it.
            return .temporary(DosingTempBasal(
                unitsPerHour: rate.unitsPerHour,
                endDate: endsAt,
                isAutomatic: origin != .pump
            ))
        }
    }

    private var capabilities: PumpCapabilities? {
        lock.withLock { snapshot?.capabilities }
    }

    var supportedBasalRates: [Decimal] {
        (capabilities?.tempBasal?.values ?? []).map(\.unitsPerHour)
    }

    func floorBolus(units: Decimal) -> Decimal {
        guard let grid = capabilities?.bolus else { return units }
        guard let amount = TesseraInsulinUnits.amount(units) else { return 0 }
        return grid.floor(amount)?.units ?? 0
    }

    func floorBasalRate(unitsPerHour: Decimal) -> Decimal {
        guard let grid = capabilities?.tempBasal else { return unitsPerHour }
        guard let rate = TesseraInsulinUnits.rate(unitsPerHour) else { return 0 }
        return grid.floor(rate)?.unitsPerHour ?? 0
    }

    // MARK: - Commands

    private func send(
        _ request: String,
        _ run: (PumpCoordinator) async -> DeliveryOutcome
    ) async -> DosingOutcome {
        guard let coordinator = attached() else {
            warning(.pump, "tessera dosing: \(request) not sent, no pump is attached")
            return .refused(DosingError.noPump)
        }
        info(.pump, "tessera dosing: \(request)")
        let outcome = Self.outcome(await run(coordinator))
        switch outcome {
        case .enacted:
            info(.pump, "tessera dosing: \(request) done")
        case .uncertain:
            warning(.pump, "tessera dosing: \(request) may or may not have reached the pump")
        case let .refused(error):
            warning(.pump, "tessera dosing: \(request) refused, nothing was sent", error: error)
        case let .failed(error):
            warning(.pump, "tessera dosing: \(request) failed", error: error)
        }
        return outcome
    }

    private func outOfRange(_ request: String, _ value: Decimal) -> DosingOutcome {
        warning(.pump, "tessera dosing: \(request) not sent, \(value) is not a whole number of milliunits")
        return .refused(DosingError.outOfRange)
    }

    func bolus(units: Decimal, automatic: Bool) async -> DosingOutcome {
        let request = "bolus \(units) U, \(automatic ? "automatic" : "manual")"
        guard let amount = TesseraInsulinUnits.amount(units) else { return outOfRange(request, units) }
        let activation: BolusActivation = automatic ? .automatic : .manual
        return await send(request) { await $0.bolus(amount, activation: activation) }
    }

    func cancelBolus() async -> DosingOutcome {
        await send("cancel the bolus") { await $0.cancelBolus() }
    }

    func tempBasal(unitsPerHour: Decimal, duration: TimeInterval) async -> DosingOutcome {
        let request = "temporary basal \(unitsPerHour) U/h for \(Int(duration / 60)) min"
        guard let rate = TesseraInsulinUnits.rate(unitsPerHour) else { return outOfRange(request, unitsPerHour) }
        // A temp basal of no length cancels the one that runs.
        guard duration > 0 else {
            return await send("cancel the temporary basal") { await $0.cancelTempBasal() }
        }
        return await send(request) { await $0.tempBasal(rate, duration: duration) }
    }

    func suspend() async -> DosingOutcome {
        await send("stop insulin") { await $0.suspend() }
    }

    func resume() async -> DosingOutcome {
        await send("start insulin") { await $0.resume() }
    }

    func syncBasalSchedule(_ entries: [(startOffset: TimeInterval, rate: Decimal)]) async -> DosingOutcome {
        let request = "basal profile of \(entries.count) entries"
        var schedule: [BasalScheduleEntry] = []
        for entry in entries {
            guard let rate = TesseraInsulinUnits.rate(entry.rate) else { return outOfRange(request, entry.rate) }
            schedule.append(BasalScheduleEntry(startOffset: entry.startOffset, rate: rate))
        }
        let laid = schedule
        return await send(request) { await $0.syncBasalSchedule(laid) }
    }

    var smallestBolus: Decimal? {
        capabilities?.bolus?.minimum.units
    }

    func setHeartbeat(lastReading: Date?, interval: TimeInterval?) async {
        guard let coordinator = attached() else { return }
        guard let lastReading else {
            await coordinator.setHeartbeatRequest(nil)
            return
        }
        await coordinator.setHeartbeatRequest(TesseraKit.PumpHeartbeatRequest(
            lastReadingAt: lastReading,
            nextReadingDueAt: lastReading.addingTimeInterval(interval ?? 300)
        ))
    }

    func readPumpData() async -> Bool {
        guard let coordinator = attached() else { return false }
        guard await coordinator.refresh() != nil else {
            warning(.pump, "tessera dosing: the pump did not answer the read")
            return false
        }
        return true
    }

    private func attached() -> PumpCoordinator? {
        lock.withLock { coordinator }
    }

    private static func outcome(_ outcome: DeliveryOutcome) -> DosingOutcome {
        switch outcome {
        case .approximated,
             .completed:
            return .enacted
        case .uncertain:
            return .uncertain
        case .refused(.deliveryUncertain):
            return .refused(DosingError.priorDeliveryUncertain)
        case let .refused(reason):
            return .refused(DosingError.refused(reason.rawValue))
        case let .failed(error):
            return .failed(DosingError.deviceFailure(error.message))
        }
    }
}

/// The one conversion between the app's units and the contract's milliunits.
enum TesseraInsulinUnits {
    static func amount(_ units: Decimal) -> InsulinAmount? {
        InsulinAmount(exactlyUnits: units.rounded(scale: 3))
    }

    static func rate(_ unitsPerHour: Decimal) -> InsulinRate? {
        InsulinRate(exactlyUnitsPerHour: unitsPerHour.rounded(scale: 3))
    }
}
