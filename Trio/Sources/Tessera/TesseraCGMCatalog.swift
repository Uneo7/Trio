import Foundation
import TesseraKit

/// The sensor rows the CGM picker gets from Tessera.
///
/// One row for each CGM driver this build registers. The driver names no
/// model: the sensor states which model it is when the app reads it, so the
/// person chooses a driver and not a model.
enum TesseraCGMCatalog {
    static let entries: [CGMCatalogEntry] = TesseraDeviceRegistry.sensorDescriptors.map { descriptor in
        CGMCatalogEntry(
            .tessera(id: descriptor.identifier),
            // The driver serves more than one brand, thus no brand section.
            manufacturer: .otherSources,
            name: descriptor.displayName
        )
    }

    static func entry(id: String) -> CGMCatalogEntry? {
        entries.first { $0.id == id }
    }
}
