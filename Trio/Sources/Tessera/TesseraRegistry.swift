import Foundation
import TesseraKit

enum TesseraDeviceRegistry {
    static func make() -> DeviceRegistry {
        var registry = DeviceRegistry()
        register(into: &registry)
        return registry
    }

    /// A driver package registers itself here. It is empty until this build links a driver.
    private static func register(into _: inout DeviceRegistry) {}
}
