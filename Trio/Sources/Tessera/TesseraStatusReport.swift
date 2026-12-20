import Foundation
import TesseraKit

/// What a device status gives to the screen. No screen names a pump.
struct TesseraStatusReport: Sendable, Equatable {
    var reservoir: Decimal?
    var batteryPercent: Int?
    var replacedAt: Date?
    var expiresAt: Date?

    init(reservoir: Decimal? = nil, batteryPercent: Int? = nil, replacedAt: Date? = nil, expiresAt: Date? = nil) {
        self.reservoir = reservoir
        self.batteryPercent = batteryPercent
        self.replacedAt = replacedAt
        self.expiresAt = expiresAt
    }

    init(_ status: TesseraKit.PumpStatus) {
        reservoir = status.reservoir?.units
        batteryPercent = status.batteryPercent
        // A patch is the full device. Trio shows one age, thus a patch has priority over an infusion set.
        let worn = status.consumables.first { $0.kind == .patch }
            ?? status.consumables.first { $0.kind == .infusionSet || $0.kind == .cannula }
        replacedAt = worn?.replacedAt
        expiresAt = worn?.expiresAt
    }
}

/// Where a device status goes. The device data manager shows it.
protocol TesseraStatusReceiving {
    func receive(_ report: TesseraStatusReport)
}
