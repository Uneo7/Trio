import SwiftUI
import Swinject
import TesseraKit
import TesseraUI

/// Sets up a sensor that a Tessera driver reads.
///
/// The person sees the handover first, when this phone holds a sensor that
/// still runs. Each other step comes from the driver, and this screen draws
/// what the driver states.
struct TesseraSensorSheet: View {
    let resolver: Resolver
    /// The driver in the Tessera registry, as the catalog row names it.
    let identifier: String
    let displayName: String
    /// Hands the attached sensor to the app, which switches the source then.
    var onAttached: (String) -> Void
    var onClose: () -> Void

    private enum Phase {
        case loading
        case handover(AnyView)
        case setup(DeviceSetupModel)
        case noSetup
    }

    @State private var phase: Phase = .loading

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView()
                case let .handover(screen):
                    screen
                case let .setup(model):
                    DeviceSetupFlowView(model: model, inbox: TesseraLinkInbox.shared)
                        .tesseraChrome()
                case .noSetup:
                    Text("This build has no setup for this sensor.", comment: "Shown when a driver states no step")
                        .padding()
                }
            }
            .navigationTitle(displayName)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Closes the sensor setup"), action: onClose)
                }
            }
        }
        .task { await start() }
    }

    /// The handover reads what the previous stack stored. It runs before any
    /// other step, and before the app switches the source: the switch erases
    /// that store.
    private func start() async {
        guard case .loading = phase else { return }
        let screen = LegacyHandover.screen(
            driverIdentifier: identifier,
            onAdopt: { state in Task { await attach(state: state) } },
            onNewSensor: { Task { await startSetup() } }
        )
        guard let screen else {
            await startSetup()
            return
        }
        phase = .handover(screen)
    }

    private func startSetup() async {
        phase = .loading
        guard let driver = try? await TesseraDeviceRegistry.makeSensor(identifier: identifier, state: nil),
              let device = driver as? any DeviceSetup,
              let model = await DeviceSetupModel.forDevice(device, onComplete: { await attach(state: nil) })
        else {
            warning(.cgm, "tessera sensor: \(identifier) has no setup in this build")
            phase = .noSetup
            return
        }
        debug(.cgm, "tessera sensor: the setup of \(identifier) starts")
        phase = .setup(model)
    }

    /// `state` is what the sensor is adopted with. A sensor the person sets
    /// up from new has none yet: the driver gives its state when it runs.
    private func attach(state: Data?) async {
        let store = resolver.resolve(TesseraDeviceStateStore.self) ?? TesseraDeviceStateStore()
        await store.save(state, forDevice: identifier, kind: .cgm)
        info(.cgm, "tessera sensor: \(identifier) is attached")
        onAttached(identifier)
    }
}
