import Foundation

/// A pump that returns to its own basal schedule when a temp basal is cancelled.
protocol PumpBasalFallbackReporting {
    var basalFallsBackOnCancel: Bool { get }
}
