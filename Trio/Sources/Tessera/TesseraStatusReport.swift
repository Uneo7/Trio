import Foundation
import TesseraKit
import TesseraTrio

/// What a device status gives to the screen. No screen names a pump.
struct TesseraStatusReport: Sendable, Equatable {
    var reservoir: Decimal?
    var batteryPercent: Int?
    var replacedAt: Date?
    var expiresAt: Date?
    var highlight: Highlight?

    struct Highlight: Sendable, Equatable {
        enum Level: Sendable { case busy, warning, critical }

        var message: String
        var level: Level
        /// How far the work has got, 0 to 1. Nil when the device cannot
        /// say, which the screen shows as a wait of unknown length.
        var progress: Double?
    }

    static func highlight(of notice: PumpStatusNotice, progress: Double? = nil) -> Highlight? {
        guard let message = notice.message else { return nil }
        switch notice.level {
        case .busy: return Highlight(message: message, level: .busy, progress: progress)
        case .warning: return Highlight(message: message, level: .warning)
        case .critical: return Highlight(message: message, level: .critical)
        case .normal: return nil
        }
    }

    init(reservoir: Decimal? = nil, batteryPercent: Int? = nil, replacedAt: Date? = nil, expiresAt: Date? = nil) {
        self.reservoir = reservoir
        self.batteryPercent = batteryPercent
        self.replacedAt = replacedAt
        self.expiresAt = expiresAt
    }

    init(_ status: TesseraKit.PumpStatus, notice: PumpStatusNotice = .none) {
        reservoir = status.reservoir?.units
        batteryPercent = status.batteryPercent
        // A patch is the full device. Trio shows one age, thus a patch has priority over an infusion set.
        let worn = status.consumables.first { $0.kind == .patch }
            ?? status.consumables.first { $0.kind == .infusionSet || $0.kind == .cannula }
        replacedAt = worn?.replacedAt
        expiresAt = worn?.expiresAt
        highlight = Self.highlight(of: notice)
    }
}

/// Where a device status goes. The device data manager shows it.
protocol TesseraStatusReceiving {
    /// Until a pump is named, the header clears what it was just given.
    func nameDevice(_ name: String, artwork: Data?)
    func receive(_ report: TesseraStatusReport)
}
