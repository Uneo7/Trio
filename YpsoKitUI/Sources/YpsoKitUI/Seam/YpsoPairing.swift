import Foundation
import PumpHostKit

// Pairing a pump from this app, and what the screens are allowed to believe
// about it.
//
// ## What `Command.pair` actually is
//
// `pump-ypso`'s offline pair is one shot at re-keying a pump. The engine
// connects, presents a credential until the pump hands over its key offer,
// agrees a key against a **server** private key the host holds, seals a blob
// under it, writes it, stores the new session and then proves the key by
// reading the pump's status. The pump bumps its reboot epoch and resets both
// counters the moment it accepts the blob.
//
// Three consequences run through every type below:
//
// 1. **It is one-shot and irreversible.** A pump that took a new key no
//    longer answers under the old one. It is not a delivery command, but it
//    is delivering-adjacent: an answer that never arrived must never be
//    retried silently, because the retry would re-key a pump that is already
//    keyed.
// 2. **It cannot invent anything.** The server key is the host's
//    (`server.<serial>`, filed by `ServerKeyImport` out of a Pendora link),
//    and the serial and the authorization password come from the pairing
//    record already stored for this pump. Nothing in this app can produce
//    either, and nothing here pretends to.
// 3. **Nothing it carries is secret.** No type in this file holds a key, a
//    blob, a password or a link, and none is parameterised by anything read
//    out of one.

/// Whether a server key is on file for a pump, asked without creating one.
///
/// The third case is not a formality. The host's keystore generates an
/// agreement key *on first use*, so asking for the public half of a key that
/// is not there would quietly mint a random one — and pairing against it
/// would key the pump to a secret nobody holds. A reading this app cannot
/// make is therefore reported as `.unknown` and treated as a blocker, not as
/// a "probably fine".
public enum ServerKeyPresence: Sendable, Equatable, Hashable {
    /// A private key is filed under this pump's `KeyRef`.
    case present
    /// There is none. Importing a Pendora link is the next step.
    case absent
    /// This build cannot tell. Pairing is refused rather than guessed.
    case cannotTell
}

/// Why a pairing attempt would not be made. Every one of these is checked
/// before anything is sent, and every one is a thing the user can go and fix.
public enum YpsoPairingBlocker: Sendable, Equatable {
    /// No pump has been chosen in the scan step, so there is no address to
    /// connect to.
    case noPumpSelected
    /// There is no pairing record for this pump. It is what carries the
    /// serial and the authorization password the pump demands before it will
    /// offer its key, and pairing cannot supply either.
    case noPairingRecord
    /// No server key is filed for this pump's serial.
    case noServerKey
    /// Whether a server key is filed could not be determined. Fails closed.
    case serverKeyUnknown
    /// iOS reported that bonding did not complete. The pump will not talk
    /// over an unencrypted link, so there is nothing to try yet.
    case bondingFailed(BondingFailure)
}

/// What is true right now about this pump's readiness to be paired.
///
/// A value, read once, rather than a set of questions a screen asks one at a
/// time — the same shape, and for the same reason, as `YpsoPumpSnapshot`.
public struct YpsoPairingReadiness: Sendable, Equatable {
    /// A pump was chosen and its address is stored.
    public let hasSelectedPump: Bool
    /// A pairing record is stored in `Slot.session`.
    public let hasPairingRecord: Bool
    /// The pump's serial, as this app knows it, or nil when it does not.
    /// Public only because the key import screen asks for the same number.
    public let pumpSerial: String?
    public let serverKey: ServerKeyPresence
    /// Where the Bluetooth bond stands, in the transport's own words.
    public let bonding: BondingState

    public init(
        hasSelectedPump: Bool,
        hasPairingRecord: Bool,
        pumpSerial: String?,
        serverKey: ServerKeyPresence,
        bonding: BondingState
    ) {
        self.hasSelectedPump = hasSelectedPump
        self.hasPairingRecord = hasPairingRecord
        self.pumpSerial = pumpSerial
        self.serverKey = serverKey
        self.bonding = bonding
    }

    /// Everything standing in the way, in the order the user would fix it.
    ///
    /// `BondingState.unknown` is deliberately **not** here. iOS offers no way
    /// to ask whether this phone is already bonded with a peripheral, so
    /// "unknown" is the normal reading for a phone that bonded perfectly well
    /// last week. Treating it as a blocker would make pairing impossible on
    /// exactly the phones where it works. It is surfaced as
    /// `bondIsUnconfirmed` instead, which the screen says out loud.
    public var blockers: [YpsoPairingBlocker] {
        var blockers: [YpsoPairingBlocker] = []
        if !hasSelectedPump { blockers.append(.noPumpSelected) }
        // A missing pairing record is not a blocker: the driver bootstraps a
        // first pairing from the address alone, deriving the serial and the
        // app password. Refusing here would stop the one case it exists for.
        switch serverKey {
        case .present: break
        case .absent: blockers.append(.noServerKey)
        case .cannotTell: blockers.append(.serverKeyUnknown)
        }
        if case let .failed(reason) = bonding { blockers.append(.bondingFailed(reason)) }
        return blockers
    }

    /// True when nothing known stands in the way. It is not a promise that
    /// the pump will accept: the credential in the pairing record, the pump's
    /// own counter and the bond are all settled on the air.
    public var canAttempt: Bool { blockers.isEmpty }

    /// The bond is not something this app was told about. The screen says so
    /// rather than implying the attempt will work.
    public var bondIsUnconfirmed: Bool { bonding == .unknown }
}

/// How one pairing attempt ended.
///
/// The four cases are the engine's four outcomes, kept apart on exactly the
/// line that matters: whether anything was sent, and whether the pump may now
/// hold a key this app did not see it take.
public enum YpsoPairingResult: Sendable, Equatable {
    /// The pump took the new key and proved it by answering under it. The
    /// new session is stored.
    case paired
    /// A precondition failed here. Nothing left the phone.
    case notAttempted(YpsoPairingBlocker)
    /// The engine refused. Nothing was sent, so fixing the cause and trying
    /// again is safe.
    case refused(Refusal)
    /// Something was sent and the pump kept the key it had. Nothing was
    /// stored, so trying again is safe.
    case failed(Failure)
    /// Something was sent and the answer never came back. The pump may
    /// already hold the new key, so this is **never** retried automatically
    /// and the screen must not offer a one-tap retry. The engine's state and
    /// the stored session are the truth; reconnecting is what settles it.
    case unresolved

    /// True only when the pump is known to be keyed.
    public var isPaired: Bool { self == .paired }

    /// Whether the same attempt may be made again without risking a second
    /// re-key. False for `.unresolved`, and for nothing else.
    public var isSafeToRetry: Bool {
        switch self {
        case .paired,
             .failed,
             .notAttempted,
             .refused:
            return true
        case .unresolved:
            return false
        }
    }
}
