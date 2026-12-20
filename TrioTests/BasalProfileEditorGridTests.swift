import Foundation
import Testing

@testable import Trio

@Suite("Basal profile editor rates") struct BasalProfileEditorGridTests {
    @Test("A rate of zero is not offered, and a rate keeps three decimal places") func dropsZero() {
        let fromDevice: [Decimal] = [0, Decimal(50) / 1000, Decimal(70) / 1000]
        #expect(BasalProfileEditor.Provider.editorRates(fromDevice) == [Decimal(50) / 1000, Decimal(70) / 1000])
    }

    @Test("The rates of the device hold, up to max basal") func deviceRatesHold() {
        let grid = DeviceBasalGrid(rates: [0.05, 0.1, 0.15, 0.2], minimumEntryDuration: 3600)
        let rates = BasalProfileEditor.StateModel.rateValues(supportedRates: grid.rates, maxBasal: 0.15)
        #expect(rates == [0.05, 0.1, 0.15])
    }

    @Test("Without a device the editor keeps its own rates") func fallbackRates() {
        let rates = BasalProfileEditor.StateModel.rateValues(supportedRates: nil, maxBasal: 0.2)
        #expect(rates == TherapyBasalLimits.fallbackRates.filter { $0 <= 0.2 })
    }
}
