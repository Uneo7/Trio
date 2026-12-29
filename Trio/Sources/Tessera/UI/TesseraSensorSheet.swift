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
    /// True once a setup took the radio from the sensor the app reads. A
    /// setup that ends with nothing attached gives it back.
    @State private var didReleaseSensor = false
    @State private var didAttach = false
    /// What the driver that ran the setup holds about the sensor it paired.
    /// The app attaches with it, or it attaches a driver that knows nothing.
    @State private var pairedState = PairedState()
    /// Follows the setup driver's events. It holds that driver, so it ends
    /// as soon as the setup does.
    @State private var setupWatch = SetupWatch()

    /// Holds the task that follows the setup, so the view can end it.
    final class SetupWatch: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        func follow(_ task: Task<Void, Never>) {
            let old = lock.withLock {
                let previous = self.task
                self.task = task
                return previous
            }
            old?.cancel()
        }

        /// A setup driver left running keeps a Bluetooth central of its own,
        /// and two centrals that restore under one identifier see nothing.
        func release() {
            let task = lock.withLock {
                let running = self.task
                self.task = nil
                return running
            }
            task?.cancel()
        }
    }

    /// A box the setup's event task writes and the completion reads.
    final class PairedState: @unchecked Sendable {
        private let lock = NSLock()
        private var blob: Data?
        var value: Data? {
            get { lock.withLock { blob } }
            set { lock.withLock { blob = newValue } }
        }
    }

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
                        onKeep: { Task { await close() } },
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
                    Button(String(localized: "Done", comment: "Closes the sensor setup")) {
                        Task { await close() }
                    }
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
        let attached = await attachedSensor()
        // What Trio reads now comes before what it could read next.
        if let running = Self.running(attached) {
            phase = .running(serial: running.0, startedAt: running.1, endsAt: running.2)
            return
        }
        // A sensor that ended gives no more readings, and the legacy stacks
        // hold nothing newer. The person opened this to wear another one.
        if attached?.hasEnded(at: Date()) == true {
            await startSetup()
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

    /// What the sensor Trio reads says about itself, or nil when Trio reads
    /// none.
    private func attachedSensor() async -> SensorInfo? {
        guard let service = resolver.resolve(TesseraSensorService.self),
              let driver = await service.settings as? TesseraCgmDriver
        else { return nil }
        return await driver.sensor()
    }

    /// The sensor Trio reads now, when it still runs and names itself. A
    /// sensor that ended is not one to keep, whatever phase it last
    /// reported: offering to keep it offers nothing.
    static func running(_ info: SensorInfo?, at now: Date = Date()) -> (String, Date, Date)? {
        guard let info,
              !info.hasEnded(at: now),
              let serial = info.serial,
              let startedAt = info.activatedAt,
              let endsAt = info.expiresAt
        else { return nil }
        return (serial, startedAt, endsAt)
    }

    private func startSetup() async {
        phase = .loading
        // The sensor the app reads holds the radio and writes the same
        // stored state this setup will. Two drivers on one sensor answer
        // each other and neither pairing lands.
        await resolver.resolve(TesseraSensorService.self)?.releaseForSetup()
        didReleaseSensor = true
        let paired = pairedState
        guard let driver = try? await TesseraDeviceRegistry.makeSensor(identifier: identifier, state: nil),
              let device = driver as? any DeviceSetup,
              let model = await DeviceSetupModel.forDevice(
                  device,
                  // The pairing lives in what the driver holds: its session,
                  // its namespace, the sensor it joined. Attaching with
                  // nothing throws the pairing away the moment it lands.
                  onComplete: { await attach(state: paired.value) }
              )
        else {
            warning(.cgm, "tessera sensor: \(identifier) has no setup in this build")
            phase = .noSetup
            return
        }
        debug(.cgm, "tessera sensor: the setup of \(identifier) starts")
        // A driver running a setup reaches no ingestor, so the lines it
        // writes about each step would be lost. A pairing that goes wrong
        // is diagnosed from them.
        followSetup(driver, into: paired)
        phase = .setup(model)
    }

    /// Follows the driver that runs the setup: its journal, and the state
    /// it writes as the pairing advances.
    ///
    /// Nothing else consumes this driver's events. Without this, the lines
    /// it writes are lost and the pairing it just made is never kept.
    private func followSetup(_ driver: any CGMDriver, into paired: PairedState) {
        // The screen writes to the same journal, so one pull shows which
        // side of the pairing stopped.
        DeviceSetupJournal.send(to: { TesseraPumpService.log($0) })
        setupWatch.follow(Task {
            for await event in await driver.events() {
                if Task.isCancelled { return }
                switch event {
                case let .log(entry):
                    TesseraPumpService.log(entry)
                case let .stateChanged(blob):
                    paired.value = blob
                default:
                    break
                }
            }
        })
    }

    /// `state` is what the sensor is adopted with. A sensor the person sets
    /// up from new has none yet: the driver gives its state when it runs.
    /// The person leaves. A setup that attached nothing gives the sensor
    /// the app read before back, so closing this screen loses no sensor.
    private func close() async {
        debug(.cgm, "tessera sensor: the sheet closes, attached: \(didAttach)")
        setupWatch.release()
        DeviceSetupJournal.send(to: nil)
        if didReleaseSensor, !didAttach {
            await resolver.resolve(TesseraSensorService.self)?.restore()
        }
        onClose()
    }

    private func attach(state: Data?) async {
        info(.cgm, "tessera sensor: the setup finished, the app takes the sensor with \(state?.count ?? 0) byte(s)")
        didAttach = true
        if state == nil {
            warning(.cgm, "tessera sensor: the setup gave no state, the sensor is attached knowing nothing")
        }
        // The setup driver has given everything it holds. It keeps a
        // Bluetooth central of its own, and the one the app is about to
        // build restores under the same identifier: two of those see no
        // device at all.
        setupWatch.release()
        phase = .loading
        let store = resolver.resolve(TesseraDeviceStateStore.self) ?? TesseraDeviceStateStore()
        await store.save(state, forDevice: identifier, kind: .cgm)
        await resolver.resolve(TesseraSensorService.self)?.attach(identifier: identifier, state: state)
        info(.cgm, "tessera sensor: \(identifier) is attached")
        onAttached(identifier)
    }
}
