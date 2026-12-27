import Foundation
import LoopKit

/// Drives a LoopKit `PumpManager` from the delivery seam.
///
/// Units cross here: the app's `Decimal` becomes the `Double` that LoopKit speaks.
final class LoopKitPumpDosing: PumpDosing {
    private let pump: PumpManager

    init(_ pump: PumpManager) {
        self.pump = pump
    }

    var isAttached: Bool { true }

    var state: DosingPumpState {
        let status = pump.status.pumpStatus
        return DosingPumpState(isBolusing: status.bolusing, isSuspended: status.suspended, basal: basal)
    }

    private var basal: DosingBasal {
        switch pump.status.basalDeliveryState {
        case .active,
             .pumpInoperable:
            return .scheduled
        case let .tempBasal(dose):
            return .temporary(DosingTempBasal(
                unitsPerHour: Decimal(dose.unitsPerHour),
                endDate: dose.endDate,
                isAutomatic: dose.automatic ?? true
            ))
        default:
            return .unknown
        }
    }

    /// Rounded to 3 dp because the kits build their tables as `Double(n) / 20` and similar, and the
    /// resulting binary error would push an entry just above the clean rate it is meant to match.
    var supportedBasalRates: [Decimal] {
        pump.supportedBasalRates.map { Decimal($0).rounded(scale: 3) }
    }

    func floorBolus(units: Decimal) -> Decimal {
        Decimal(pump.roundToSupportedBolusVolume(units: units.nearestDouble))
    }

    func floorBasalRate(unitsPerHour: Decimal) -> Decimal {
        Decimal(pump.roundToSupportedBasalRate(unitsPerHour: unitsPerHour.nearestDouble))
    }

    func bolus(units: Decimal, automatic: Bool) async -> DosingOutcome {
        let activation: BolusActivationType = automatic ? .automatic : .manualRecommendationAccepted
        return await withCheckedContinuation { continuation in
            pump.enactBolus(decisionId: nil, units: units.nearestDouble, activationType: activation) { error in
                continuation.resume(returning: Self.outcome(error))
            }
        }
    }

    func cancelBolus() async -> DosingOutcome {
        await withCheckedContinuation { continuation in
            pump.cancelBolus { result in
                switch result {
                case .success:
                    continuation.resume(returning: .enacted)
                case let .failure(error):
                    continuation.resume(returning: Self.outcome(error))
                }
            }
        }
    }

    func tempBasal(unitsPerHour: Decimal, duration: TimeInterval) async -> DosingOutcome {
        await withCheckedContinuation { continuation in
            pump.enactTempBasal(decisionId: nil, unitsPerHour: unitsPerHour.nearestDouble, for: duration) { error in
                continuation.resume(returning: Self.outcome(error))
            }
        }
    }

    func suspend() async -> DosingOutcome {
        await withCheckedContinuation { continuation in
            pump.suspendDelivery { error in
                continuation.resume(returning: Self.outcome(error))
            }
        }
    }

    func resume() async -> DosingOutcome {
        await withCheckedContinuation { continuation in
            pump.resumeDelivery { error in
                continuation.resume(returning: Self.outcome(error))
            }
        }
    }

    /// Pump managers take commands on the main thread.
    @MainActor func syncBasalSchedule(_ entries: [(startOffset: TimeInterval, rate: Decimal)]) async -> DosingOutcome {
        let items = entries.map {
            RepeatingScheduleValue(startTime: $0.startOffset, value: pump.scheduleValue(for: $0.rate))
        }
        return await withCheckedContinuation { continuation in
            pump.syncBasalRateSchedule(items: items) { result in
                switch result {
                case .success:
                    continuation.resume(returning: .enacted)
                case let .failure(error):
                    continuation.resume(returning: .failed(error))
                }
            }
        }
    }

    var smallestBolus: Decimal? {
        pump.supportedBolusVolumes.first.map { Decimal($0) }
    }

    func setHeartbeat(lastReading: Date?, interval: TimeInterval?) async {
        guard let lastReading else {
            pump.setBLEHeartbeatRequest(nil)
            return
        }
        pump.setBLEHeartbeatRequest(PumpHeartbeatRequest(
            lastCGMReadingDate: lastReading,
            expectedCGMReadingInterval: interval ?? .minutes(5)
        ))
    }

    func readPumpData() async -> Bool {
        await withCheckedContinuation { continuation in
            pump.ensureCurrentPumpData { _ in continuation.resume(returning: true) }
        }
    }

    private static func outcome(_ error: Error?) -> DosingOutcome {
        guard let error else { return .enacted }
        if case PumpManagerError.uncertainDelivery = error {
            warning(.pump, "loopkit dosing: the command may or may not have reached the pump", error: error)
            return .uncertain
        }
        warning(.pump, "loopkit dosing: the command failed", error: error)
        return .failed(error)
    }
}
