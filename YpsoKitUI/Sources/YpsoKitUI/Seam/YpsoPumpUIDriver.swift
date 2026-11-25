import Foundation
import PumpHostKit

// The seam between these screens and whatever drives a real pump.
//
// Everything in this package talks to the pump through this one protocol, and
// nothing in this package conforms to it against real hardware. The app
// adapter — `TrioPumpAdapter`, which owns the LoopKit `PumpManager` — is the
// conformer that ships; `PreviewYpsoPump` is the conformer that makes the
// previews and the tests run.
//
// It is written as *what a screen needs*, not as a cut-down pump manager. A
// method is here because a view calls it, and the return types are the
// host's own — `ImportedSession`, `BondingState`, `PumpStatus` — so nothing
// is re-modelled on the way through and nothing can be embellished.

/// One advertisement a linked driver claimed, ready to be listed.
///
/// The decision that this *is* a pump was made by `matchAdvertisement` over
/// the driver's own `BleMatch`. A view never filters by hand: it lists what
/// the driver handed it.
public struct DiscoveredPump: Sendable, Identifiable, Hashable {
    public let advertisement: Advertisement
    /// Which driver claimed it, and as which variant.
    public let match: DriverMatch

    public init(advertisement: Advertisement, match: DriverMatch) {
        self.advertisement = advertisement
        self.match = match
    }

    /// Stable across re-advertisements of the same peripheral, which is what
    /// keeps a list from reshuffling while the user is reading it.
    public var id: String { advertisement.address.map { String(format: "%02X", $0) }.joined() }

    /// What the pump calls itself, or nil when it advertised no name.
    public var advertisedName: String? {
        guard let name = advertisement.name, !name.isEmpty else { return nil }
        return name
    }

    /// The variant the driver matched — "mylife YpsoPump", and so on.
    public var variantName: String { match.variant.name }
}

/// Where a candidate pairing came from. The import path differs, and so does
/// what the user has to be told afterwards.
public enum SessionImportSource: Sendable, Hashable {
    /// A `trio://pump-session` URL the operating system handed over.
    case link(URL)
    /// A file the user picked.
    case file(URL)
}

/// Everything the settings screen renders, in one value.
///
/// A snapshot rather than a set of observable properties: the host is an
/// actor, the screen is on the main actor, and a single `Sendable` value
/// crossing that line once is easier to reason about than six.
public struct YpsoPumpSnapshot: Sendable, Equatable {
    /// Where the engine has settled. `.unpaired` is the screen's cue to say
    /// so plainly rather than to show empty rows.
    public let engineState: EngineState
    /// The last status the pump reported, or nil when it has reported none.
    public let status: PumpStatus?
    /// When the host last got an answer out of the pump.
    public let lastCommunication: Date?
    /// The serial of the imported pairing, when there is one.
    public let serial: UInt32?

    public init(
        engineState: EngineState,
        status: PumpStatus? = nil,
        lastCommunication: Date? = nil,
        serial: UInt32? = nil
    ) {
        self.engineState = engineState
        self.status = status
        self.lastCommunication = lastCommunication
        self.serial = serial
    }

    public var isPaired: Bool { engineState == .paired }
}

/// What these screens need from the thing that owns the pump.
///
/// `Sendable` and `AnyObject`: the conformer is an actor-backed object the
/// view models hold weakly-ish across awaits, and Swift 6 will not let a view
/// model touch it otherwise.
public protocol YpsoPumpUIDriver: AnyObject, Sendable {
    // MARK: Driver

    /// What the linked driver declares about itself, or nil when this build
    /// has no Ypso driver linked. A screen shows the second case as "this
    /// build cannot talk to this pump" rather than as an empty list.
    var driverInfo: DriverInfo? { get }

    // MARK: A link the app is already holding

    /// A pairing or key link the app took from the operating system before
    /// this flow was on screen, handed over once.
    ///
    /// `onOpenURL` fires only for a view that is already showing, so a link
    /// that opened the app arrives with nothing to receive it. The app holds
    /// it — unrendered, unlogged, unpersisted — and this is how the flow asks
    /// for it as it opens. Nothing about the URL is examined on the way
    /// through: it goes to the same import it would have reached from
    /// `onOpenURL`, and is burned there by the one `OneShotLinks` every path
    /// shares.
    ///
    /// Claiming is destructive, which is what keeps one link one link: a
    /// second call answers nil, and a conformer that has none answers nil
    /// from the start.
    func claimWaitingLink() async -> URL?

    // MARK: Scan and select

    /// Advertisements the driver claims, as they arrive. Tearing the stream
    /// down stops the scan.
    func discoveredPumps() -> AsyncStream<DiscoveredPump>

    /// Stop scanning now, without waiting for the stream to be torn down.
    func stopDiscovery() async

    /// Remember this pump as the one being set up. Throwing is how a
    /// conformer refuses — a driver that is not linked, a radio that is off.
    func select(_ pump: DiscoveredPump) async throws

    /// Record the pump a transfer names, without a scan: the bundle carries
    /// its address and serial.
    func adopt(address: Data, serial: String) async throws

    // MARK: Bonding

    /// Where bonding stands right now, for a screen that has just appeared.
    var bondingState: BondingState { get async }

    /// Bonding as it changes. iOS draws the passkey dialog itself; this
    /// stream is the only thing an app gets to see of it.
    func bondingStates() -> AsyncStream<BondingState>

    /// Touch something the pump protects, so that iOS starts pairing.
    ///
    /// There is no `pair` on `CBCentralManager`: bonding begins when an
    /// operation hits an attribute that demands encryption. This is the
    /// conformer's way of provoking that, and it returns as soon as the
    /// attempt is under way — the outcome arrives on `bondingStates()`.
    func beginBonding() async

    // MARK: Importing a pairing

    /// Validate, store and confirm a pairing produced elsewhere.
    ///
    /// - Throws: `SessionImportError`, whose `description` is the *whole* of
    ///   what a screen may show. Those descriptions are deliberately uniform;
    ///   see `RefusalText`.
    func importSession(from source: SessionImportSource) async throws -> ImportedSession

    // MARK: Importing a server key

    /// Read a `pendora://session` link and report the pump it is for, filing
    /// nothing and spending nothing. The drawer names the pump with this
    /// before the person confirms.
    func inspectServerKeyLink(_ link: URL) async throws -> ImportedServerKey

    /// Open a `pendora://session` link and file the server key it carries, for
    /// the pump the bundle itself names. The link is spent here.
    func importServerKey(from link: URL) async throws -> ImportedServerKey

    /// What is known to protect host-held private keys on this device.
    /// Reported by the keystore; never requested, never upgraded in the
    /// telling.
    var keyProtection: HostKeyProtection { get async }

    // MARK: Pairing

    /// What stands between this pump and a pairing attempt, read now.
    ///
    /// Asking costs nothing and sends nothing. In particular it must not
    /// *create* a server key in the course of looking for one — see
    /// `ServerKeyPresence.cannotTell`.
    func pairingReadiness() async -> YpsoPairingReadiness

    /// Pair this pump: agree a new key with it under the filed server key and
    /// store the session that comes out.
    ///
    /// One shot. The conformer checks `pairingReadiness()` first and answers
    /// `.notAttempted` without sending anything when something is missing.
    /// It never retries, and `.unresolved` is never turned into another
    /// attempt — see `YpsoPairingResult`.
    func pairPump() async -> YpsoPairingResult

    /// Where the last failed pairing stopped. Redacted by construction:
    /// UUIDs and byte counts, never payloads. Empty when nothing failed.
    func lastPairingTrace() async -> [String]

    /// How often the pump's status is re-read, and the choices offered.
    ///
    /// The driver polls rather than subscribing, so this is what decides how
    /// quickly a suspension, a cartridge change or a bolus started on the
    /// pump becomes visible — and what it costs in battery.
    var statusRefreshInterval: TimeInterval { get async }
    func setStatusRefreshInterval(_ seconds: TimeInterval) async
    var statusRefreshChoices: [TimeInterval] { get }

    // MARK: Settings

    /// Everything the settings screen shows, now.
    func snapshot() async -> YpsoPumpSnapshot

    /// The same, as it changes.
    func snapshotUpdates() -> AsyncStream<YpsoPumpSnapshot>

    /// Forget the pairing: erase the session slot and come back unpaired.
    func unpair() async throws
}

public extension YpsoPumpUIDriver {
    /// Nothing waiting. A conformer that is not wired to an app's link
    /// intake has no link to hand over, and says so rather than being made
    /// to implement a method it has no answer for.
    func claimWaitingLink() async -> URL? { nil }
}
