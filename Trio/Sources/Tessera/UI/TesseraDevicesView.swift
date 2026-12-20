import SwiftUI
import Swinject
import TesseraKit

struct TesseraDevicesView: View {
    let resolver: Resolver

    @State private var model: DeviceSettingsModel?
    @State private var offered: [DeviceDescriptor] = []
    @State private var setup: DeviceSetupModel?

    var body: some View {
        Group {
            if let model {
                DeviceSettingsPageView(model: model)
            } else {
                List {
                    Section {
                        ForEach(offered, id: \.identifier) { descriptor in
                            Button(descriptor.displayName) {
                                Task { await startSetup(descriptor) }
                            }
                        }
                    } header: {
                        Text("Add a device", comment: "Header above the devices this build can set up")
                    } footer: {
                        if offered.isEmpty {
                            Text("No device runs on Tessera yet.")
                        }
                    }
                }
                .navigationTitle("Tessera")
            }
        }
        .task { await load() }
        .sheet(isPresented: Binding(get: { setup != nil }, set: { if !$0 { setup = nil } })) {
            if let setup {
                NavigationStack { DeviceSetupFlowView(model: setup) }
            }
        }
    }

    private var service: TesseraPumpService? {
        resolver.resolve(TesseraPumpService.self)
    }

    private func load() async {
        guard let service else { return }
        offered = service.offeredPumps
        guard model == nil, let device = await service.settings else { return }
        model = DeviceSettingsModel(device: device)
    }

    /// The driver is attached only when its own flow says the setup is done.
    private func startSetup(_ descriptor: DeviceDescriptor) async {
        guard let service,
              let driver = try? await service.makePumpForSetup(identifier: descriptor.identifier),
              let device = driver as? any DeviceSetup
        else { return }
        setup = DeviceSetupModel(device: device) {
            await service.attach(driver)
            setup = nil
            await load()
        }
    }
}
