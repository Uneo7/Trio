import Foundation
import TesseraKit

/// What the app watches while a TesseraKit pump delivers.
struct TesseraPumpUpdate {
    var isSuspended: Bool
    /// The part of the bolus that is delivered, 0 to 1. `nil` when no bolus runs.
    var bolusFraction: Decimal?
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
            onUpdate(TesseraPumpUpdate(isSuspended: true, bolusFraction: nil))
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
            bolusFraction: Self.fraction(of: snapshot.bolusProgress)
        ))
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

    func bolus(units: Decimal, automatic: Bool) async -> DosingOutcome {
        guard let coordinator = attached() else { return .refused(DosingError.noPump) }
        guard let amount = TesseraInsulinUnits.amount(units) else { return .refused(DosingError.outOfRange) }
        let activation: BolusActivation = automatic ? .automatic : .manual
        return Self.outcome(await coordinator.bolus(amount, activation: activation))
    }

    func cancelBolus() async -> DosingOutcome {
        guard let coordinator = attached() else { return .refused(DosingError.noPump) }
        return Self.outcome(await coordinator.cancelBolus())
    }

    func tempBasal(unitsPerHour: Decimal, duration: TimeInterval) async -> DosingOutcome {
        guard let coordinator = attached() else { return .refused(DosingError.noPump) }
        guard let rate = TesseraInsulinUnits.rate(unitsPerHour) else { return .refused(DosingError.outOfRange) }
        // A temp basal of no length cancels the one that runs.
        guard duration > 0 else { return Self.outcome(await coordinator.cancelTempBasal()) }
        return Self.outcome(await coordinator.tempBasal(rate, duration: duration))
    }

    func suspend() async -> DosingOutcome {
        guard let coordinator = attached() else { return .refused(DosingError.noPump) }
        return Self.outcome(await coordinator.suspend())
    }

    func resume() async -> DosingOutcome {
        guard let coordinator = attached() else { return .refused(DosingError.noPump) }
        return Self.outcome(await coordinator.resume())
    }

    func syncBasalSchedule(_ entries: [(startOffset: TimeInterval, rate: Decimal)]) async -> DosingOutcome {
        guard let coordinator = attached() else { return .refused(DosingError.noPump) }
        var schedule: [BasalScheduleEntry] = []
        for entry in entries {
            guard let rate = TesseraInsulinUnits.rate(entry.rate) else {
                return .refused(DosingError.outOfRange)
            }
            schedule.append(BasalScheduleEntry(startOffset: entry.startOffset, rate: rate))
        }
        return Self.outcome(await coordinator.syncBasalSchedule(schedule))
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
