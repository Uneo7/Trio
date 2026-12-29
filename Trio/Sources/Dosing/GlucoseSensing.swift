import Combine
import Foundation
import LoopKit

/// What a sensor says about itself, beside the readings.
struct GlucoseSensorState {
    /// The message and the tier the home screen shows.
    var display: CgmDisplayState?
    /// How far the sensor is through its life.
    var progress: (any DeviceLifecycleProgress)?
    /// The moment the sensor ends. The home screen counts down to it and
    /// draws the arc against it.
    var expiresAt: Date?
    /// The moment the warm-up ends, while one runs.
    var warmupEndsAt: Date?
}

/// One attached glucose sensor, whichever stack drives it.
///
/// The app speaks `BloodGlucose` here. Each path converts from what its own
/// stack carries, and converts in no other place.
protocol GlucoseSensing: AnyObject {
    var isAttached: Bool { get }
    var state: GlucoseSensorState { get }
    /// The readings the sensor gives on its own. The app stores each one and
    /// then runs the loop.
    var readings: AnyPublisher<[BloodGlucose], Never> { get }
    /// The time between two readings. The pump aligns its radio on this.
    var sampleInterval: TimeInterval { get }
    /// True when the sensor wakes the app itself. Then the pump does not have
    /// to do it.
    var providesHeartbeat: Bool { get }
    /// True when the driver sends the readings to the remote service itself.
    var uploadsReadings: Bool { get }
    /// Tells the sensor which unit the person reads.
    func setDisplayUnit(_ unit: GlucoseUnits)
    /// Asks the sensor for the readings it holds. They come back on
    /// `readings`, not from this call.
    func refresh() async
    /// The app drops this sensor. The path releases what it holds.
    func delete() async
}

extension GlucoseSensing {
    func refresh() async {}
    func delete() async {}
}

/// Gives the app the glucose path that has a sensor.
///
/// The paths are in order of precedence. The first attached path wins. Nothing
/// here knows a sensor or a driver.
final class GlucoseSensingRouter {
    private let paths: [() -> (any GlucoseSensing)?]

    init(paths: [() -> (any GlucoseSensing)?]) {
        self.paths = paths
    }

    var current: (any GlucoseSensing)? {
        for path in paths {
            if let sensor = path(), sensor.isAttached {
                return sensor
            }
        }
        return nil
    }
}
