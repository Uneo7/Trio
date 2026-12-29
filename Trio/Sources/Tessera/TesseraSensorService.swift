import Foundation
import PumpHostKit
import TesseraKit
import TesseraTrio

/// Owns the attached sensor: its driver, the task that reads its events, and
/// what the app shows about it. Nothing here knows a sensor family.
actor TesseraSensorService {
    /// What the app needs of an attached sensor without reaching the actor.
    struct Attachment: Sendable {
        var identifier: String
        var displayName: String
        var sampleInterval: TimeInterval
        var providesHeartbeat: Bool
    }

    private let registry: DeviceRegistry
    private let deviceState: any DeviceStateStoring
    private let store: any GlucoseStoring
    private let loop: any LoopTriggering
    private let alerts: any DeviceAlertPresenting
    private let onAttachmentChange: @Sendable(Attachment?) -> Void
    private let onSensorChange: @Sendable(SensorInfo?) -> Void

    private var driver: (any CGMDriver)?
    private var ingestor: GlucoseIngestor?

    init(
        registry: DeviceRegistry = TesseraDeviceRegistry.make(),
        deviceState: any DeviceStateStoring,
        store: any GlucoseStoring,
        loop: any LoopTriggering,
        alerts: any DeviceAlertPresenting,
        onAttachmentChange: @escaping @Sendable(Attachment?) -> Void = { _ in },
        onSensorChange: @escaping @Sendable(SensorInfo?) -> Void = { _ in }
    ) {
        self.registry = registry
        self.deviceState = deviceState
        self.store = store
        self.loop = loop
        self.alerts = alerts
        self.onAttachmentChange = onAttachmentChange
        self.onSensorChange = onSensorChange
    }

    /// The sensors this build can set up.
    nonisolated var offeredSensors: [DeviceDescriptor] { registry.cgmDescriptors }

    nonisolated func artwork(for identifier: String) async -> DeviceArtwork? {
        await registry.artwork(for: identifier)
    }

    var settings: (any DeviceSettings)? { driver }

    var descriptor: DeviceDescriptor? { driver?.descriptor }

    var isAttached: Bool { driver != nil }

    /// Builds the driver the app stored and starts reading it. Does nothing
    /// when a sensor already runs, or when the app stored none.
    @discardableResult func restore() async -> DeviceDescriptor? {
        guard driver == nil else { return driver?.descriptor }
        guard let stored = await deviceState.load(kind: .cgm) else { return nil }
        guard let made = try? await registry.makeCGM(
            identifier: stored.identifier,
            state: stored.state
        ) else {
            warning(.cgm, "tessera sensor: no driver in this build answers to \(stored.identifier)")
            return nil
        }
        await start(made)
        return made.descriptor
    }

    /// Takes a driver a setup just built. The caller stored its state first.
    func attach(identifier: String, state: Data?) async {
        await stop()
        guard let made = try? await registry.makeCGM(identifier: identifier, state: state) else {
            warning(.cgm, "tessera sensor: \(identifier) could not be built after its setup")
            return
        }
        await start(made)
    }

    func refresh() async {
        await ingestor?.refresh()
    }

    /// Stops reading the attached sensor and leaves what the app stored
    /// about it in place.
    ///
    /// A setup needs the radio to itself. A driver left running answers the
    /// sensor it knows while another one pairs, and the two write the same
    /// stored state. `restore` brings this one back when the setup ends
    /// with nothing attached.
    func releaseForSetup() async {
        guard driver != nil else { return }
        info(.cgm, "tessera sensor: the sensor stops so a setup has the radio")
        await stop()
    }

    /// The app drops the sensor. The driver releases what it holds and the
    /// stored state goes.
    func detach() async {
        await driver?.delete()
        await stop()
        await deviceState.clear(kind: .cgm)
        info(.cgm, "tessera sensor: the sensor is dropped")
    }

    /// Drops what the setups that never reached a sensor left behind.
    ///
    /// Each one stores an identity under a namespace of its own, and they
    /// grow with every attempt. A namespace that holds a session or a
    /// sensor record is the only way back to a sensor paired under it, and
    /// is never dropped: that is how a sensor the app lost was recovered.
    private func forgetAbandonedIdentities(keeping namespace: String?) {
        #if canImport(Security)
            let dropped = KeychainStore.forgetAbandonedNamespaces(
                prefix: "cgm.",
                keeping: namespace.map { [$0] } ?? []
            )
            guard dropped > 0 else { return }
            info(.cgm, "tessera sensor: \(dropped) identity(ies) of a setup that reached no sensor are dropped")
        #endif
    }

    private func start(_ made: any CGMDriver) async {
        driver = made
        let ingestor = GlucoseIngestor(
            driver: made,
            store: store,
            pump: nil,
            loop: loop,
            alerts: alerts,
            deviceState: deviceState,
            diagnostics: { TesseraPumpService.log($0) },
            onSensorChange: onSensorChange
        )
        self.ingestor = ingestor
        // Before the stream opens: the host can push a reading the moment
        // it does, and a reading with nobody listening is a reading lost
        // for good, since the app's filter then skips its whole stretch.
        info(.cgm, "tessera sensor: the app is told a sensor is attached")
        onAttachmentChange(Attachment(
            identifier: made.descriptor.identifier,
            displayName: made.descriptor.displayName,
            sampleInterval: made.expectedSampleInterval,
            providesHeartbeat: made.providesHeartbeat
        ))
        let stored = await deviceState.load(kind: .cgm)?.state
        forgetAbandonedIdentities(keeping: TesseraCgmState(decoding: stored)?.storageNamespace)
        await ingestor.start()
        info(
            .cgm,
            "tessera sensor: \(made.descriptor.identifier) runs, pushes a heartbeat: \(made.providesHeartbeat), reads every \(Int(made.expectedSampleInterval)) s"
        )
        // The app is told before the first read. A read can take minutes, or
        // never finish, and until the app knows, nothing listens for what
        // the sensor sends.
        // The engine is paired, and it connects to nothing until it is asked.
        await ingestor.refresh()
    }

    private func stop() async {
        await ingestor?.stop()
        ingestor = nil
        driver = nil
        onSensorChange(nil)
        onAttachmentChange(nil)
    }
}
