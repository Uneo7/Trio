import Foundation

/// What a pump manager can tell Trio beyond the LoopKit contract.
///
/// Every member has a default, so a manager answers what it knows and a new
/// member breaks no manager that already conforms.
protocol TrioPumpCapabilities {
    /// The rates a *scheduled* basal takes, when they differ from the rates a
    /// temp basal takes.
    var supportedScheduledBasalRates: [Double]? { get }

    /// How far the running command has got. Nil when nothing runs.
    func pumpCommandProgress() async -> PumpCommandProgress?
}

extension TrioPumpCapabilities {
    var supportedScheduledBasalRates: [Double]? { nil }
    func pumpCommandProgress() async -> PumpCommandProgress? { nil }
}

/// How far a command has got, in exchanges rather than in percent: the total
/// is unknown until the pump answers.
struct PumpCommandProgress: Equatable {
    let startedAt: Date
    let steps: Int
}
