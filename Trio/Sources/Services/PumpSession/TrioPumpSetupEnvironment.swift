import AdapterTrio
import Foundation
// The generated model, by name: Trio has a `Config` of its own, and the one an
// engine takes is `OsaidBindings.Config`.
import OsaidBindings
import YpsoKit

/// The half of the pump driver's UI seam the app owns.
///
/// `TrioPumpAdapter` ships `LivePumpSetupEnvironment` but cannot build one:
/// it needs the app's `SessionTransferFormat` — a link parser belongs in the
/// driver, and the wire format is still being settled, so `PumpHostKit`
/// exposes the seam and Trio supplies `TrioSessionLinkFormat` — and the app's
/// single `OneShotLinks`, because a link burned on one path must not look
/// fresh on another. Until one is handed over the seam answers through
/// `UnconfiguredSetupEnvironment`, whose `driverInfo` is nil and whose scan
/// screen therefore says this build cannot talk to this pump.
///
/// This is the one place in the app that builds it.
enum TrioPumpSetupEnvironmentFactory {
    /// The restore identifier the adapter's own session transport uses. Named
    /// here only so that this transport does *not* claim it: two
    /// `CBCentralManager`s sharing a restoration identifier is a conflict
    /// CoreBluetooth does not resolve.
    private static let sessionRestoreIdentifier = "org.nightscout.TrioPumpAdapter"

    /// A live environment, or nil when this build has no driver linked — in
    /// which case the honest answer is the unconfigured seam the adapter
    /// already gives, not a half-built one.
    ///
    /// - Parameters:
    ///   - namespace: the manager's own `storageNamespace`. It is fixed before
    ///     the scan and pinned in `rawState`, so an import lands in the exact
    ///     keystore the engine reads it back from. Keying this on the pump's
    ///     serial instead would move it the moment the serial arrived, and the
    ///     imported session would become invisible.
    ///   - oneShotLinks: the app's single burn list. Not a new one.
    ///   - waitingLinks: how the setup screens ask for a link the app is
    ///     already holding — one that arrived before any of them existed, and
    ///     that `onOpenURL` therefore never reached. It hands the URL over
    ///     unexamined and exactly once; the import behind it is the same one,
    ///     burning on the same list.
    static func live(
        namespace: String,
        oneShotLinks: OneShotLinks,
        waitingLinks: (@Sendable() -> URL?)? = nil,
        basalProfile: (@Sendable() -> [HostBasalEntry])? = nil
    ) -> LivePumpSetupEnvironment? {
        guard let driverInfo = YpsoDriver.info, let links = TrioPumpManager.kitLinks else { return nil }

        // One keychain namespace per pump, and one key store object, so the
        // protection the screens report is the protection this store actually
        // got rather than a second store's guess at it.
        let keys = KeychainKeyStore(namespace: namespace)
        let crypto = CryptoKitCryptoProvider(keys: keys)

        // The adapter builds its own transport inside `makeDefaultSession` and
        // does not hand it out, so this is a second `CBCentralManager` for the
        // setup screens. It carries no restoration identifier: restoration is
        // the host loop's business, and claiming the same one twice is worse
        // than not restoring a scan.
        let transport = CoreBluetoothTransport()

        let services = HostServices(
            ble: transport,
            store: KeychainStore(namespace: namespace),
            crypto: crypto
        )
        // The confirmation step builds a fresh engine from this and checks it
        // comes up paired. Nothing this pump alone has is set here: the
        // import reads a blob, it does not deliver.
        let config = OsaidBindings.DriverConfig.ypso(OsaidBindings.YpsoConfig(
            shared: OsaidBindings.Config(utcOffsetSecs: Int32(TimeZone.current.secondsFromGMT())),
            tempBasal: .emulateAbsolute,
            bolusSpeedId: 0
        ))
        guard let sessionImport = try? YpsoDriver.sessionImport(services: services, config: config) else {
            return nil
        }

        return LivePumpSetupEnvironment(
            driverInfo: driverInfo,
            transport: transport,
            sessionImport: sessionImport,
            serverKeys: links.serverKeyIntake(namespace: namespace, once: oneShotLinks),
            format: TrioSessionLinkFormat(),
            protection: keys.protection,
            once: oneShotLinks,
            // The same provider the imports write through, so "is there
            // already a server key for this pump" is answered from the
            // keystore that would hold it rather than guessed.
            crypto: crypto,
            waitingLinks: waitingLinks,
            basalProfile: basalProfile
        )
    }
}
