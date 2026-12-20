import Foundation
import TesseraKit
import TesseraTrio

enum TesseraDeviceRegistry {
    static func make() -> DeviceRegistry {
        var registry = DeviceRegistry()
        register(into: &registry)
        return registry
    }

    /// Call before the first `make()`. The driver reads the interval through
    /// the registry, so a host registered later loses the stored value.
    static func installSettingsHost(_ host: any DeviceSettingsHost = TesseraSettingsHost()) {
        PumpSettingsRegistry.register(host: host)
    }

    static func register(into registry: inout DeviceRegistry) {
        registry.registerOpenSourceAidPump(log: { message in
            TesseraPumpService.log(DeviceLogEntry(.debug, message))
        })
    }
}
