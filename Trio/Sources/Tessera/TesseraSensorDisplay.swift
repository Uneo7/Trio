import Foundation
import LoopKit
import TesseraKit

/// What a Tessera sensor says about itself, in the shapes the home screen
/// reads.
///
/// A LoopKit driver answers `cgmLifecycleProgress` and `cgmStatusHighlight`.
/// A Tessera driver answers `SensorInfo`. This is the one place that turns
/// the second into the first.
enum TesseraSensorDisplay {
    /// Under this much life, the arc warns.
    static let warningWindow: TimeInterval = 12 * 60 * 60
    /// Under this much life, the arc is critical.
    static let criticalWindow: TimeInterval = 2 * 60 * 60

    static func state(of info: SensorInfo?, at now: Date) -> GlucoseSensorState {
        guard let info else { return GlucoseSensorState() }
        return GlucoseSensorState(
            display: display(of: info, at: now),
            progress: progress(of: info, at: now),
            expiresAt: info.expiresAt,
            warmupEndsAt: info.phase == .warmingUp ? info.warmupEndsAt : nil
        )
    }

    /// The ring around the reading. A sensor that gives no start or no end
    /// draws none, except once it ends: a finished sensor is a full ring.
    static func progress(of info: SensorInfo, at now: Date) -> (any DeviceLifecycleProgress)? {
        let ended = info.hasEnded(at: now)
        // A warm-up is what the person waits on, so the ring fills with it
        // rather than with a sensor life that has barely started.
        if !ended, let warming = info.warmupDone(at: now) {
            return TesseraLifecycleProgress(percentComplete: warming, progressState: .warning)
        }
        guard let used = info.lifeUsed(at: now) else {
            guard ended else { return nil }
            return TesseraLifecycleProgress(percentComplete: 1, progressState: .critical)
        }
        return TesseraLifecycleProgress(
            percentComplete: ended ? 1 : used,
            progressState: progressState(of: info, at: now)
        )
    }

    static func progressState(of info: SensorInfo, at now: Date) -> DeviceLifecycleProgressState {
        if info.hasEnded(at: now) { return .critical }
        switch info.phase {
        case .failed,
             .stopped:
            return .critical
        case .notStarted,
             .warmingUp:
            return .warning
        // A pause ends by itself. The life left is what the ring is for.
        case .expired,
             .paused,
             .running:
            break
        }
        guard let expiresAt = info.expiresAt else { return .normalCGM }
        let left = expiresAt.timeIntervalSince(now)
        if left < criticalWindow { return .critical }
        if left < warningWindow { return .warning }
        return .normalCGM
    }

    /// The tag under the reading. Nil while the sensor runs with life left:
    /// the reading and the ring already say so.
    static func display(of info: SensorInfo, at now: Date) -> CgmDisplayState? {
        guard let message = message(of: info, at: now) else { return nil }
        return CgmDisplayState(
            localizedMessage: message.text,
            imageName: message.icon,
            status: message.status,
            isWarmingUp: info.phase == .warmingUp,
            // A sensor that ended stays on screen whatever the last reading
            // was: it is the reason no new one arrives.
            alwaysShow: info.hasEnded(at: now)
        )
    }

    private static func message(
        of info: SensorInfo,
        at now: Date
    ) -> (text: String, icon: String, status: CgmDisplayStatus)? {
        if info.hasEnded(at: now) { return ended(info) }
        switch info.phase {
        case .warmingUp:
            return (String(localized: "Warming up"), "hourglass", .warning)
        case .notStarted:
            return (String(localized: "Sensor not started"), "exclamationmark.circle", .warning)
        // A pause ends by itself and asks the person for nothing. The
        // readings stop for a few minutes, which the screen already shows.
        case .expired,
             .failed,
             .paused,
             .running,
             .stopped:
            return nil
        }
    }

    private static func ended(_ info: SensorInfo) -> (text: String, icon: String, status: CgmDisplayStatus) {
        switch info.phase {
        case .failed:
            return (String(localized: "Sensor failed"), "xmark.circle", .critical)
        case .stopped:
            return (String(localized: "Sensor stopped"), "xmark.circle", .critical)
        case .expired,
             .notStarted,
             .paused,
             .running,
             .warmingUp:
            return (String(localized: "Sensor ended"), "exclamationmark.circle", .critical)
        }
    }
}

private struct TesseraLifecycleProgress: DeviceLifecycleProgress {
    let percentComplete: Double
    let progressState: DeviceLifecycleProgressState
}
