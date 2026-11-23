import Foundation
import PumpHostKit
@testable import TrioPumpAdapter
import XCTest

/// The arithmetic rules from the mapping tables, checked for exactness rather
/// than for "close enough" — the whole reason Trio stores `Decimal`.
final class UnitConversionTests: XCTestCase {
    func testDoubleFromLoopKitBecomesTheDecimalTheUserTyped() {
        // `Decimal(2.37)` would be the binary double's value. The user asked
        // for 2.37 units and that is what has to be converted.
        XCTAssertEqual(TrioInsulin.decimalUnits(fromLoopKit: 2.37), Decimal(string: "2.37"))
        XCTAssertEqual(TrioInsulin.decimalUnits(fromLoopKit: 0.05), Decimal(string: "0.05"))
        XCTAssertEqual(TrioInsulin.decimalUnits(fromLoopKit: 0.1), Decimal(string: "0.1"))
    }

    func testMilliunitsAreExactAndNeverRoundUp() {
        XCTAssertEqual(TrioInsulin.milliunits(flooring: Decimal(string: "2.37")!), 2370)
        XCTAssertEqual(TrioInsulin.milliunits(flooring: Decimal(string: "0.05")!), 50)
        // 2.3749 U must not become 2375 mU.
        XCTAssertEqual(TrioInsulin.milliunits(flooring: Decimal(string: "2.3749")!), 2374)
        XCTAssertEqual(TrioInsulin.milliunits(flooring: Decimal(string: "0.0009")!), 0)
    }

    func testDecimalRoundTripIsExact() {
        for milliunits: UInt32 in [50, 2350, 2370, 10000, 30000] {
            XCTAssertEqual(
                TrioInsulin.decimalUnits(milliunits: milliunits),
                Decimal(milliunits) / 1000,
                "exact decimal for \(milliunits) mU"
            )
        }
    }

    func testBolusFloorsToTheDeviceGridAndNeverExceedsTheRequest() {
        let requested = TrioInsulin.milliunits(flooring: TrioInsulin.decimalUnits(fromLoopKit: 2.37))
        XCTAssertEqual(requested, 2370)

        let floored = DeviceGrid.bolus(flooring: requested, in: TestDriver.limits.bolus)
        // The pump's step is 0.05 U, so 2.37 U can only be 2.35 U.
        XCTAssertEqual(floored, 2350)
        XCTAssertLessThanOrEqual(floored!, requested, "the pump is never handed more than was asked for")
        XCTAssertEqual(TrioInsulin.decimalUnits(milliunits: floored!), Decimal(string: "2.35"))
    }

    func testAmountBelowTheSmallestSupportedBolusIsRefusedNotRoundedUp() {
        // 0.01 U with a 0.05 U minimum: there is nothing at or below it.
        let requested = TrioInsulin.milliunits(flooring: TrioInsulin.decimalUnits(fromLoopKit: 0.01))
        XCTAssertNil(DeviceGrid.bolus(flooring: requested, in: TestDriver.limits.bolus))
    }

    func testDurationsAreWholeMinutes() {
        // 29 minutes 59 seconds, on a pump whose step is 15 minutes.
        XCTAssertEqual(
            DeviceGrid.duration(flooringSeconds: 1799, in: TestDriver.limits.tempBasalDuration),
            900
        )
        XCTAssertEqual(
            DeviceGrid.duration(flooringSeconds: 1800, in: TestDriver.limits.tempBasalDuration),
            1800
        )
    }

    func testPercentTempBasalResolvesAgainstTheActiveProfile() {
        // 1.00 U/h until 08:00, 2.00 U/h after.
        let profile = [
            BasalSegment(startSecs: 0, milliunitsPerHour: 1000),
            BasalSegment(startSecs: 8 * 3600, milliunitsPerHour: 2000)
        ]
        let utc = TimeZone(secondsFromGMT: 0)!
        let sixAm = Date(timeIntervalSince1970: 6 * 3600)
        let tenAm = Date(timeIntervalSince1970: 10 * 3600)

        XCTAssertEqual(
            TempBasalResolution.absoluteMilliunitsPerHour(
                .percent(percent: 150), profile: profile, at: sixAm, timeZone: utc
            ),
            1500
        )
        // The same percentage is a different rate in the next segment. This is
        // why Trio stores absolute rates and resolves at the time it happened.
        XCTAssertEqual(
            TempBasalResolution.absoluteMilliunitsPerHour(
                .percent(percent: 150), profile: profile, at: tenAm, timeZone: utc
            ),
            3000
        )
        XCTAssertEqual(
            TempBasalResolution.absoluteMilliunitsPerHour(
                .absolute(milliunitsPerHour: 750), profile: profile, at: tenAm, timeZone: utc
            ),
            750
        )
    }

    func testPercentCannotBeResolvedWithoutAProfile() {
        // No guess, no default, no zero: nil, so the caller says so.
        XCTAssertNil(TempBasalResolution.absoluteMilliunitsPerHour(
            .percent(percent: 150), profile: [], at: Date(), timeZone: TimeZone(secondsFromGMT: 0)!
        ))
    }

    func testAbsoluteRequestBecomesAFlooredPercentOnAPercentOnlyPump() {
        let profile = [BasalSegment(startSecs: 0, milliunitsPerHour: 1000)]
        let utc = TimeZone(secondsFromGMT: 0)!
        // 1.37 U/h against a 1.00 U/h profile is 137 %, and the pump's step is
        // 10 %, so 130 % — under the request, never over it.
        let percent = TempBasalResolution.percent(
            forAbsoluteMilliunitsPerHour: 1370,
            profile: profile,
            at: Date(timeIntervalSince1970: 3600),
            timeZone: utc,
            bounds: TestDriver.percentOnlyLimits.tempBasalPercent!
        )
        XCTAssertEqual(percent, 130)
        XCTAssertEqual(
            TempBasalRate.percent(percent: percent!).resolved(againstMilliunitsPerHour: 1000),
            1300
        )
    }
}
