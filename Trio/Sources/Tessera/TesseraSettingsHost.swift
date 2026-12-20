import Foundation
import TesseraTrio

/// How often the app reads the device. The app owns it, not the device, so it
/// outlives any one driver and survives a launch.
actor TesseraSettingsHost: DeviceSettingsHost {
    static let defaultsKey = "tessera.refreshIntervalSeconds"
    static let shortest: TimeInterval = 5

    private let defaults: UserDefaults
    private let fallback: TimeInterval

    init(defaults: UserDefaults = .standard, fallback: TimeInterval = 10) {
        self.defaults = defaults
        self.fallback = fallback
    }

    var refreshIntervalSeconds: TimeInterval {
        let stored = defaults.double(forKey: Self.defaultsKey)
        return stored >= Self.shortest ? stored : fallback
    }

    func setRefreshIntervalSeconds(_ seconds: TimeInterval) {
        defaults.set(max(Self.shortest, seconds), forKey: Self.defaultsKey)
    }
}
