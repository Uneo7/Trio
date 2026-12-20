import Foundation
import TesseraKit
import Testing
import UIKit

@testable import Trio

@Suite("Device artwork") struct DeviceArtworkTests {
    /// One red pixel.
    private var png: Data {
        // Scale 1, or the renderer follows the screen and a one-point image
        // comes back three points wide.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return image.pngData() ?? Data()
    }

    private var pdf: Data {
        let box = CGRect(x: 0, y: 0, width: 40, height: 20)
        return UIGraphicsPDFRenderer(bounds: box).pdfData { context in
            context.beginPage()
            UIColor.blue.setFill()
            context.cgContext.fill(box)
        }
    }

    @Test("A PNG becomes an image") func pngImage() throws {
        let artwork = try DeviceArtwork(format: .png, data: png)
        let image = try #require(UIImage(artwork: artwork, height: 90))
        #expect(image.size == CGSize(width: 1, height: 1))
    }

    @Test("A PDF is drawn at the height the view asks for, and keeps its shape") func pdfImage() throws {
        let artwork = DeviceArtwork(format: .pdf, data: pdf)
        let image = try #require(UIImage(artwork: artwork, height: 30))
        #expect(image.size.height == 30)
        #expect(image.size.width == 60)
    }

    @Test("Bytes that are not an image give no image") func rubbish() {
        #expect(UIImage(artwork: DeviceArtwork(format: .png, data: Data([1, 2, 3])), height: 90) == nil)
        #expect(UIImage(artwork: DeviceArtwork(format: .pdf, data: Data([1, 2, 3])), height: 90) == nil)
    }

    @Test("The service answers with the picture the registry holds") func serviceArtwork() async throws {
        let driver = FakeTesseraPumpDriver()
        var registry = DeviceRegistry()
        let bytes = try png
        registry.register(
            pump: driver.descriptor,
            artwork: { DeviceArtwork(format: .png, data: bytes) }
        ) { _ in driver }
        let stack = try await CoreDataStack.createForTests()
        let suiteName = "tessera.artwork.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let service = TesseraPumpService(
            registry: registry,
            eventStore: TesseraPumpEventStore(makeContext: { stack.newTaskContext() }),
            deviceState: TesseraDeviceStateStore(defaults: defaults),
            loop: FakeTesseraLoop(),
            alerts: FakeTesseraAlerts()
        )

        #expect(await service.artwork(for: driver.descriptor.identifier)?.format == .png)
        #expect(await service.artwork(for: "no.such.device") == nil)
        defaults.removePersistentDomain(forName: suiteName)
    }
}
