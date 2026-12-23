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

    /// The profile a setup checks the pump against. Read straight from
    /// storage: the setup runs before the device graph is built.
    static func storedBasalProfile() -> [HostBasalEntry] {
        let storage = BaseFileStorage()
        let entries = storage.retrieve(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self)
            ?? [BasalProfileEntry](from: OpenAPS.defaults(for: OpenAPS.Settings.basalProfile))
            ?? []
        return entries.map {
            HostBasalEntry(startSeconds: $0.minutes * 60, unitsPerHour: Double($0.rate))
        }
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
        let scheme = TesseraSessionLinkFormat.appScheme(excluding: PumpKits.linkSchemes)
        return PumpHostInputs(
            format: TesseraSessionLinkFormat(scheme: scheme),
            sessionLinkScheme: scheme,
            once: once,
            basalProfile: { storedBasalProfile() },
            waitingLink: { MainActor.assumeIsolated { TesseraLinkInbox.shared.takePending() } },
            log: { message in
                guard keepsInTheJournal(message) else { return }
                TesseraPumpService.log(DeviceLogEntry(.debug, message))
            }
        )
    }

    /// The host writes a line for each radio operation. At about 45 000 lines
    /// an hour they push the rest of the journal out in a few hours, and a
    /// person reading the journal reads the ones that carry a meaning.
    private static func keepsInTheJournal(_ message: String) -> Bool {
        if message.contains("refused by the host") { return true }
        if message.hasPrefix("op#") { return false }
        if message.hasPrefix("idle: ") { return false }
        if message.hasPrefix("waiting for ") { return false }
        return true
    }
}
