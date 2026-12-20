import Foundation
import TesseraKit

/// The basal schedule grid of the attached device, in the terms a schedule
/// editor uses. No screen reads a TesseraKit type through this.
struct DeviceBasalGrid: Equatable {
    /// Units per hour, in ascending order.
    var rates: [Decimal]
    /// Nil until the pump answers. The editor keeps its own default.
    var minimumEntryDuration: TimeInterval?
}

extension TesseraPumpService {
    /// Nil when no Tessera device is attached.
    ///
    /// A scheduled rate and a temp basal rate are different. A pump that
    /// emulates a temp basal accepts rates there that its schedule refuses.
    func basalScheduleGrid() async -> DeviceBasalGrid? {
        guard let coordinator else { return nil }
        let capabilities = await coordinator.capabilities
        guard let grid = capabilities?.basalSchedule ?? coordinator.descriptor.nominalGrids?.basalSchedule
        else { return nil }
        return DeviceBasalGrid(
            rates: grid.values.map(\.unitsPerHour).sorted(),
            minimumEntryDuration: capabilities?.minimumBasalScheduleEntryDuration
        )
    }
}
