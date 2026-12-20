import Foundation
import Testing

@testable import Trio

/// A path with no stack behind it. The router must not know the difference.
final class StubPumpDosing: PumpDosing, @unchecked Sendable {
    var isAttached: Bool
    var state = DosingPumpState(isBolusing: false, isSuspended: false, basal: .scheduled)
    var supportedBasalRates: [Decimal] = []
    private(set) var calls: [String] = []
    private(set) var refreshes = 0

    init(isAttached: Bool) { self.isAttached = isAttached }

    func floorBolus(units: Decimal) -> Decimal { units }
    func floorBasalRate(unitsPerHour: Decimal) -> Decimal { unitsPerHour }

    func bolus(units: Decimal, automatic: Bool) async -> DosingOutcome {
        calls.append("bolus \(units) \(automatic)")
        return .enacted
    }

    func cancelBolus() async -> DosingOutcome {
        calls.append("cancelBolus")
        return .enacted
    }

    func tempBasal(unitsPerHour: Decimal, duration: TimeInterval) async -> DosingOutcome {
        calls.append("tempBasal \(unitsPerHour) \(Int(duration))")
        return .enacted
    }

    func suspend() async -> DosingOutcome {
        calls.append("suspend")
        return .enacted
    }

    func resume() async -> DosingOutcome {
        calls.append("resume")
        return .enacted
    }

    func syncBasalSchedule(_ entries: [(startOffset: TimeInterval, rate: Decimal)]) async -> DosingOutcome {
        calls.append("syncBasalSchedule(\(entries.count))")
        return .enacted
    }

    var smallestBolus: Decimal? { Decimal(string: "0.05") }

    func setHeartbeat(lastReading: Date?, interval _: TimeInterval?) async {
        calls.append("setHeartbeat(\(lastReading == nil ? "none" : "reading"))")
    }

    func readPumpData() async -> Bool {
        calls.append("readPumpData")
        return true
    }

    func refresh() async { refreshes += 1 }
}

@Suite("PumpDosingRouter") struct PumpDosingRouterTests {
    @Test("With no device, there is no path") func noPath() {
        let first = StubPumpDosing(isAttached: false)
        let second = StubPumpDosing(isAttached: false)
        let router = PumpDosingRouter(paths: [{ first }, { second }])

        #expect(router.current == nil)
    }

    @Test("The path with a device wins, whichever one it is") func attachedPathWins() {
        let first = StubPumpDosing(isAttached: false)
        let second = StubPumpDosing(isAttached: true)
        let router = PumpDosingRouter(paths: [{ first }, { second }])

        #expect(router.current === second)

        first.isAttached = true
        #expect(router.current === first)
    }

    @Test("A refresh reaches every path") func refreshReachesEveryPath() async {
        let first = StubPumpDosing(isAttached: false)
        let second = StubPumpDosing(isAttached: true)
        let router = PumpDosingRouter(paths: [{ first }, { second }])

        await router.refresh()

        #expect(first.refreshes == 1)
        #expect(second.refreshes == 1)
    }

    @Test("A command goes to the path that has the device") func commandGoesToTheAttachedPath() async {
        let first = StubPumpDosing(isAttached: false)
        let second = StubPumpDosing(isAttached: true)
        let router = PumpDosingRouter(paths: [{ first }, { second }])

        _ = await router.current?.tempBasal(unitsPerHour: Decimal(string: "0.9")!, duration: 1800)
        _ = await router.current?.suspend()

        #expect(first.calls.isEmpty)
        #expect(second.calls == ["tempBasal 0.9 1800", "suspend"])
    }
}
