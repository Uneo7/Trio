import Foundation

/// How a delivery command ended.
///
/// Returned, not thrown: `uncertain` must not be lost in a generic `catch`.
enum DosingOutcome {
    case enacted
    /// Nothing reached the pump. The caller can change the request and send it again.
    case refused(Error)
    /// Something reached the pump. Nobody knows whether the pump acted on it.
    case uncertain
    /// Known not to have changed delivery.
    case failed(Error)

    var error: Error? {
        switch self {
        case .enacted: return nil
        case let .failed(error),
             let .refused(error): return error
        case .uncertain: return DosingError.uncertainDelivery
        }
    }
}

/// The reasons a pump path reports that are not an error of a driver.
///
/// `TrioAlertCategory` reads the case name, so do not rename a case without it.
enum DosingError: LocalizedError {
    case noPump
    /// Something reached the pump. Nobody knows whether the pump acted on it.
    case uncertainDelivery
    /// An earlier delivery is still unaccounted for.
    case priorDeliveryUncertain
    case refused(String)
    case deviceFailure(String)
    case outOfRange

    var errorDescription: String? {
        switch self {
        case .noPump:
            return String(localized: "No pump is set.")
        case .uncertainDelivery:
            return String(localized: "The pump may have delivered. Check the pump history.")
        case .priorDeliveryUncertain:
            return String(localized: "An earlier delivery is unaccounted for. Check the pump history.")
        case let .refused(reason):
            return String(localized: "The pump refused the command: \(reason)")
        case let .deviceFailure(message):
            return String(localized: "The pump reported a fault: \(message)")
        case .outOfRange:
            return String(localized: "The amount is out of range for this pump.")
        }
    }
}

struct DosingTempBasal {
    var unitsPerHour: Decimal
    var endDate: Date
    var isAutomatic: Bool
}

/// What the pump delivers, as the app last heard. No read of the pump.
enum DosingBasal {
    case unknown
    case scheduled
    case temporary(DosingTempBasal)
}

struct DosingPumpState {
    var isBolusing: Bool
    var isSuspended: Bool
    var basal: DosingBasal

    static let unavailable = DosingPumpState(isBolusing: false, isSuspended: true, basal: .unknown)
}

/// One attached pump, whichever stack drives it.
///
/// The app speaks `Decimal` units here. Each path converts to what its own
/// stack carries, and converts in no other place.
protocol PumpDosing: AnyObject {
    var isAttached: Bool { get }
    var state: DosingPumpState { get }
    /// Deliverable basal rates, ascending. Empty when the pump has not said.
    var supportedBasalRates: [Decimal] { get }
    /// The largest deliverable amount that is not above `units`.
    func floorBolus(units: Decimal) -> Decimal
    /// The largest deliverable rate that is not above `unitsPerHour`.
    func floorBasalRate(unitsPerHour: Decimal) -> Decimal
    func bolus(units: Decimal, automatic: Bool) async -> DosingOutcome
    func cancelBolus() async -> DosingOutcome
    func tempBasal(unitsPerHour: Decimal, duration: TimeInterval) async -> DosingOutcome
    func suspend() async -> DosingOutcome
    func resume() async -> DosingOutcome
    /// Lays the user's basal profile on the pump. `startOffset` is seconds
    /// after local midnight.
    func syncBasalSchedule(_ entries: [(startOffset: TimeInterval, rate: Decimal)]) async -> DosingOutcome
    /// The smallest bolus the pump delivers. Nil when it has not said.
    var smallestBolus: Decimal? { get }
    /// Tells the pump when the next glucose reading is due, so it can align
    /// its radio.
    func setHeartbeat(lastReading: Date?, interval: TimeInterval?) async
    /// Answers whether fresh data arrived, which is what lets the loop run.
    func readPumpData() async -> Bool
    /// Read again which device is attached. Cheap, and safe to call often.
    func refresh() async
}

extension PumpDosing {
    func refresh() async {}
}

/// Gives the loop and the controls the path that has a device.
///
/// The paths are in order of precedence. The first attached path wins. Nothing
/// here knows a pump or a driver.
final class PumpDosingRouter {
    private let paths: [() -> (any PumpDosing)?]
    private var hadPump = false

    init(paths: [() -> (any PumpDosing)?]) {
        self.paths = paths
    }

    var current: (any PumpDosing)? {
        for path in paths {
            if let pump = path(), pump.isAttached {
                hadPump = true
                return pump
            }
        }
        // Only a pump that was there and went says something is wrong. Before
        // the first attach there is nothing to warn about.
        if hadPump {
            hadPump = false
            warning(.pump, "dosing: the attached pump is gone, nothing can be delivered")
        }
        return nil
    }

    func refresh() async {
        for path in paths {
            await path()?.refresh()
        }
    }
}
