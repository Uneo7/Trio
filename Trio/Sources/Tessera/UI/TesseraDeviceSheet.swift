import SwiftUI
import Swinject
import TesseraKit
import TesseraUI

/// The page of an attached Tessera device. Shown where a LoopKit manager
/// would open its own settings, so a tap from the home header or from a
/// device menu lands on the device rather than on an empty sheet.
///
/// The pump and the sensor draw the same page. Only the service that holds
/// the device differs, and it comes in as the loader.
struct TesseraDeviceSheet: View {
    let resolver: Resolver
    /// The attached device, as the service that owns it states it.
    let load: () async -> DeviceSettingsModel?
    var onDone: () -> Void = {}

    @State private var model: DeviceSettingsModel?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    DeviceSettingsPageView(model: model, onClose: onDone)
                        .tesseraChrome()
                } else if loaded {
                    TesseraDevicesView(resolver: resolver)
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Closes the device page"), action: onDone)
                }
            }
        }
        .task {
            model = await load()
            loaded = true
        }
    }
}

extension TesseraDeviceSheet {
    static func pump(resolver: Resolver, onDone: @escaping () -> Void) -> TesseraDeviceSheet {
        TesseraDeviceSheet(resolver: resolver, load: {
            guard let service = resolver.resolve(TesseraPumpService.self),
                  let device = await service.settings else { return nil }
            return await model(device: device, identifier: service.descriptor?.identifier, artwork: service.artwork)
        }, onDone: onDone)
    }

    static func sensor(resolver: Resolver, onDone: @escaping () -> Void) -> TesseraDeviceSheet {
        TesseraDeviceSheet(resolver: resolver, load: {
            guard let service = resolver.resolve(TesseraSensorService.self),
                  let device = await service.settings else { return nil }
            return await model(device: device, identifier: service.descriptor?.identifier, artwork: service.artwork)
        }, onDone: onDone)
    }

    private static func model(
        device: any DeviceSettings,
        identifier: String?,
        artwork: (String) async -> DeviceArtwork?
    ) async -> DeviceSettingsModel {
        var picture: DeviceArtwork?
        if let identifier { picture = await artwork(identifier) }
        return DeviceSettingsModel(device: device, artwork: picture)
    }
}
