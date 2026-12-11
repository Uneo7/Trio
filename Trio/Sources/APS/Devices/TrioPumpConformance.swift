import AdapterTrio
import Foundation
import AdapterTrioUI
import SwiftUI

extension TrioPumpManager: TrioPumpCapabilities {
    var supportedScheduledBasalRates: [Double]? {
        (self as TrioPumpManager).supportedScheduledBasalRates
    }

    func pumpCommandProgress() async -> Trio.PumpCommandProgress? {
        guard let progress = await commandProgress else { return nil }
        return Trio.PumpCommandProgress(startedAt: progress.startedAt, steps: progress.steps)
    }
}

extension TrioPumpManager {
    /// Tells Trio this driver answers the links the app takes from the OS.
    @MainActor static func registerLinkRouting() {
        PumpLinkRouting.driverIdentifier = pluginIdentifier
        PumpLinkRouting.makeHandover = TrioPumpKits.makeHandover
    }
}
