import SwiftUI
import Swinject
import TesseraKit
import TesseraUI

/// The page of the attached Tessera pump. Shown where a LoopKit pump would
/// open its own settings, so a tap from the home header or the pump menu
/// lands on the device rather than on an empty sheet.
struct TesseraPumpSheet: View {
    let resolver: Resolver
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
        .task { await load() }
    }

    private func load() async {
        defer { loaded = true }
        guard let service = resolver.resolve(TesseraPumpService.self),
              let device = await service.settings else { return }
        var artwork: DeviceArtwork?
        if let identifier = await service.descriptor?.identifier {
            artwork = await service.artwork(for: identifier)
        }
        model = DeviceSettingsModel(device: device, artwork: artwork)
    }
}
