import AdapterTrio
import Foundation

extension TrioPumpManager: TrioPumpCapabilities {
    var supportedScheduledBasalRates: [Double]? {
        (self as TrioPumpManager).supportedScheduledBasalRates
    }

    func pumpCommandProgress() async -> Trio.PumpCommandProgress? {
        guard let progress = await commandProgress else { return nil }
        return Trio.PumpCommandProgress(startedAt: progress.startedAt, steps: progress.steps)
    }

    func historySyncStartedAt() async -> Date? {
        await historySync()?.startedAt
    }
}
