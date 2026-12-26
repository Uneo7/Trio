import SwiftUI
import Swinject
import TesseraKit
import TesseraTrio
import TesseraUI

/// One row for every device, whether it runs or can be added.
private struct DeviceRow: View {
    let name: String
    let artwork: DeviceArtwork?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let artwork {
                    DeviceArtworkView(artwork: artwork, height: 44)
                }
            }
            .frame(width: 44, height: 44)
            Text(name)
            Spacer()
        }
    }
}

struct TesseraDevicesView: View {
    let resolver: Resolver

    /// This list sits inside the settings, which are a modal over the home
    /// screen. Work that reports on the home screen has to clear both.
    private func closeSettings() {
        resolver.resolve(Router.self)?.mainModalScreen.send(nil)
    }

    @State private var model: DeviceSettingsModel?
    @State private var offered: [DeviceDescriptor] = []
    @State private var setup: DeviceSetupModel?
    @State private var hasNoSetup = false
    @State private var artwork: [String: DeviceArtwork] = [:]
    @State private var attachedIdentifier: String?
    /// The sensors this build can set up, minus the one that already reads
    /// the glucose.
    @State private var offeredSensors: [DeviceDescriptor] = []
    @State private var sensorSetup: DeviceDescriptor?
    /// The settings that belong to Tessera and to no device, so a person
    /// with two pumps answers once.
    @State private var tessera = DeviceSettingsModel(device: TesseraAppSettings())

    var body: some View {
        List {
            if let model {
                Section {
                    NavigationLink {
                        DeviceSettingsPageView(model: model, onClose: closeSettings)
                            .tesseraChrome()
                    } label: {
                        DeviceRow(name: model.page.title ?? attachedName, artwork: model.artwork)
                    }
                    .listRowBackground(Color.chart)
                } header: {
                    Text("Active devices", comment: "Header above the devices that are set up and running")
                }
            }
            DevicePageSections(model: tessera)
            Section {
                ForEach(offered, id: \.identifier) { descriptor in
                    Button {
                        Task { await startSetup(descriptor) }
                    } label: {
                        DeviceRow(name: descriptor.displayName, artwork: artwork[descriptor.identifier])
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.chart)
                }
                ForEach(offeredSensors, id: \.identifier) { descriptor in
                    Button {
                        sensorSetup = descriptor
                    } label: {
                        DeviceRow(name: descriptor.displayName, artwork: artwork[descriptor.identifier])
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.chart)
                }
            } header: {
                Text("Add a device", comment: "Header above the devices this build can set up")
            } footer: {
                if offered.isEmpty, offeredSensors.isEmpty {
                    Text("No device runs on Tessera yet.")
                } else if hasNoSetup {
                    Text(
                        "This build has no setup for this device.",
                        comment: "Shown when a device in the list declares no setup steps"
                    )
                }
            }
        }
        .tesseraChrome()
        .devicePageAlerts(tessera)
        .navigationTitle("Tessera")
        .task {
            await load()
            await tessera.load()
        }
        .sheet(isPresented: Binding(get: { setup != nil }, set: { if !$0 { setup = nil } })) {
            if let setup {
                NavigationStack {
                    DeviceSetupFlowView(model: setup, inbox: TesseraLinkInbox.shared)
                        .tesseraChrome()
                }
            }
        }
        .sheet(isPresented: Binding(get: { sensorSetup != nil }, set: { if !$0 { sensorSetup = nil } })) {
            if let descriptor = sensorSetup {
                TesseraSensorSheet(
                    resolver: resolver,
                    identifier: descriptor.identifier,
                    displayName: descriptor.displayName,
                    onAttached: { id in
                        CGMSettings.StateModel.shared.sensorAttached(id: id)
                        sensorSetup = nil
                        Task { await load() }
                    },
                    onClose: { sensorSetup = nil }
                )
            }
        }
    }

    /// The list of devices a build offers grows with every driver, so it
    /// is searchable. A device that already runs is not offered again.

    private var attachedName: String {
        offered.first { $0.identifier == attachedIdentifier }?.displayName ?? ""
    }

    private var service: TesseraPumpService? {
        resolver.resolve(TesseraPumpService.self)
    }

    private var settings: TrioSettings? {
        resolver.resolve(SettingsManager.self)?.settings
    }

    private func load() async {
        offeredSensors = TesseraDeviceRegistry.sensorDescriptors.filter {
            $0.identifier != settings?.cgmPluginIdentifier
        }
        for descriptor in offeredSensors where artwork[descriptor.identifier] == nil {
            artwork[descriptor.identifier] = await TesseraDeviceRegistry.artwork(for: descriptor.identifier)
        }
        guard let service else { return }
        offered = service.offeredPumps
        for descriptor in offered where artwork[descriptor.identifier] == nil {
            artwork[descriptor.identifier] = await service.artwork(for: descriptor.identifier)
        }
        guard model == nil, let device = await service.settings else { return }
        var attached: DeviceArtwork?
        attachedIdentifier = await service.descriptor?.identifier
        if let identifier = attachedIdentifier {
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
