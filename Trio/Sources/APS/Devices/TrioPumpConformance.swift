import AdapterTrio
import Foundation
import SwiftUI
import YpsoKit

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
        PumpLinkRouting.makeHandover = { link, configured, onAdopt in
            guard let pump = configured as? TrioPumpManager ?? TrioPumpManager(rawState: [:]) else { return nil }
            let model = PendoraHandoverViewModel(pump: pump) { onAdopt(pump) }
            model.accept(link: link)
            return { view in AnyView(view.pendoraDrawer(model)) }
        }
    }
}
