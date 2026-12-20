import Foundation
import PumpHostKit
import TesseraKit
import TesseraTrio
import YpsoTessera

enum TesseraDeviceRegistry {
    /// One link is spent once, whichever path reads it.
    static let once = OneShotLinks()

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

    /// How often the app reads a device, as the person set it.
    static func readIntervalSeconds() async -> TimeInterval {
        await PumpSettingsRegistry.host.refreshIntervalSeconds
    }

    static func register(into registry: inout DeviceRegistry) {
        registry.registerPumpKits(host: hostInputs())
    }

    /// The few things only the app has. Each kit builds the rest itself, on
    /// the storage namespace of its own driver, so nothing here names a
    /// pump.
    static func hostInputs() -> PumpHostInputs {
        let scheme = TesseraSessionLinkFormat.appScheme(excluding: PumpKits.linkSchemes.first ?? "")
        return PumpHostInputs(
            format: TesseraSessionLinkFormat(scheme: scheme),
            sessionLinkScheme: scheme,
            once: once,
            log: { message in TesseraPumpService.log(DeviceLogEntry(.debug, message)) }
        )
    }
}
