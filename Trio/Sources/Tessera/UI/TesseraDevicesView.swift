import SwiftUI
import Swinject
import TesseraKit

struct TesseraDevicesView: View {
    let resolver: Resolver

    @State private var model: DeviceSettingsModel?
    @State private var offered: [DeviceDescriptor] = []
    @State private var setup: DeviceSetupModel?
    @State private var hasNoSetup = false
    @State private var artwork: [String: DeviceArtwork] = [:]

    var body: some View {
        Group {
            if let model {
                DeviceSettingsPageView(model: model)
            } else {
                List {
                    Section {
                        ForEach(offered, id: \.identifier) { descriptor in
                            Button {
                                Task { await startSetup(descriptor) }
                            } label: {
                                HStack(spacing: 12) {
                                    if let artwork = artwork[descriptor.identifier] {
                                        DeviceArtworkView(artwork: artwork, height: 44)
                                    }
                                    Text(descriptor.displayName)
                                }
                            }
                        }
                    } header: {
                        Text("Add a device", comment: "Header above the devices this build can set up")
                    } footer: {
                        if offered.isEmpty {
                            Text("No device runs on Tessera yet.")
                        } else if hasNoSetup {
                            Text(
                                "This build has no setup for this device.",
                                comment: "Shown when a device in the list declares no setup steps"
                            )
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
        for descriptor in offered where artwork[descriptor.identifier] == nil {
            artwork[descriptor.identifier] = await service.artwork(for: descriptor.identifier)
        }
        guard model == nil, let device = await service.settings else { return }
        var attached: DeviceArtwork?
        if let identifier = await service.descriptor?.identifier {
            attached = await service.artwork(for: identifier)
        }
        model = DeviceSettingsModel(device: device, artwork: attached)
    }

    /// The driver is attached only when its own flow says the setup is done.
    ///
    /// A device with no first step has no setup in this build. The app says
    /// so and attaches nothing: a flow that is complete at the first step
    /// would attach a pump that nobody paired.
    private func startSetup(_ descriptor: DeviceDescriptor) async {
        guard let service,
              let driver = try? await service.makePumpForSetup(identifier: descriptor.identifier),
              let device = driver as? any DeviceSetup,
              let model = await DeviceSetupModel.forDevice(device, onComplete: {
                  await service.attach(driver)
                  // The loop reads its path once. Without this it finds the
                  // new pump only on the next tick, command or launch.
                  await resolver.resolve(APSManager.self)?.refreshPumpPath()
                  setup = nil
                  await load()
              })
        else {
            hasNoSetup = true
            return
        }
        hasNoSetup = false
        setup = model
    }
}
