import Foundation
import HealthKit
@preconcurrency import LoopKit
import PumpHostKit

// LoopKit's calls, as `Command` values.
//
// Three rules run through every one of them and they are not negotiable:
//
// 1. **Round down, twice.** Units to whole milliunits with `NSDecimalRound(.down)`,
//    then milliunits to the device grid with `Bounds::floor`. The pump is
//    never handed more than was asked for.
// 2. **Whole minutes.** Trio's durations are minutes, so seconds are floored
//    to a minute boundary before the device's own duration grid is applied.
//    `Limits` carries whole minutes for every supported pump.
// 3. **Never retry.** Nothing in this file resubmits anything. A `refused`
//    outcome is handed back to the caller as safe to change and resubmit; an
//    `unknown` outcome is handed back as uncertain and is never sent again by
//    this adapter under any circumstances.

public extension TrioPumpManager {
    // MARK: - Bolus

    func enactBolus(
        units: Double,
        activationType: BolusActivationType,
        completion: @escaping (PumpManagerError?) -> Void
    ) {
        let completion = UncheckedSendable(completion)
        guard let snapshot = preflight(.bolus, completion: { completion.value($0) }) else { return }

        // Exact decimal first, then whole milliunits at or below it, then the
        // device's own grid. `2.37 U` becomes 2370 mU becomes whatever the
        // pump's step allows at or below 2370 — never above.
        let requested = TrioInsulin.milliunits(flooring: TrioInsulin.decimalUnits(fromLoopKit: units))
        guard let bounds = snapshot.limits?.bolus else {
            finish(.notSubmitted(.noActiveBasalProfile), completion: { completion.value($0) })
            return
        }
        guard let milliunits = DeviceGrid.bolus(flooring: requested, in: bounds), milliunits > 0 else {
            finish(.notSubmitted(.belowSupportedMinimum), completion: { completion.value($0) })
            return
        }

        setBolusState(.initiating)
        run(.bolus(milliunits: milliunits), automatic: activationType.isAutomatic) { [weak self] result in
            self?.setBolusState(.noBolus)
            completion.value(result.pumpManagerError)
        }
    }

    /// `pump-shared` has no `CancelBolus` command: stopping is
    /// `Engine::stop()`, which is never refused and never queued behind the
    /// bolus it is cancelling (rule E4). That is what `emergencyStop` drives.
    ///
    /// The amount actually delivered is not in the stop's own outcome, so this
    /// returns `nil` — which LoopKit documents as "cancelled bolus information
    /// is not available". The real figure arrives with the next history sync,
    /// under the pump's own record identity, where it cannot be double-counted.
    func cancelBolus(completion: @escaping (PumpManagerResult<DoseEntry?>) -> Void) {
        let completion = UncheckedSendable(completion)
        setBolusState(.canceling)
        let session = hostSession
        Task { [weak self] in
            let run = await session.emergencyStop()
            self?.apply(events: run.events)
            self?.setBolusState(.noBolus)
            if let error = run.result.pumpManagerError {
                self?.complete { completion.value(.failure(error)) }
            } else {
                self?.complete { completion.value(.success(nil)) }
            }
        }
    }

    // MARK: - Temp basal

    func enactTempBasal(
        unitsPerHour: Double,
        for duration: TimeInterval,
        completion: @escaping (PumpManagerError?) -> Void
    ) {
        let completion = UncheckedSendable(completion)

        // Duration 0 is LoopKit's spelling of "cancel", and it maps to a
        // command of its own — a stop path, which survives a build without
        // `delivery`.
        guard duration > 0 else {
            guard preflight(.cancelTempBasal, completion: { completion.value($0) }) != nil else { return }
            setBasalDeliveryState(.cancelingTempBasal)
            run(.cancelTempBasal, automatic: true) { result in completion.value(result.pumpManagerError) }
            return
        }

        guard let snapshot = preflight(.tempBasal, completion: { completion.value($0) }) else { return }
        guard let limits = snapshot.limits else {
            finish(.notSubmitted(.noActiveBasalProfile), completion: { completion.value($0) })
            return
        }

        guard let seconds = DeviceGrid.duration(
            flooringSeconds: UInt64(max(0, duration)),
            in: limits.tempBasalDuration
        ), seconds > 0 else {
            finish(.notSubmitted(.belowSupportedMinimum), completion: { completion.value($0) })
            return
        }

        let requested = TrioInsulin.milliunits(flooring: TrioInsulin.decimalUnits(fromLoopKit: unitsPerHour))

        let rate: TempBasalRate
        if let absolute = limits.tempBasalAbsolute {
            guard let milliunitsPerHour = DeviceGrid.basalRate(flooring: requested, in: absolute) else {
                finish(.notSubmitted(.belowSupportedMinimum), completion: { completion.value($0) })
                return
            }
            rate = .absolute(milliunitsPerHour: milliunitsPerHour)
        } else if let percentBounds = limits.tempBasalPercent {
            // A percent-only pump. LoopKit only ever asks for an absolute
            // rate, so the percentage has to be computed against the profile
            // running right now — and floored, so the pump is never asked for
            // more than the absolute rate requested.
            guard let percent = TempBasalResolution.percent(
                forAbsoluteMilliunitsPerHour: requested,
                profile: snapshot.state.basalProfile,
                at: Date(),
                timeZone: snapshot.state.timeZone,
                bounds: percentBounds
            ) else {
                finish(.notSubmitted(.noActiveBasalProfile), completion: { completion.value($0) })
                return
            }
            rate = .percent(percent: percent)
        } else {
            finish(.notSubmitted(.unsupported(.tempBasal)), completion: { completion.value($0) })
            return
        }

        // Asked locally first: a rate outside the pump's limits is refused
        // without a round trip, and a refusal means nothing was sent.
        guard limitsAllowTempBasal(limits: limits, rate: rate, seconds: seconds) else {
            finish(.refused(.outOfLimits), completion: { completion.value($0) })
            return
        }

        setBasalDeliveryState(.initiatingTempBasal)
        run(.tempBasal(rate: rate, seconds: seconds), automatic: true) { result in
            completion.value(result.pumpManagerError)
        }
    }

    // MARK: - Suspend and resume

    func suspendDelivery(completion: @escaping (Error?) -> Void) {
        let completion = UncheckedSendable(completion)
        guard preflight(.suspend, completion: { completion.value($0) }) != nil else { return }
        setBasalDeliveryState(.suspending)
        run(.suspend, automatic: false) { result in completion.value(result.error) }
    }

    func resumeDelivery(completion: @escaping (Error?) -> Void) {
        let completion = UncheckedSendable(completion)
        // Resuming *starts* delivery, so it is gated by the `delivery`
        // feature while suspending is not.
        guard preflight(.resume, completion: { completion.value($0) }) != nil else { return }
        setBasalDeliveryState(.resuming)
        run(.resume, automatic: false) { result in completion.value(result.error) }
    }

    // MARK: - Schedules and limits

    func syncBasalRateSchedule(
        items scheduleItems: [RepeatingScheduleValue<Double>],
        completion: @escaping (Result<BasalRateSchedule, Error>) -> Void
    ) {
        let completion = UncheckedSendable(completion)
        guard let snapshot = preflight(.setBasalProfile, completion: { error in
            completion.value(.failure(error ?? TrioPumpAdapterError.unsupported(.setBasalProfile)))
        }) else { return }

        guard let bounds = snapshot.limits?.basal else {
            completion.value(.failure(TrioPumpAdapterError.noActiveBasalProfile))
            return
        }

        var segments: [BasalSegment] = []
        for item in scheduleItems {
            let requested = TrioInsulin.milliunits(flooring: TrioInsulin.decimalUnits(fromLoopKit: item.value))
            guard let milliunitsPerHour = DeviceGrid.basalRate(flooring: requested, in: bounds) else {
                completion.value(.failure(TrioPumpAdapterError.belowSupportedMinimum))
                return
            }
            segments.append(BasalSegment(
                startSecs: UInt64(max(0, item.startTime)),
                milliunitsPerHour: milliunitsPerHour
            ))
        }

        let profile = segments
        guard profile.isWellFormedBasalProfile else {
            completion.value(.failure(TrioPumpAdapterError.refused(.outOfLimits)))
            return
        }

        let timeZone = snapshot.state.timeZone
        run(.setBasalProfile(profile: profile), automatic: false) { [weak self] result in
            guard result.succeeded else {
                completion.value(.failure(result.error ?? TrioPumpAdapterError.failed(.host)))
                return
            }
            self?.store(basalProfile: profile)
            // The rate written back is the one the pump accepted, not the one
            // that was asked for.
            let items = profile.map {
                RepeatingScheduleValue(
                    startTime: TimeInterval($0.startSecs),
                    value: TrioInsulin.loopKitUnitsPerHour(milliunitsPerHour: $0.milliunitsPerHour)
                )
            }
            guard let schedule = BasalRateSchedule(dailyItems: items, timeZone: timeZone) else {
                completion.value(.failure(TrioPumpAdapterError.refused(.outOfLimits)))
                return
            }
            completion.value(.success(schedule))
        }
    }

    func syncDeliveryLimits(
        limits deliveryLimits: DeliveryLimits,
        completion: @escaping (Result<DeliveryLimits, Error>) -> Void
    ) {
        let completion = UncheckedSendable(completion)
        let snapshot = currentSnapshot()

        // A pump that cannot be told its limits is not an error: LoopKit asks
        // for the limits back unchanged.
        guard snapshot.capability.supports(.setDeliveryLimits) else {
            completion.value(.success(deliveryLimits))
            return
        }
        guard snapshot.pairing.isPaired else {
            completion.value(.failure(TrioPumpAdapterError.notPaired))
            return
        }

        let maxBolus = deliveryLimits.maximumBolus.map {
            TrioInsulin.milliunits(
                flooring: TrioInsulin
                    .decimalUnits(fromLoopKit: $0.doubleValue(for: .internationalUnit()))
            )
        } ?? 0
        let maxBasal = deliveryLimits.maximumBasalRate.map {
            TrioInsulin.milliunits(
                flooring: TrioInsulin
                    .decimalUnits(fromLoopKit: $0.doubleValue(for: .internationalUnitsPerHour))
            )
        } ?? 0

        run(
            .setDeliveryLimits(maxBolusMilliunits: maxBolus, maxBasalMilliunitsPerHour: maxBasal),
            automatic: false
        ) { result in
            if let error = result.error {
                completion.value(.failure(error))
            } else {
                completion.value(.success(deliveryLimits))
            }
        }
    }

    // MARK: - Status and history

    /// The half of the adapter that works on a build with `delivery` off, and
    /// the half guideline 13 says to pilot first.
    func ensureCurrentPumpData(completion: ((Date?) -> Void)?) {
        let completion = UncheckedSendable(completion)
        let session = hostSession
        Task { [weak self] in
            guard let self else { return }
            await self.refreshPairingState()
            guard self.pumpPairingState.isPaired else {
                let lastSync = self.lastSync
                self.complete { completion.value?(lastSync) }
                return
            }

            let statusRun = await session.submit(.status)
            self.apply(events: statusRun.events)
            if case let .completed(.status(status)) = statusRun.result {
                self.apply(pumpStatus: status)
            }

            if self.deliveryCapability.supports(.readHistory) {
                await self.syncHistory(session: session)
            }

            let now = Date()
            self.store { $0.lastSync = now }
            self.complete { completion.value?(now) }
        }
    }
}
