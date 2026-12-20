@testable import Trio

struct MockTDDStorage: TDDStorage {
    func calculateTDD(
        roundToSupportedBasalRate _: @escaping (Double) -> Double,
        pumpHistory _: [Trio.PumpHistoryEvent],
        basalProfile _: [Trio.BasalProfileEntry]
    ) async throws -> Trio.TDDResult {
        TDDResult(total: 0, bolus: 0, tempBasal: 0, scheduledBasal: 0, weightedAverage: 0, hoursOfData: 0)
    }

    func storeTDD(_: Trio.TDDResult) async { /* skip */ }
    func hasSufficientTDD() async throws -> Bool { true }
}
