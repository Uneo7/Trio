import Foundation
import HealthKit
@preconcurrency import LoopKit
import PumpHostKit

// The plumbing behind the `PumpManager` conformance: the lock-guarded
// snapshot LoopKit reads synchronously, the `Task` hop onto the actor, and
// the translation of engine events into delegate callbacks.

/// A completion handler on its way onto an actor.
///
/// LoopKit's completion handlers are not `@Sendable` — the protocol predates
/// strict concurrency — and they have to cross into a `Task` to reach the
/// engine. This box is the place that crossing is admitted and justified,
/// rather than scattering `@unchecked` through the call sites: every handler
/// put in one is called exactly once, on `delegateQueue`, by code in this
/// package.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Resumes at most once, whatever the delegate does with the callback it was
/// given. A double resume is a crash, and a delegate is app code.
private final class ContinuationBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }

    func resume(_ value: Value) {
        let pending: CheckedContinuation<Value, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}

extension TrioPumpManager {
    /// Everything a command needs to know, read once, under one lock.
    struct Snapshot {
        let state: TrioPumpManagerState
        let status: PumpManagerStatus
        let pairing: PumpPairingState
        let capability: DeliveryCapability
        let limits: Limits?
    }

    var hostSession: PumpHostSession { session }

    func currentSnapshot() -> Snapshot {
        lock.withLock {
            Snapshot(
                state: state,
                status: cachedStatus,
                pairing: pairingState,
                capability: capability,
                limits: limits
            )
        }
    }

    /// The two checks every command makes before anything is sent: does this
    /// build have the command, and is there a pairing?
    ///
    /// Both answers are *states*, not faults, and both are reported with a
    /// sentence rather than a thrown host violation.
    func preflight(
        _ kind: CommandKind,
        completion: @escaping (PumpManagerError?) -> Void
    ) -> Snapshot? {
        let snapshot = currentSnapshot()
        if let reason = snapshot.capability.refusalReason(for: kind) {
            finish(.notSubmitted(reason), completion: completion)
            return nil
        }
        guard snapshot.pairing.isPaired else {
            finish(.notSubmitted(.notPaired), completion: completion)
            return nil
        }
        return snapshot
    }

    /// Submit a command and answer the caller when the engine has settled.
    func run(
        _ command: Command,
        automatic _: Bool,
        completion: @escaping @Sendable (CommandResult) -> Void
    ) {
        let session = session
        Task { [weak self] in
            // CoreBluetooth will not connect to a peripheral it has not seen,
            // and each launch builds a new transport. Binding first is what
            // turns `connect` into something other than an instant failure.
            await self?.bindPumpAddress()
            let outcome = await session.submit(command)
            guard let self else { return }
            self.applyOutcome(events: outcome.events)
            self.record(outcome.result)
            self.complete { completion(outcome.result) }
        }
    }

    /// Submit a delivering command whose dose is registered first.
    ///
    /// The same serial executor and the same FIFO gate as `run`: the only
    /// difference is that the dose exists, mutable, before the command is
    /// submitted, and is closed from the outcome afterwards.
    func runDelivering(
        _ command: Command,
        dose: TrioPumpManagerState.CommandedDose,
        completion: @escaping @Sendable (CommandResult) -> Void
    ) {
        let session = session
        Task { [weak self] in
            guard let self else { return }
            await self.bindPumpAddress()
            await self.register(commanded: dose)
            let outcome = await session.submit(command)
            self.applyOutcome(events: outcome.events)
            // A stop that reported what was delivered has already accounted
            // for this dose, so a command that then reported nothing of its
            // own is not an uncertain delivery.
            if !outcome.result.isDeliveryUncertain || self.isInFlight(dose) {
                self.record(outcome.result)
            }
            await self.settleInFlightDose(dose, result: outcome.result)
            self.complete { completion(outcome.result) }
        }
    }

    /// End a command that was never submitted, or was refused before the
    /// radio was touched.
    func finish(_ result: CommandResult, completion: @escaping (PumpManagerError?) -> Void) {
        record(result)
        let completion = UncheckedSendable(completion)
        let error = result.pumpManagerError
        complete { completion.value(error) }
        if let error {
            report(error: error)
        }
    }

    /// The `Outcome.unknown` latch.
    ///
    /// Set here and cleared only by a status read in which the engine says
    /// delivery is no longer uncertain. Nothing in this package clears it by
    /// retrying, because nothing in this package retries.
    func record(_ result: CommandResult) {
        guard result.isDeliveryUncertain else { return }
        // A delivery the user stopped is not an interrupted one. The amount
        // is still settled from the stop or from pump history; what is
        // suppressed here is the alarm, not the accounting.
        guard !lock.withLock({ isCancelling }) else { return }
        store { $0.deliveryIsUncertain = true }
        updateStatus { $0.deliveryIsUncertain = true }
        report(error: .uncertainDelivery)
    }

    func complete(_ block: @escaping @Sendable () -> Void) {
        delegateQueue.async(execute: block)
    }

    func report(error: PumpManagerError) {
        complete { [weak self] in
            guard let self else { return }
            self.delegate?.pumpManager(self, didError: error)
        }
    }

    // MARK: - Mutating stored state

    /// Called once, when a delivering command first shows progress.
    func onDeliveryStarted(_ body: @escaping @Sendable () -> Void) {
        lock.withLock { deliveryStartedHook = body }
    }

    func clearDeliveryStartedHook() {
        lock.withLock { deliveryStartedHook = nil }
    }

    private func noteDeliveryStarted() {
        let hook = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { deliveryStartedHook = nil }
            return deliveryStartedHook
        }
        hook?()
    }

    func store(_ mutate: (inout TrioPumpManagerState) -> Void) {
        lock.withLock { mutate(&state) }
        complete { [weak self] in
            guard let self else { return }
            self.delegate?.pumpManagerDidUpdateState(self)
        }
    }

    func store(basalProfile: [BasalSegment]) {
        store { $0.basalProfile = basalProfile }
    }

    /// Mutate the cached status and tell everyone who asked, if it changed.
    func updateStatus(_ mutate: (inout PumpManagerStatus) -> Void) {
        let (old, new, observers) = lock.withLock { () -> (PumpManagerStatus, PumpManagerStatus, [StatusObserver]) in
            let old = cachedStatus
            var updated = cachedStatus
            mutate(&updated)
            cachedStatus = updated
            statusObservers.removeAll { $0.observer == nil }
            return (old, updated, statusObservers)
        }
        guard old != new else { return }

        let payload = UncheckedSendable((old: old, new: new, observers: observers))
        complete { [weak self] in
            guard let self else { return }
            self.delegate?.pumpManager(self, didUpdate: payload.value.new, oldStatus: payload.value.old)
        }
        for entry in observers {
            let entryBox = UncheckedSendable(entry)
            entry.queue.async { [weak self] in
                guard let self else { return }
                entryBox.value.observer?.pumpManager(self, didUpdate: payload.value.new, oldStatus: payload.value.old)
            }
        }
    }

    func setBolusState(_ bolusState: PumpManagerStatus.BolusState) {
        updateStatus { $0.bolusState = bolusState }
    }

    func setBasalDeliveryState(_ basalDeliveryState: PumpManagerStatus.BasalDeliveryState) {
        updateStatus { $0.basalDeliveryState = basalDeliveryState }
    }

    // MARK: - Engine events

    func handle(events: [Event]) {
        apply(events: events)
    }

    /// Apply what a finished command reported, without replaying the progress
    /// it already published while it ran. Progress is a live signal: shown
    /// again after the fact it winds a finished bolus back up from zero.
    func applyOutcome(events: [Event]) {
        apply(events: events.filter {
            if case .progress = $0 { return false }
            return true
        })
    }

    func apply(events: [Event]) {
        guard !events.isEmpty else { return }
        // The engine only produces events when the pump has said something,
        // so this is the one place "it answered" is known.
        noteCommunication()
        for event in events {
            switch event {
            case let .deviceInfo(info):
                apply(deviceInfo: info)
            case let .stateChanged(engineState):
                applyEngineState(engineState)
            case let .therapyChanged(therapy):
                apply(therapy: therapy)
            case let .progress(_, delivered, requested):
                apply(progressDelivered: delivered, requested: requested)
                // The pump is delivering. Whoever asked for this dose has
                // their answer: a bolus command runs for as long as the
                // insulin takes, and nothing that waits for it to finish can
                // tell the difference between delivering and hung.
                noteDeliveryStarted()
            case let .log(level, line):
                log(level: level, line: line)
            case .finished,
                 .started,
                 .unrecognized:
                // `finished` is consumed by the command that submitted it;
                // `started` and `unrecognized` carry nothing a status needs.
                break
            }
        }
        publishSnapshot()
    }

    func apply(deviceInfo info: DeviceInfo) {
        lock.withLock {
            limits = info.limits
            capabilities = info.capabilities
            state.pumpSerial = info.serial
            state.pumpFirmware = info.firmware
            state.variantId = info.variant
            if let capacity = info.capabilities.reservoirCapacityMilliunits {
                state.reservoirCapacityMilliunits = capacity
            }
        }
        complete { [weak self] in
            guard let self else { return }
            self.delegate?.pumpManagerDidUpdateState(self)
        }
    }

    func apply(therapy: TherapyState) {
        let snapshot = currentSnapshot()
        let now = Date()
        let basal = basalDeliveryState(from: therapy, snapshot: snapshot, at: now)
        let bolus = bolusState(from: therapy, at: now)
        updateStatus {
            $0.basalDeliveryState = basal
            $0.bolusState = bolus
        }
    }

    func apply(pumpStatus: PumpStatus) {
        // The status the pump reported, kept as reported: the settings screen
        // renders this, and `cachedStatus` below is LoopKit's translation of
        // it rather than a second copy of it.
        lock.withLock {
            lastPumpStatus = pumpStatus
            lastCommunication = Date()
        }
        defer { publishSnapshot() }

        // Battery is whole percent on the ABI and 0...1 in LoopKit.
        let battery = pumpStatus.batteryPercent.map { Double($0) / 100.0 }
        if let reservoir = pumpStatus.reservoirMilliunits {
            report(reservoirMilliunits: reservoir, at: Date())
        }
        apply(therapy: pumpStatus.therapy)
        updateStatus {
            $0.pumpBatteryChargeRemaining = battery
            // The engine is the authority on whether delivery is still
            // uncertain. It is cleared here and nowhere else.
            $0.deliveryIsUncertain = pumpStatus.deliveryUncertain
        }
        store { $0.deliveryIsUncertain = pumpStatus.deliveryUncertain }
    }

    /// What this bolus was for, in milliunits.
    ///
    /// The pump's own figure when it gives one, otherwise what this adapter
    /// asked for. A pump that reports nothing must not turn into "0 U of 0 U"
    /// on screen while insulin is running: the amount commanded is known here
    /// and is the honest total.
    private func totalMilliunits(reported: UInt32) -> UInt32 {
        guard reported == 0 else { return reported }
        return lock.withLock { state.inFlightDose?.requestedMilliunits } ?? 0
    }

    func apply(progressDelivered delivered: UInt32, requested rawRequested: UInt32) {
        let now = Date()
        let requested = totalMilliunits(reported: rawRequested)
        noteInFlight(deliveredMilliunits: delivered)
        let dose = DoseEntry(
            type: .bolus,
            startDate: now,
            endDate: now,
            value: TrioInsulin.loopKitUnits(milliunits: requested),
            unit: .units,
            decisionId: nil,
            deliveredUnits: TrioInsulin.loopKitUnits(milliunits: delivered),
            isMutable: true
        )
        setBolusState(.inProgress(dose))
        let reporter = lock.withLock { progressReporter }
        reporter?.update(
            deliveredUnits: TrioInsulin.loopKitUnits(milliunits: delivered),
            percentComplete: requested == 0 ? 0 : Double(delivered) / Double(requested)
        )
    }

    private func basalDeliveryState(
        from therapy: TherapyState,
        snapshot: Snapshot,
        at now: Date
    ) -> PumpManagerStatus.BasalDeliveryState? {
        switch therapy.mode {
        case .off,
             .suspended:
            return .suspended(now)
        case .unknown,
             .unrecognized:
            return nil
        case .running:
            switch therapy.basal {
            case .scheduled:
                return .active(now)
            case let .temporary(rate, seconds):
                // Trio stores absolute rates, so a percentage has to be
                // resolved against the active profile before it is reported.
                guard let milliunitsPerHour = TempBasalResolution.absoluteMilliunitsPerHour(
                    rate,
                    profile: snapshot.state.basalProfile,
                    at: now,
                    timeZone: snapshot.state.timeZone
                ) else {
                    // No profile to resolve against: say a temp basal is
                    // running without inventing its rate.
                    return .active(now)
                }
                let dose = DoseEntry(
                    type: .tempBasal,
                    startDate: now,
                    endDate: now.addingTimeInterval(TimeInterval(seconds)),
                    value: TrioInsulin.loopKitUnitsPerHour(milliunitsPerHour: milliunitsPerHour),
                    unit: .unitsPerHour,
                    decisionId: nil,
                    isMutable: true
                )
                return .tempBasal(dose)
            case .unknown,
                 .unrecognized:
                // The mode is the authority on whether insulin is being
                // delivered, and it says running. Only the basal *detail* is
                // missing — whether a temp basal is layered on the schedule.
                // Reporting nothing here is not neutral: Loop reads an absent
                // basal state as a suspended pump and refuses every delivery,
                // which is the opposite of what the pump just said.
                return .active(now)
            }
        }
    }

    private func bolusState(from therapy: TherapyState, at now: Date) -> PumpManagerStatus.BolusState {
        switch therapy.bolus {
        case let .immediate(reportedMilliunits, deliveredMilliunits):
            // A bolus status that has cleared decodes as an immediate bolus
            // of nothing. That is not a bolus in progress: rendering it as
            // one leaves "0 U of 0 U" on screen after every delivery.
            guard reportedMilliunits > 0 || deliveredMilliunits > 0 else { return .noBolus }
            let requestedMilliunits = totalMilliunits(reported: reportedMilliunits)
            let dose = DoseEntry(
                type: .bolus,
                startDate: now,
                endDate: now,
                value: TrioInsulin.loopKitUnits(milliunits: requestedMilliunits),
                unit: .units,
                decisionId: nil,
                deliveredUnits: TrioInsulin.loopKitUnits(milliunits: deliveredMilliunits),
                isMutable: true
            )
            return .inProgress(dose)
        case .idle,
             .unknown,
             .unrecognized:
            return .noBolus
        }
    }

    // MARK: - Delegate traffic

    func report(reservoirMilliunits: UInt32, at date: Date) {
        let units = TrioInsulin.loopKitUnits(milliunits: reservoirMilliunits)
        complete { [weak self] in
            guard let self else { return }
            self.delegate?.pumpManager(self, didReadReservoirValue: units, at: date) { _ in }
        }
    }

    func log(level: UInt8, line: String) {
        let type: DeviceLogEntryType = level >= 3 ? .error : .delegate
        let identifier = lock.withLock { state.pumpSerial }
        complete { [weak self] in
            guard let self else { return }
            self.delegate?.deviceManager(
                self,
                logEventForDeviceIdentifier: identifier,
                type: type,
                message: line,
                completion: nil
            )
        }
    }

    // MARK: - The doses this adapter commanded

    /// How far a pump's own record of a dose may sit from the moment this
    /// adapter submitted it and still be that dose.
    ///
    /// It covers the round trip and the pump's own clock, which is nobody
    /// else's. Ten minutes is the compromise this adapter takes: tight enough
    /// that a bolus the user starts on the pump is not swallowed as one of
    /// ours, wide enough that an unsynchronised pump clock does not split one
    /// dose into two. The amount has to agree as well, which is what makes it
    /// safe to be this wide.
    static let doseMatchWindow: TimeInterval = 10 * 60

    /// How long a finished dose is kept. Long enough for pump history to be
    /// read after a long disconnection, and no longer.
    static let doseRecordRetention: TimeInterval = 24 * 60 * 60

    /// How often the pump's clock is offered to the driver for checking. The
    /// check itself is one read; only an actual adjustment costs anything.
    static let clockSyncInterval: TimeInterval = 60 * 60

    /// The dose as it stands now: still delivering, amount still to change.
    func pendingEvent(for dose: TrioPumpManagerState.CommandedDose) -> NewPumpEvent {
        let insulinType = lock.withLock { state.insulinType }
        let requested = TrioInsulin.loopKitUnits(milliunits: dose.requestedMilliunits)
        let entry = DoseEntry(
            type: .bolus,
            startDate: dose.startDate,
            endDate: dose.startDate.addingTimeInterval(estimatedDuration(toBolus: requested)),
            value: requested,
            unit: .units,
            decisionId: nil,
            deliveredUnits: TrioInsulin.loopKitUnits(milliunits: dose.deliveredMilliunits),
            insulinType: insulinType,
            automatic: dose.automatic,
            isMutable: true
        )
        return NewPumpEvent(date: dose.startDate, dose: entry, raw: dose.raw, title: "Bolus", type: .bolus)
    }

    /// The same dose, accounted for: what was delivered, when it ended.
    func finalEvent(
        for dose: TrioPumpManagerState.CommandedDose,
        deliveredMilliunits: UInt32,
        endDate: Date
    ) -> NewPumpEvent {
        let insulinType = lock.withLock { state.insulinType }
        let entry = DoseEntry(
            type: .bolus,
            startDate: dose.startDate,
            endDate: max(endDate, dose.startDate),
            value: TrioInsulin.loopKitUnits(milliunits: dose.requestedMilliunits),
            unit: .units,
            decisionId: nil,
            deliveredUnits: TrioInsulin.loopKitUnits(milliunits: deliveredMilliunits),
            insulinType: insulinType,
            automatic: dose.automatic,
            isMutable: false
        )
        return NewPumpEvent(date: dose.startDate, dose: entry, raw: dose.raw, title: "Bolus", type: .bolus)
    }

    /// Register the dose before anything is sent, so a link lost a moment
    /// later leaves a dose Loop knows about rather than nothing at all.
    func register(commanded dose: TrioPumpManagerState.CommandedDose) async {
        store {
            $0.commandedDoses.append(dose)
            if $0.doseRecordStart == nil { $0.doseRecordStart = dose.startDate }
        }
        // Appended, not a replacement: this adds a mutable dose rather than
        // claiming to know the whole of pending delivery.
        _ = await deliver(events: [pendingEvent(for: dose)], lastReconciliation: nil, replacePendingEvents: false)
    }

    /// Whether `dose` may still be delivering.
    func isInFlight(_ dose: TrioPumpManagerState.CommandedDose) -> Bool {
        lock.withLock { state.commandedDoses.first { $0.identifier == dose.identifier }?.isInFlight ?? false }
    }

    /// Note what the pump has delivered so far, without changing identity.
    func noteInFlight(deliveredMilliunits: UInt32) {
        lock.withLock {
            // The most recent, not the first: a dose whose outcome was
            // uncertain stays in flight until pump history accounts for it,
            // and keying on the first would write every later dose's progress
            // onto that stale one and close it with another dose's amount.
            guard let index = state.commandedDoses.lastIndex(where: { $0.isInFlight }),
                  deliveredMilliunits > state.commandedDoses[index].deliveredMilliunits
            else { return }
            state.commandedDoses[index].deliveredMilliunits = deliveredMilliunits
        }
    }

    /// Close the dose in flight under its own identity, once, and tell Loop.
    /// Returns the finalized dose, or nil when there was nothing to close.
    @discardableResult
    func finalizeInFlightDose(deliveredMilliunits: UInt32, endDate: Date) async -> DoseEntry? {
        let dose: TrioPumpManagerState.CommandedDose? = lock.withLock {
            guard let index = state.commandedDoses.lastIndex(where: { $0.isInFlight }) else { return nil }
            state.commandedDoses[index].deliveredMilliunits = deliveredMilliunits
            state.commandedDoses[index].finishedDate = endDate
            return state.commandedDoses[index]
        }
        guard let dose else { return nil }
        complete { [weak self] in
            guard let self else { return }
            self.delegate?.pumpManagerDidUpdateState(self)
        }
        let event = finalEvent(for: dose, deliveredMilliunits: deliveredMilliunits, endDate: endDate)
        _ = await deliver(events: [event], lastReconciliation: nil, replacePendingEvents: false)
        return event.dose
    }

    /// Close the dose in flight from the outcome of the command that was
    /// delivering it. An `uncertain` outcome closes nothing: the dose stays
    /// mutable until the pump's own history says what happened.
    func settleInFlightDose(_ dose: TrioPumpManagerState.CommandedDose, result: CommandResult) async {
        guard isInFlight(dose) else { return }
        let delivered: UInt32
        var endDate = Date()
        switch result {
        case let .completed(report):
            if case let .delivered(milliunits) = report {
                // Zero from a command that ran to completion is not a
                // measurement, it is the absence of one — a pump whose bolus
                // status has already cleared reads as zero. Closing the dose
                // on it would record no insulin for insulin that went in, and
                // Loop would then dose again on an IOB that is missing it.
                guard milliunits > 0 else {
                    Self.hostLog("bolus completed reporting nothing delivered; leaving it to pump history")
                    return
                }
                delivered = milliunits
            } else {
                delivered = dose.requestedMilliunits
            }
        case let .approximated(approximation):
            guard case let .bolus(_, deliveredMilliunits, seconds) = approximation else {
                delivered = dose.requestedMilliunits
                break
            }
            guard deliveredMilliunits > 0 else {
                // Same reasoning. The dose stays mutable, so it keeps
                // counting at the amount commanded until the pump's own
                // record says what really came out.
                Self.hostLog("bolus approximated at nothing delivered; leaving it to pump history")
                return
            }
            delivered = deliveredMilliunits
            endDate = dose.startDate.addingTimeInterval(TimeInterval(seconds))
        case .failed,
             .notSubmitted,
             .refused:
            // Nothing reached the pump, or it is known not to have taken
            // effect. The dose is closed at zero rather than left pending —
            // and then forgotten, because a dose the pump never had must
            // never match a record of one the user gave on the pump.
            await finalizeInFlightDose(deliveredMilliunits: 0, endDate: endDate)
            store { $0.commandedDoses.removeAll { $0.identifier == dose.identifier } }
            return
        case .uncertain:
            return
        }
        await finalizeInFlightDose(deliveredMilliunits: delivered, endDate: endDate)
    }

    /// The delivered amount reported by the command that was delivering,
    /// taken from its own `Event.finished` rather than from the stop's.
    static func deliveredMilliunits(inFinishedEvents events: [Event], excluding stopId: UInt32?) -> UInt32? {
        for event in events.reversed() {
            guard case let .finished(id, outcome) = event, id != stopId else { continue }
            switch outcome {
            case let .completed(report):
                if case let .delivered(milliunits) = report { return milliunits }
            case let .approximated(approximation):
                if case let .bolus(_, deliveredMilliunits, _) = approximation { return deliveredMilliunits }
            default:
                continue
            }
        }
        return nil
    }

    // MARK: - History

    /// A commanded dose as the pump's own record closes it.
    struct FinalizedDose {
        let identifier: String
        let deliveredMilliunits: UInt32
        let endDate: Date
        let event: NewPumpEvent
    }

    /// What one history read produced.
    /// At most this many records per read. Short enough that the session gate
    /// frees between lots, so a status can run while a long sync is working
    /// through a pump that has been in service for years.
    static let historyPageSize: UInt16 = 100

    /// The widest single read. Past this the window is accepted as it stands:
    /// a pump years into service holds records Trio has no use for, and
    /// `doseRecordStart` already marks where its own record begins.
    static let historyPageCap: UInt16 = 2000

    struct HistorySync {
        var events: [NewPumpEvent] = []
        var highestSequence: UInt32?
        /// The pump's own high-watermark, so the caller knows whether this
        /// page caught up or another is owed.
        var newest: UInt32?
        /// How many records the page carried, before any were filtered out —
        /// a full page is what says the window may have cut something off.
        var entryCount: Int = 0
        /// The oldest record in the page. Above the cursor on a full page
        /// means there is a gap below the window.
        var oldestSequence: UInt32?
        /// The dose that was in flight, as pump history accounts for it.
        var finalizedInFlight: FinalizedDose?
    }

    /// Read history after the last record Trio accepted, and reconcile it
    /// against the doses this adapter commanded.
    ///
    /// The pump is the source of truth, and the record of what was commanded
    /// is what tells its records apart:
    ///
    /// * A record that matches a commanded dose *is* that dose. It closes it,
    ///   under the identity the dose was registered with, and is not also
    ///   reported under the pump's own record identity — one dose, one
    ///   identity, no duplicate.
    /// * A bolus that matches nothing was programmed on the pump itself, and
    ///   says so. It is never dropped: the insulin is in the user, whoever
    ///   asked for it.
    /// * Anything this adapter does not command, and anything from before it
    ///   began keeping the record, makes no claim either way.
    func readHistory(session: PumpHostSession, limit: UInt16 = TrioPumpManager.historyPageSize) async -> HistorySync {
        let snapshot = currentSnapshot()
        let run = await session.submit(.readHistory(
            after: snapshot.state.lastHistorySequence,
            limit: limit
        ))
        applyOutcome(events: run.events)
        guard case let .completed(.history(entries, newest)) = run.result else { return HistorySync() }
        guard !entries.isEmpty else { return HistorySync(newest: newest) }
        guard let serial = currentSnapshot().state.pumpSerial else { return HistorySync(newest: newest) }

        // The cursor must never pass a record the pump has not finished with.
        //
        // A delivery is completed by rewriting its *start* record in place,
        // under the same sequence (`LOG_CompleteDeliveryRecord`). A cursor
        // that has already moved past that sequence will never be offered the
        // rewritten version — the driver's walk stops at a record at or below
        // the cursor that is no longer running — so the finished dose is never
        // reported, and a `replacePendingEvents` batch then deletes the
        // mutable row that was standing in for it. The insulin disappears
        // from Trio's record entirely, which reads as a low IOB and invites
        // another dose on top of it.
        //
        // Only the records this cursor is walking count here. The page also
        // carries the pump's alarm and complaint logs, whose sequences live in
        // their own numbering — mixing them in makes the oldest sequence in
        // the page look far below the cursor, which silently disables the
        // gap check below and lets a page quietly hide older records.
        let cursor = snapshot.state.lastHistorySequence
        let walked = entries.filter { $0.sequence > cursor }
        let unfinished = walked.filter(\.isStillRunning).map(\.sequence).min()
        let passable = walked.map(\.sequence).filter { sequence in
            guard let unfinished else { return true }
            return sequence < unfinished
        }

        var sync = HistorySync(
            events: [],
            highestSequence: passable.max(),
            newest: newest,
            entryCount: walked.count,
            oldestSequence: walked.map(\.sequence).min()
        )
        var unmatched = snapshot.state.commandedDoses

        for entry in entries {
            if let index = bestMatch(for: entry, in: unmatched) {
                let dose = unmatched.remove(at: index)
                guard dose.isInFlight,
                      case let .bolus(_, _, deliveredMilliunits, seconds, _, inProgress) = entry.event,
                      !inProgress
                else {
                    // Already accounted for under its own identity, or still
                    // running. Reporting the pump's record of it as well
                    // would be a second dose.
                    continue
                }
                let endDate = HistoryMapping.date(ofEntry: entry).addingTimeInterval(TimeInterval(seconds))
                sync.finalizedInFlight = FinalizedDose(
                    identifier: dose.identifier,
                    deliveredMilliunits: deliveredMilliunits,
                    endDate: endDate,
                    event: finalEvent(for: dose, deliveredMilliunits: deliveredMilliunits, endDate: endDate)
                )
                continue
            }
            if case let .bolus(_, requestedMilliunits, deliveredMilliunits, _, _, inProgress) = entry.event {
                // A bolus the adapter commanded but could not recognise here
                // is reported twice: once as the dose in flight, once as the
                // pump's own record. Say why it did not match.
                let at = HistoryMapping.date(ofEntry: entry)
                let nearest = unmatched.map { abs(at.timeIntervalSince($0.startDate)) }.min()
                Self.hostLog(
                    "unmatched bolus: requested \(requestedMilliunits) mU, delivered \(deliveredMilliunits) mU, "
                        + "inProgress \(inProgress), nearest commanded dose "
                        + (nearest.map { String(format: "%.0f s away", $0) } ?? "none")
                        + ", commanded \(unmatched.map(\.requestedMilliunits))"
                )
            }
            guard let event = HistoryMapping.newPumpEvent(
                from: entry,
                serial: serial,
                profile: snapshot.state.basalProfile,
                timeZone: snapshot.state.timeZone,
                insulinType: snapshot.state.insulinType,
                wasProgrammedByPumpUI: programmedOnThePump(entry, recordStart: snapshot.state.doseRecordStart)
            ) else { continue }
            sync.events.append(event)
        }
        return sync
    }

    /// The commanded dose a history record is, if it is one of them: the same
    /// amount, at about the same moment, and the closest such dose in time.
    ///
    /// Only boluses are compared, because a bolus is the only thing this
    /// adapter keeps a per-dose record of. Nothing about the driver, the
    /// protocol or the pump is assumed beyond `HistoryEntry` itself.
    private func bestMatch(
        for entry: HistoryEntry,
        in doses: [TrioPumpManagerState.CommandedDose]
    ) -> Int? {
        // An extended record is a temp basal this adapter delivered as one,
        // never a bolus it commanded, so it must not close one.
        guard case let .bolus(kind, requestedMilliunits, deliveredMilliunits, _, _, _) = entry.event,
              kind != .extended
        else { return nil }
        let at = HistoryMapping.date(ofEntry: entry)
        let candidates = doses.enumerated().filter { _, dose in
            guard abs(at.timeIntervalSince(dose.startDate)) <= Self.doseMatchWindow else { return false }
            // The amount the pump recorded as asked for is the one to compare:
            // what it delivered may be less, because a dose can be stopped.
            // A dose already closed knows exactly what came out of it, so its
            // own record matches that figure. Letting it absorb anything
            // merely *smaller* lets a bolus the user gave on the pump a few
            // minutes later vanish into it — and that insulin is in the
            // person whoever asked for it.
            guard dose.isInFlight else {
                return requestedMilliunits == dose.deliveredMilliunits
                    || deliveredMilliunits == dose.deliveredMilliunits
            }
            if requestedMilliunits == dose.requestedMilliunits { return true }
            // A bolus that was stopped is recorded by the pump at what went
            // in, not at what was asked for: a 5 U dose cancelled at 1.11 U
            // comes back as a request for 1.11 U. Demanding equality there
            // leaves the pump's own record unmatched, and it is then reported
            // a second time as a dose programmed on the pump — the same
            // insulin counted twice.
            return requestedMilliunits <= dose.requestedMilliunits
                && deliveredMilliunits <= dose.requestedMilliunits
        }
        return candidates.min {
            abs(at.timeIntervalSince($0.element.startDate)) < abs(at.timeIntervalSince($1.element.startDate))
        }?.offset
    }

    /// Whether an unmatched record was programmed on the pump's own screen.
    ///
    /// Said only about a dose this adapter would have commanded itself — a
    /// bolus — and only about one new enough to be compared against a complete
    /// record of what it commanded. Everywhere else the answer is "no claim",
    /// which is what `false` means to LoopKit.
    private func programmedOnThePump(_ entry: HistoryEntry, recordStart: Date?) -> Bool {
        switch entry.event {
        case .bolus,
             .extendedBolusEnded:
            guard let recordStart else { return false }
            return HistoryMapping.date(ofEntry: entry) >= recordStart
        default:
            return false
        }
    }

    /// How far delivery is accounted for, for this sync.
    ///
    /// It is the moment the pump answered — except that it never moves past a
    /// dose this adapter started and cannot yet account for.
    func reconciliationDate(at syncDate: Date, unaccounted dose: TrioPumpManagerState.CommandedDose?) -> Date {
        guard let dose else { return syncDate }
        return min(syncDate, dose.startDate)
    }

    /// Hand the events to Trio and wait for it to say it stored them.
    /// Returns nil when Trio stored the events, or a description of why it
    /// did not. A description rather than the `Error` itself: the error comes
    /// from app code, and nothing the cursor decision needs survives
    /// re-wrapping it.
    func deliver(
        events: [NewPumpEvent],
        lastReconciliation: Date?,
        replacePendingEvents: Bool
    ) async -> String? {
        let payload = UncheckedSendable(events)
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let box = ContinuationBox(continuation)
            complete { [weak self] in
                guard let self, let delegate = self.delegate else {
                    // No delegate means nothing stored them, so the cursor
                    // must not advance.
                    box.resume("no delegate to store pump events")
                    return
                }
                delegate.pumpManager(
                    self,
                    hasNewPumpEvents: payload.value,
                    lastReconciliation: lastReconciliation,
                    replacePendingEvents: replacePendingEvents
                ) { error in box.resume(error.map { "\($0)" }) }
            }
        }
    }
}

/// A dose progress reporter fed by `Event.progress`.
final class TrioDoseProgressReporter: DoseProgressReporter, @unchecked Sendable {
    private let lock = NSLock()
    private let queue: DispatchQueue
    private var observers: [WeakObserver] = []
    private var current = DoseProgress(deliveredUnits: 0, percentComplete: 0)

    private struct WeakObserver {
        weak var observer: DoseProgressObserver?
    }

    init(queue: DispatchQueue) { self.queue = queue }

    var progress: DoseProgress { lock.withLock { current } }

    func addObserver(_ observer: DoseProgressObserver) {
        lock.withLock {
            observers.removeAll { $0.observer == nil }
            observers.append(WeakObserver(observer: observer))
        }
    }

    func removeObserver(_ observer: DoseProgressObserver) {
        lock.withLock { observers.removeAll { $0.observer === observer || $0.observer == nil } }
    }

    func update(deliveredUnits: Double, percentComplete: Double) {
        let observers: [WeakObserver] = lock.withLock {
            current = DoseProgress(deliveredUnits: deliveredUnits, percentComplete: percentComplete)
            self.observers.removeAll { $0.observer == nil }
            return self.observers
        }
        let payload = UncheckedSendable(observers)
        queue.async { [weak self] in
            guard let self else { return }
            for entry in payload.value { entry.observer?.doseProgressReporterDidUpdate(self) }
        }
    }
}
