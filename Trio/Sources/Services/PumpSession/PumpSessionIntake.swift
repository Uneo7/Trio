import Combine
import Foundation
// The generated model, by name: Trio has a `Config` of its own, and the one an
// engine takes is `OsaidBindings.Config`.
import OsaidBindings
import AdapterTrio
import Swinject
import YpsoKit

/// Which kind of secret a link that is waiting carries.
///
/// This is the *only* thing about a waiting link that leaves this file. The
/// URL itself is held in memory, is never rendered, copied, logged or
/// persisted, and is dropped the moment it has been offered to the importer —
/// which burns it whether or not the import succeeded.
enum PumpLinkKind: Equatable {
    /// `trio://pump-session?v=1&d=…` — a pairing produced elsewhere.
    case session
    /// `pendora://session?d=…&k=…` — a server key, for pairing offline.
    case serverKey
}

/// What an import produced, for a screen to show.
enum PumpImportOutcome {
    case session(ImportedSession)
    case serverKey(ImportedServerKey)
}

/// The app's one door for pairings that arrive from outside it.
///
/// Both kinds of link share a single `OneShotLinks`, which is the whole point
/// of that type: a link is burned the first time it is seen, so the same URL
/// cannot be spent as a session and then again as a server key, and a copy
/// lifted out of a device log, the pasteboard or browser history cannot be
/// replayed.
protocol PumpSessionIntake: AnyObject, Sendable {
    /// The app's one burn list, shared with every other path a link can
    /// arrive on.
    ///
    /// Handed out so that the pump driver's own setup environment — which
    /// parses links itself, because a link parser belongs in the driver — is
    /// built with *this* instance and not one of its own. A link burned on
    /// one path must not look fresh on another, and one object is what makes
    /// that true.
    var oneShotLinks: OneShotLinks { get }

    /// What is waiting, if anything. Never the link.
    var waitingLink: CurrentValueSubject<PumpLinkKind?, Never> { get }

    /// Offer a URL the system handed the app. Returns whether it was one of
    /// ours — anything else is left for the rest of the app to route.
    @discardableResult func offer(_ url: URL) -> Bool

    /// Hand the waiting link to the screen that will spend it, and forget it
    /// here.
    ///
    /// This is how a link that arrived with no setup flow on screen reaches
    /// one: `onOpenURL` only fires for a view that is already showing, so the
    /// app holds the URL, opens the driver's own flow, and that flow asks for
    /// it through its setup environment — which is built with *this* object
    /// (see `TrioPumpSetupEnvironmentFactory`).
    ///
    /// It is not an import and it is not a second import path: the link is
    /// handed on unexamined, to the same intakes behind the same single
    /// `OneShotLinks`, which is where it is burned. Claiming is destructive,
    /// so one link is offered to one flow once; the URL is never rendered,
    /// logged or persisted on the way through.
    func claimWaitingLink() -> URL?

    /// Forget a waiting link without importing it. The link is burned all the
    /// same: it has been seen.
    func discardWaitingLink()

    /// Import whatever is waiting. A session link needs the pump the user
    /// picked; a Pendora link names its own pump, and that name wins.
    func importWaitingLink(pumpSerial: String) async throws -> PumpImportOutcome

    /// Import a pairing from a file the user picked, opening and closing
    /// security-scoped access around the read.
    func importSessionFile(at url: URL, pumpSerial: String) async throws -> ImportedSession
}

/// Why the app could not even get as far as asking PumpHostKit.
enum PumpSessionIntakeError: Error, CustomStringConvertible {
    /// `importWaitingLink` with nothing waiting.
    case noLinkWaiting
    /// The picked file could not be opened or read.
    case fileCouldNotBeRead
    /// A pump serial is required before a link can be opened.
    case pumpNotChosen

    var description: String {
        switch self {
        case .noLinkWaiting:
            return String(localized: "There is no pairing link waiting.")
        case .fileCouldNotBeRead:
            return String(localized: "This file could not be read.")
        case .pumpNotChosen:
            return String(localized: "Choose which pump this is for first.")
        }
    }
}

final class BasePumpSessionIntake: PumpSessionIntake, Injectable, @unchecked Sendable {
    let waitingLink = CurrentValueSubject<PumpLinkKind?, Never>(nil)

    /// One door for both kinds of link, for the life of the process, and for
    /// every path one can arrive on — this app's URL handling and the pump
    /// driver's setup screens alike.
    let oneShotLinks = OneShotLinks()
    private let format = TrioSessionLinkFormat()

    /// Held in memory only, and never handed out. `offer` puts one here;
    /// every path that reads it clears it in the same breath.
    private let lock = NSLock()
    private var pending: URL?

    init(resolver: Resolver) {
        injectServices(resolver)
    }

    // MARK: - Routing

    @discardableResult func offer(_ url: URL) -> Bool {
        let kind: PumpLinkKind
        if PendoraSessionLink.looksLikeOne(url) {
            kind = .serverKey
        } else if TrioSessionLinkFormat.looksLikeOne(url) {
            kind = .session
        } else {
            return false
        }

        lock.withLock { pending = url }
        waitingLink.send(kind)
        return true
    }

    func claimWaitingLink() -> URL? {
        takePendingLink()
    }

    func discardWaitingLink() {
        // Burned, not merely forgotten: the link has been through the system
        // and seen by this app, and a second offer of it must not be a second
        // chance at it.
        if let url = takePendingLink() {
            Task { await oneShotLinks.burn(url) }
        }
    }

    private func takePendingLink() -> URL? {
        let url = lock.withLock { () -> URL? in
            let url = pending
            pending = nil
            return url
        }
        if url != nil { waitingLink.send(nil) }
        return url
    }

    // MARK: - Importing

    func importWaitingLink(pumpSerial: String) async throws -> PumpImportOutcome {
        let serial = pumpSerial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = takePendingLink() else { throw PumpSessionIntakeError.noLinkWaiting }

        if PendoraSessionLink.looksLikeOne(url) {
            // Which pump the link is for comes from the bundle, so the keystore
            // namespace follows it. `inspect` files nothing and burns nothing.
            let probe = PendoraLinkIntake(
                importer: ServerKeyImport(crypto: cryptoProvider(for: serial)),
                once: oneShotLinks
            )
            let named = try await probe.inspect(link: url)
            let intake = PendoraLinkIntake(
                importer: ServerKeyImport(crypto: cryptoProvider(for: named.serial)),
                once: oneShotLinks
            )
            return .serverKey(try await intake.take(link: url))
        }

        guard !serial.isEmpty else { throw PumpSessionIntakeError.pumpNotChosen }
        let importer = try sessionImport(for: serial)
        let intake = SessionLinkIntake(format: format, importer: importer, once: oneShotLinks)
        return .session(try await intake.accept(url, expecting: identity(forSerial: serial)))
    }

    func importSessionFile(at url: URL, pumpSerial: String) async throws -> ImportedSession {
        let serial = pumpSerial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serial.isEmpty else { throw PumpSessionIntakeError.pumpNotChosen }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let contents = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            throw PumpSessionIntakeError.fileCouldNotBeRead
        }

        let intake = SessionFileIntake(format: format, importer: try sessionImport(for: serial))
        return try await intake.accept(contents: contents, expecting: identity(forSerial: serial))
    }

    // MARK: - The host behind the import

    /// A `PumpIdentity` to check the pairing against, where the serial the
    /// user gave is one a session blob can carry. A serial that is not a
    /// number is still a fine keychain namespace and a fine key for the
    /// Pendora bundle, so it is simply not checked here.
    private func identity(forSerial serial: String) -> PumpIdentity? {
        guard let numeric = UInt32(serial) else { return nil }
        return PumpIdentity(serial: numeric)
    }

    /// One keychain namespace per pump: the session lands beside the host key
    /// that wraps it, and a session wrapped under one namespace cannot be
    /// unwrapped under another.
    private func namespace(forSerial serial: String) -> String {
        "\(YpsoDriver.id).\(serial)"
    }

    private func cryptoProvider(for serial: String) -> CryptoKitCryptoProvider {
        CryptoKitCryptoProvider(namespace: namespace(forSerial: serial))
    }

    private func sessionImport(for serial: String) throws -> SessionImport {
        let services = HostServices(
            ble: NoRadioTransport(),
            store: KeychainStore(namespace: namespace(forSerial: serial)),
            crypto: cryptoProvider(for: serial)
        )
        // The confirmation step is three loads and an unwrap — no radio is
        // involved — and the address is not known until the blob has been
        // read, which happens inside the import itself.
        let config = OsaidBindings.Config(
            address: nil,
            utcOffsetSecs: Int32(TimeZone.current.secondsFromGMT()),
            tempBasal: .emulateAbsolute
        )
        return try YpsoDriver.sessionImport(services: services, config: config)
    }
}

/// A transport that answers every operation with `.failed`.
///
/// Confirming an imported session does no I/O: a fresh engine loads the slot,
/// asks the host to unwrap it and is paired. Handing that engine the real
/// radio would mean standing up a `CBCentralManager` — and a power alert —
/// for an operation that must never touch a pump. If an engine ever does ask
/// for the radio on this path, the honest answer is that it does not have
/// one.
private struct NoRadioTransport: BleTransport {
    let notifications: AsyncStream<PumpNotification> = AsyncStream { $0.finish() }

    func perform(_: BleOp) async -> BleResult { .failed }
}
