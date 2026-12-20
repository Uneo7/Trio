import Foundation
import PumpHostKit
import Testing
import TesseraKit
import YpsoTessera

@testable import Trio

@Suite("Tessera registry") struct TesseraRegistryTests {
    @Test("One call registers the pump of this build, with its picture")
    func oneCall() async throws {
        var registry = DeviceRegistry()
        TesseraDeviceRegistry.register(into: &registry)

        let descriptor = try #require(registry.pumpDescriptors.first)
        #expect(await registry.artwork(for: descriptor.identifier)?.format == .png)
    }

    @Test("The app keeps its own link scheme and leaves the kit schemes alone")
    func schemeIsNotAKitScheme() {
        let inputs = TesseraDeviceRegistry.hostInputs()

        #expect(!PumpKits.linkSchemes.contains(inputs.sessionLinkScheme))
        #expect(!inputs.sessionLinkScheme.isEmpty)
    }
}
