import Foundation
import Testing

@testable import Trio

@Suite("Tessera settings host") struct TesseraSettingsHostTests {
    private func defaults() -> UserDefaults {
        let name = "tessera.host.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("With nothing stored the interval is the fallback") func testFallback() async {
        let host = TesseraSettingsHost(defaults: defaults(), fallback: 10)
        #expect(await host.refreshIntervalSeconds == 10)
    }

    @Test("An interval survives a new host on the same store") func testPersists() async {
        let store = defaults()
        await TesseraSettingsHost(defaults: store).setRefreshIntervalSeconds(60)

        #expect(await TesseraSettingsHost(defaults: store).refreshIntervalSeconds == 60)
    }

    @Test("An interval below the shortest is raised to it") func testFloor() async {
        let host = TesseraSettingsHost(defaults: defaults())
        await host.setRefreshIntervalSeconds(1)

        #expect(await host.refreshIntervalSeconds == TesseraSettingsHost.shortest)
    }
}
