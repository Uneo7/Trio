import Foundation
import Security

/// The link to a sensor that another stack paired, read from what that stack
/// stored on this phone.
///
/// A running sensor holds one link at a time. The sensor gives a new BLE PIN
/// on each activation, so a second activation would take the sensor from the
/// stack that holds it. These parts let the new path adopt the same link
/// instead, and the sensor is never touched.
///
/// Nothing here is logged: `blePin` and `receiverID` authenticate this phone
/// to the sensor.
struct LegacySensorLink: Equatable {
    var serial: String
    /// Six bytes, most significant first, as the sensor advertises them.
    var bleAddress: [UInt8]
    var blePin: Data
    var receiverID: UInt32
    var activatedAt: Date?
    /// 0 for a Libre 3, 1 for a Libre 3 Plus.
    var generation: UInt16
    var securityVersion: UInt16
    var region: UInt16
    var wearMinutes: UInt16
    var warmupMinutes: UInt16
    /// Most significant component first, as the previous stack shows it.
    var firmware: String
    /// The session keys, when the previous stack still holds them. Without
    /// them the sensor is adopted, and the first connection does the
    /// certificate exchange again.
    var keys: LegacySensorKeys?
}

/// What authenticates this phone to the sensor it is already linked to.
struct LegacySensorKeys: Equatable {
    /// 16 bytes.
    var authKey: Data?
    /// 16 bytes.
    var encryptionKey: Data
    /// 8 bytes.
    var encryptionIV: Data
    /// The name of the app identity the sensor was authorised with.
    var identityLabel: String?
}

/// Reads the sensor link the previous CGM stack left on this phone.
enum TesseraLegacySensor {
    /// The property list of the previous CGM manager: `managerIdentifier`,
    /// and the `state` of the manager.
    static let storageKey = "CGMManagerState"

    static func storedCGMManager() -> [String: Any]? {
        PersistedProperty<[String: Any]>(key: storageKey).wrappedValue
    }

    /// The link, or nil when this phone holds no sensor that can be adopted.
    static func link(
        legacyState: () -> [String: Any]? = storedCGMManager,
        keys: (String) -> LegacySensorKeys? = { sessionKeys(serial: $0) }
    ) -> LegacySensorLink? {
        guard let raw = legacyState() else {
            debug(.cgm, "legacy sensor: no stored CGM manager on this phone")
            return nil
        }
        guard let state = raw["state"] as? [String: Any] else {
            debug(.cgm, "legacy sensor: the stored CGM manager holds no state")
            return nil
        }
        return link(from: state, keys: keys)
    }

    static func link(
        from state: [String: Any],
        keys: (String) -> LegacySensorKeys? = { sessionKeys(serial: $0) }
    ) -> LegacySensorLink? {
        guard let serial = state["sensorSerial"] as? String,
              let address = state["bleAddress"] as? String,
              let pin = state["blePIN"] as? Data,
              let receiver = state["receiverID"] as? Data
        else {
            debug(.cgm, "legacy sensor: the stored sensor is not complete, nothing to adopt")
            return nil
        }
        guard let bytes = addressBytes(address) else {
            warning(.cgm, "legacy sensor: the stored address is not six bytes")
            return nil
        }
        guard pin.count == 4 else {
            warning(.cgm, "legacy sensor: the stored link is not four bytes")
            return nil
        }
        guard let receiverID = littleEndianIdentifier(receiver) else {
            warning(.cgm, "legacy sensor: the stored receiver is not four bytes")
            return nil
        }
        let link = LegacySensorLink(
            serial: serial,
            bleAddress: bytes,
            blePin: pin,
            receiverID: receiverID,
            activatedAt: state["activatedAt"] as? Date,
            generation: number(state["generation"]) ?? 0,
            securityVersion: number(state["securityVersion"]) ?? 0,
            region: number(state["region"]) ?? 0,
            wearMinutes: number(state["wearDurationMinutes"]) ?? 0,
            warmupMinutes: number(state["warmupDurationMinutes"]) ?? 0,
            firmware: state["firmwareVersion"] as? String ?? "",
            keys: keys(serial)
        )
        info(
            .cgm,
            "legacy sensor: \(serial) can be adopted (generation \(link.generation), keys held: \(link.keys != nil), authorised: \(link.keys?.authKey != nil))"
        )
        return link
    }

    /// "AA:BB:CC:DD:EE:FF", as the previous stack writes it.
    static func addressBytes(_ address: String) -> [UInt8]? {
        let parts = address.split(separator: ":")
        guard parts.count == 6 else { return nil }
        let bytes = parts.compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return nil }
        return bytes
    }

    static func littleEndianIdentifier(_ data: Data) -> UInt32? {
        guard data.count == 4 else { return nil }
        return data.reversed().reduce(UInt32(0)) { value, byte in value << 8 | UInt32(byte) }
    }

    /// The previous stack keeps the secrets in the keychain, one item per
    /// sensor, and the plain parts in the manager state.
    static let keychainService = "org.loopkit.LibreLoop.sessionKeys"

    static func sessionKeys(serial: String, read: (String) -> Data? = keychainItem) -> LegacySensorKeys? {
        guard let payload = read(serial) else {
            debug(.cgm, "legacy sensor: no session keys are stored for this sensor")
            return nil
        }
        let keys = parseKeys(payload)
        debug(.cgm, "legacy sensor: the stored session keys are \(payload.count) bytes")
        return keys
    }

    /// Four layouts, oldest last. The newest adds the identity label, which
    /// names the app the sensor authorised.
    static func parseKeys(_ payload: Data) -> LegacySensorKeys? {
        let bytes = [UInt8](payload)
        if bytes.count >= 45, bytes[0] == 0x03 || bytes[0] == 0x04 {
            let label = bytes[0] == 0x04 && bytes.count > 45
                ? String(decoding: bytes[45...], as: UTF8.self)
                : nil
            return LegacySensorKeys(
                authKey: Data(bytes[25 ..< 41]),
                encryptionKey: Data(bytes[1 ..< 17]),
                encryptionIV: Data(bytes[17 ..< 25]),
                identityLabel: label
            )
        }
        if bytes.count == 41, bytes[0] == 0x02 {
            return LegacySensorKeys(
                authKey: Data(bytes[25 ..< 41]),
                encryptionKey: Data(bytes[1 ..< 17]),
                encryptionIV: Data(bytes[17 ..< 25]),
                identityLabel: nil
            )
        }
        guard let separator = bytes.firstIndex(of: 0xFF), separator == 16, bytes.count == 25 else {
            warning(.cgm, "legacy sensor: the stored session keys are of no layout this build reads")
            return nil
        }
        return LegacySensorKeys(
            authKey: nil,
            encryptionKey: Data(bytes[0 ..< 16]),
            encryptionIV: Data(bytes[17 ..< 25]),
            identityLabel: nil
        )
    }

    static func keychainItem(account: String) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func number(_ value: Any?) -> UInt16? {
        guard let number = value as? Int, number >= 0, number <= Int(UInt16.max) else { return nil }
        return UInt16(number)
    }
}
