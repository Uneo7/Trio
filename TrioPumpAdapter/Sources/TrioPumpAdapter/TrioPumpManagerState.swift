import Foundation
@preconcurrency import LoopKit
import PumpHostKit

/// Everything the adapter remembers across launches.
///
/// `DeviceManager` persists this as a property-list dictionary, so every value
/// here is plist-representable. Two things deliberately are *not* kept:
///
/// * **The session.** It lives in `Slot::Session`, wrapped by the host's own
///   keystore. This state never holds key material, and never will.
/// * **`Limits`.** They come from the device, in `Event.deviceInfo`, not from
///   `DriverInfo`, so a stale copy could promise a grid the pump does not
///   have. The grid is re-read on every connect, and until it arrives the
///   adapter uses the conservative fallback in `TrioPumpAdapterDefaults` and
///   says so.
public struct TrioPumpManagerState: Sendable, Equatable {
    /// The pump serial, as the device reported it. Part of every history
    /// record's identity, so it is kept.
    public var pumpSerial: String?
    public var pumpFirmware: String?
    public var pumpAddress: Data?
    /// The driver variant this pump matched.
    public var variantId: String?

    /// The keychain namespace every secret about this pump is filed under:
    /// `Slot.session`, the host key that wraps it, the monotonic counters and
    /// the server keys.
    ///
    /// It is **not** derived from the serial, and that is the whole point.
    /// Setup writes a session *before* any serial is known — the serial comes
    /// out of the pairing record, in the same breath as the write — so a
    /// namespace keyed on `pumpSerial` names one store while the import runs
    /// and a different one immediately afterwards, and the pairing that was
    /// just imported becomes invisible to the engine that has to read it.
    ///
    /// So it is minted once, when a manager is first built, and then carried
    /// in `rawState` for the life of that pairing. It survives the serial
    /// arriving, it survives `unpair()` (which erases the session but leaves
    /// the monotonic slots alone — see `unpair()`'s own note on nonce reuse),
    /// and a second pump set up later gets a namespace of its own because it
    /// is a second manager, built from an empty `rawState`.
    ///
    /// The app's setup environment writes through a `KeychainStore` of its
    /// own, so it has to be given *this* string — see
    /// `TrioPumpManager.registerSetupEnvironmentFactory`.
    ///
    /// ## What happens to a pairing stored under the old rule
    ///
    /// Before this field existed the namespace was `pumpSerial ?? "unpaired"`.
    /// A `rawState` that has a serial but no namespace is therefore read back
    /// with the serial as its namespace, and keeps reading the store it was
    /// written to; from then on the value is pinned in `rawState` and never
    /// moves again. Nothing stored under `"unpaired"` is recovered, because
    /// nothing written there was ever readable afterwards — that is the bug.
    public var storageNamespace: String

    /// The pump's time zone. Trio schedules basal in it.
    public var timeZone: TimeZone
    public var insulinType: InsulinType?

    public var lastSync: Date?
    /// The highest history sequence already handed to Trio. The next read
    /// starts after it.
    public var lastHistorySequence: UInt32

    /// The profile the pump is running, as last read. A percent temp basal is
    /// resolved against this, so it is kept rather than re-read every time.
    public var basalProfile: [BasalSegment]

    /// Latched by an `Outcome.unknown` and cleared only by a status read that
    /// says the engine no longer considers delivery uncertain. Never cleared
    /// by a retry, because there is never a retry.
    public var deliveryIsUncertain: Bool

    public var reservoirCapacityMilliunits: UInt32?

    public init(
        pumpSerial: String? = nil,
        pumpFirmware: String? = nil,
        pumpAddress: Data? = nil,
        variantId: String? = nil,
        timeZone: TimeZone = .current,
        insulinType: InsulinType? = nil,
        lastSync: Date? = nil,
        lastHistorySequence: UInt32 = 0,
        basalProfile: [BasalSegment] = [],
        deliveryIsUncertain: Bool = false,
        reservoirCapacityMilliunits: UInt32? = nil,
        storageNamespace: String? = nil
    ) {
        // A state built in code and never round-tripped still needs one; a
        // serial, when there is one, is the namespace anything written before
        // this field existed went to.
        self.storageNamespace = storageNamespace ?? pumpSerial ?? Self.mintNamespace()
        self.pumpSerial = pumpSerial
        self.pumpFirmware = pumpFirmware
        self.pumpAddress = pumpAddress
        self.variantId = variantId
        self.timeZone = timeZone
        self.insulinType = insulinType
        self.lastSync = lastSync
        self.lastHistorySequence = lastHistorySequence
        self.basalProfile = basalProfile
        self.deliveryIsUncertain = deliveryIsUncertain
        self.reservoirCapacityMilliunits = reservoirCapacityMilliunits
    }

    /// One per pairing, and never derived from anything the pump says.
    static func mintNamespace() -> String { "pump." + UUID().uuidString }
}

// MARK: - Raw state

public extension TrioPumpManagerState {
    init(rawState: [String: Any]) {
        self.init()
        pumpSerial = rawState["pumpSerial"] as? String
        // Stored once and then never moved. A state written before this
        // field existed falls back to the rule it was written under, so a
        // pairing already on a device is still found; a fresh one keeps the
        // namespace minted above, which is what setup will write to.
        if let stored = rawState["storageNamespace"] as? String, !stored.isEmpty {
            storageNamespace = stored
        } else if let serial = pumpSerial, !serial.isEmpty {
            storageNamespace = serial
        }
        pumpFirmware = rawState["pumpFirmware"] as? String
        pumpAddress = rawState["pumpAddress"] as? Data
        variantId = rawState["variantId"] as? String
        if let seconds = rawState["timeZoneSeconds"] as? Int, let zone = TimeZone(secondsFromGMT: seconds) {
            timeZone = zone
        }
        if let raw = rawState["insulinType"] as? Int {
            insulinType = InsulinType(rawValue: raw)
        }
        lastSync = rawState["lastSync"] as? Date
        lastHistorySequence = (rawState["lastHistorySequence"] as? NSNumber)?.uint32Value ?? 0
        deliveryIsUncertain = rawState["deliveryIsUncertain"] as? Bool ?? false
        reservoirCapacityMilliunits = (rawState["reservoirCapacityMilliunits"] as? NSNumber)?.uint32Value
        if let segments = rawState["basalProfile"] as? [[String: Any]] {
            basalProfile = segments.compactMap { segment in
                guard let start = (segment["startSecs"] as? NSNumber)?.uint64Value,
                      let rate = (segment["milliunitsPerHour"] as? NSNumber)?.uint32Value
                else { return nil }
                return BasalSegment(startSecs: start, milliunitsPerHour: rate)
            }
        }
    }

    var rawValue: [String: Any] {
        var raw: [String: Any] = [
            "storageNamespace": storageNamespace,
            "timeZoneSeconds": timeZone.secondsFromGMT(),
            "lastHistorySequence": NSNumber(value: lastHistorySequence),
            "deliveryIsUncertain": deliveryIsUncertain,
            "basalProfile": basalProfile.map {
                [
                    "startSecs": NSNumber(value: $0.startSecs),
                    "milliunitsPerHour": NSNumber(value: $0.milliunitsPerHour)
                ] as [String: Any]
            }
        ]
        raw["pumpSerial"] = pumpSerial
        raw["pumpFirmware"] = pumpFirmware
        raw["pumpAddress"] = pumpAddress
        raw["variantId"] = variantId
        raw["lastSync"] = lastSync
        if let insulinType { raw["insulinType"] = insulinType.rawValue }
        if let reservoirCapacityMilliunits {
            raw["reservoirCapacityMilliunits"] = NSNumber(value: reservoirCapacityMilliunits)
        }
        return raw
    }
}

/// What the adapter offers before the device has told it anything.
///
/// These are *placeholders*, and the gap is real: `Limits` and `Capabilities`
/// arrive in `Event.deviceInfo`, from the pump, while LoopKit asks for
/// `onboardingSupportedBolusVolumes` and friends before any pump exists. The
/// values below are a conservative grid — never finer than a pump is likely to
/// offer, so a value picked during onboarding is one the device can still
/// honour — and every one of them is replaced by the device's own `Bounds` as
/// soon as the engine reports them.
public enum TrioPumpAdapterDefaults {
    /// 0.05 U steps to 30 U.
    public static let bolusVolumes: [Double] = stride(from: 0.05, through: 30.0, by: 0.05).map { $0 }
    /// 0.05 U/h steps to 15 U/h.
    public static let basalRates: [Double] = stride(from: 0.05, through: 15.0, by: 0.05).map { $0 }
    public static let maximumBolusVolumes: [Double] = stride(from: 0.05, through: 30.0, by: 0.05).map { $0 }
    public static let maximumBasalScheduleEntryCount = 24
    public static let minimumBasalScheduleEntryDuration = TimeInterval(30 * 60)
    /// 3 mL at U100.
    public static let reservoirCapacityUnits: Double = 300
}
