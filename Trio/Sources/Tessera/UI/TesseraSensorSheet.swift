import SwiftUI
import Swinject
import TesseraKit
import TesseraTrio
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
        /// Trio already reads a sensor. A person who opens this screen sees
        /// which one before anything replaces it.
        case running(serial: String, startedAt: Date, endsAt: Date)
        case setup(DeviceSetupModel)
        case noSetup
    }

    @State private var phase: Phase = .loading
    @State private var artwork: DeviceArtwork?

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView()
                case let .handover(screen):
                    screen
                case let .running(serial, startedAt, endsAt):
                    SensorOfferView(
                        driverIdentifier: identifier,
                        serial: serial,
                        startedAt: startedAt,
                        endsAt: endsAt,
                        keepLabel: String(
                            localized: "Keep reading this sensor",
                            comment: "Leaves the running sensor in place"
                        ),
                        isWorking: false,
                        onKeep: onClose,
                        newLabel: String(
                            localized: "Replace it with a new sensor",
                            comment: "Starts the setup of another sensor"
                        ),
                        newIsDestructive: true,
                        onNew: { Task { await startSetup() } }
                    )
                case let .setup(model):
                    DeviceSetupFlowView(
                        model: model,
                        inbox: TesseraLinkInbox.shared,
                        artwork: artwork
                    )
                    .tesseraChrome()
                case .noSetup:
                    Text("This build has no setup for this sensor.", comment: "Shown when a driver states no step")
                        .padding()
                }
            }
            .navigationTitle(Text("Add a sensor", comment: "Title of the sensor setup sheet"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Closes the sensor setup"), action: onClose)
                }
            }
        }
        .task {
            artwork = await TesseraDeviceRegistry.artwork(for: identifier)
            await start()
        }
    }

    /// The handover reads what the previous stack stored. It runs before any
    /// other step, and before the app switches the source: the switch erases
    /// that store.
    private func start() async {
        guard case .loading = phase else { return }
        // What Trio reads now comes before what it could read next.
        if let running = await runningSensor() {
            phase = .running(serial: running.0, startedAt: running.1, endsAt: running.2)
            return
        }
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

    /// The sensor Trio reads now, when it reads one and knows enough about
    /// it to name it.
    private func runningSensor() async -> (String, Date, Date)? {
        guard let service = resolver.resolve(TesseraSensorService.self),
              let driver = await service.settings as? TesseraCgmDriver,
              let info = await driver.sensor(),
              let serial = info.serial,
              let startedAt = info.activatedAt,
              let endsAt = info.expiresAt
        else { return nil }
        return (serial, startedAt, endsAt)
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
        await resolver.resolve(TesseraSensorService.self)?.attach(identifier: identifier, state: state)
        info(.cgm, "tessera sensor: \(identifier) is attached")
        onAttached(identifier)
    }
}
