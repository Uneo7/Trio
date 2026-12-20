import Foundation
import TesseraKit
import Testing

@testable import Trio

@Suite("TesseraStatusReport") struct TesseraStatusReportTests {
    @Test("A status gives the reservoir in units and the battery in percent") func levels() {
        let report = TesseraStatusReport(TesseraKit.PumpStatus(
            mode: .running,
            reservoir: InsulinAmount(milliunits: 123_400),
            batteryPercent: 42
        ))
        #expect(report.reservoir == Decimal(string: "123.4"))
        #expect(report.batteryPercent == 42)
    }

    @Test("A pump that reports no level gives none") func noLevels() {
        let report = TesseraStatusReport(TesseraKit.PumpStatus(mode: .running))
        #expect(report.reservoir == nil)
        #expect(report.batteryPercent == nil)
        #expect(report.replacedAt == nil)
        #expect(report.expiresAt == nil)
    }

    @Test("The worn part gives the age") func wornPart() {
        let replaced = Date(timeIntervalSince1970: 1000)
        let expires = Date(timeIntervalSince1970: 2000)
        let report = TesseraStatusReport(TesseraKit.PumpStatus(
            mode: .running,
            consumables: [
                Consumable(kind: .reservoir, replacedAt: Date(timeIntervalSince1970: 1)),
                Consumable(kind: .infusionSet, replacedAt: replaced, expiresAt: expires)
            ]
        ))
        #expect(report.replacedAt == replaced)
        #expect(report.expiresAt == expires)
    }

    @Test("A patch has priority over an infusion set") func patchFirst() {
        let patch = Date(timeIntervalSince1970: 5000)
        let report = TesseraStatusReport(TesseraKit.PumpStatus(
            mode: .running,
            consumables: [
                Consumable(kind: .infusionSet, replacedAt: Date(timeIntervalSince1970: 1)),
                Consumable(kind: .patch, replacedAt: patch)
            ]
        ))
        #expect(report.replacedAt == patch)
    }

    @Test("A reservoir or a battery part gives no age") func notWorn() {
        let report = TesseraStatusReport(TesseraKit.PumpStatus(
            mode: .running,
            consumables: [
                Consumable(kind: .reservoir, replacedAt: Date(timeIntervalSince1970: 1)),
                Consumable(kind: .battery, replacedAt: Date(timeIntervalSince1970: 2))
            ]
        ))
        #expect(report.replacedAt == nil)
    }
}

@Suite("TesseraInsulinSnapshot") struct TesseraInsulinSnapshotTests {
    @Test("The app's insulin curve names the insulin") func curves() {
        #expect(TesseraInsulinSnapshot.insulinType(for: .rapidActing) == "novolog")
        #expect(TesseraInsulinSnapshot.insulinType(for: .ultraRapid) == "fiasp")
        #expect(TesseraInsulinSnapshot.insulinType(for: .bilinear) == nil)
    }

    @Test("Without a choice the curve names the insulin") func snapshot() {
        let snapshot = TesseraInsulinSnapshot(
            insulinType: nil, curve: .ultraRapid, actionDuration: 9, peakTime: 55
        )
        #expect(snapshot.insulinType == "fiasp")
        #expect(snapshot.actionDuration == 9)
        #expect(snapshot.peakTime == 55)
    }

    @Test("The person's choice wins over the curve") func chosenInsulin() {
        let snapshot = TesseraInsulinSnapshot(
            insulinType: "lyumjev", curve: .rapidActing, actionDuration: 9, peakTime: 55
        )
        #expect(snapshot.insulinType == "lyumjev")
    }
}
