import Foundation
import TesseraTrio

/// How often the app reads the device. The app owns it, not the device, so it
/// outlives any one driver and survives a launch.
actor TesseraSettingsHost: DeviceSettingsHost {
    static let defaultsKey = "tessera.refreshIntervalSeconds"
    /// A pump answers over BLE. A short period drains its battery and the
    /// phone's for no gain: the loop runs on the glucose reading.
    static let shortest: TimeInterval = 30

    private let defaults: UserDefaults
    private let fallback: TimeInterval

    init(defaults: UserDefaults = .standard, fallback: TimeInterval = 300) {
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

    var insulinTypes: [String] { DeviceCatalog.allowedInsulinIdentifiers }

    static let insulinKey = "tessera.insulinType"

    var insulinType: String? { Self.storedInsulinType(defaults) }

    func setInsulinType(_ identifier: String?) {
        defaults.set(identifier, forKey: Self.insulinKey)
    }

    /// Read off the actor: the insulin curve is wanted synchronously, while a
    /// dose is stored.
    nonisolated static func storedInsulinType(_ defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: insulinKey)
    }
}
