import Foundation
import Testing

@testable import Trio

/// The parts of a sensor link the previous stack leaves on the phone. The
/// values are made up: no test carries a real credential.
private enum Fixture {
    static let serial = "0DF00000ABC"
    static let pin = Data([0x11, 0x22, 0x33, 0x44])
    /// Four bytes, least significant first: 0x11223344.
    static let receiver = Data([0x44, 0x33, 0x22, 0x11])

    static func state(
        serial: String? = serial,
        address: String? = "C1:B2:A3:94:85:76",
        pin: Data? = pin,
        receiver: Data? = receiver,
        extra: [String: Any] = [:]
    ) -> [String: Any] {
        var state: [String: Any] = [
            "activatedAt": Date(timeIntervalSince1970: 1_700_000_000),
            "generation": 1,
            "securityVersion": 2,
            "region": 1,
            "wearDurationMinutes": 21600,
            "warmupDurationMinutes": 60,
            "firmwareVersion": "1.2.3.4"
        ]
        state["sensorSerial"] = serial
        state["bleAddress"] = address
        state["blePIN"] = pin
        state["receiverID"] = receiver
        state.merge(extra) { _, new in new }
        return state
    }

    static func keys(magic: UInt8, label: String? = nil) -> Data {
        var payload = Data([magic])
        payload.append(Data(repeating: 0xA0, count: 16))
        payload.append(Data(repeating: 0xB0, count: 8))
        payload.append(Data(repeating: 0xC0, count: 16))
        payload.append(Data([0x44, 0x33, 0x22, 0x11]))
        guard let label else { return payload }
        payload.append(Data(label.utf8))
        return payload
    }
}

@Suite struct TesseraLegacySensorTests {
    @Test func aStoredSensorGivesEveryPartTheAdoptionNeeds() {
        let link = TesseraLegacySensor.link(from: Fixture.state(), keys: { _ in nil })

        #expect(link?.serial == Fixture.serial)
        #expect(link?.bleAddress == [0xC1, 0xB2, 0xA3, 0x94, 0x85, 0x76])
        #expect(link?.blePin == Fixture.pin)
        #expect(link?.receiverID == 0x1122_3344)
        #expect(link?.activatedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(link?.generation == 1)
        #expect(link?.securityVersion == 2)
        #expect(link?.region == 1)
        #expect(link?.wearMinutes == 21600)
        #expect(link?.warmupMinutes == 60)
        #expect(link?.firmware == "1.2.3.4")
    }

    @Test func aStoredManagerWithoutAStateHoldsNoSensor() {
        #expect(TesseraLegacySensor.link(legacyState: { nil }, keys: { _ in nil }) == nil)
        #expect(TesseraLegacySensor.link(legacyState: { ["managerIdentifier": "x"] }, keys: { _ in nil }) == nil)
    }

    @Test func aLinkWithAPartMissingIsNotAdopted() {
        #expect(TesseraLegacySensor.link(from: Fixture.state(serial: nil), keys: { _ in nil }) == nil)
        #expect(TesseraLegacySensor.link(from: Fixture.state(address: nil), keys: { _ in nil }) == nil)
        #expect(TesseraLegacySensor.link(from: Fixture.state(pin: nil), keys: { _ in nil }) == nil)
        #expect(TesseraLegacySensor.link(from: Fixture.state(receiver: nil), keys: { _ in nil }) == nil)
    }

    @Test func aLinkOfTheWrongSizeIsRefused() {
        #expect(TesseraLegacySensor.link(from: Fixture.state(address: "C1:B2:A3:94:85"), keys: { _ in nil }) == nil)
        #expect(TesseraLegacySensor.link(from: Fixture.state(address: "C1:B2:A3:94:85:ZZ"), keys: { _ in nil }) == nil)
        #expect(TesseraLegacySensor.link(from: Fixture.state(pin: Data([1, 2, 3])), keys: { _ in nil }) == nil)
        #expect(TesseraLegacySensor.link(from: Fixture.state(receiver: Data([1, 2, 3])), keys: { _ in nil }) == nil)
    }

    /// A figure the previous stack never wrote reads as zero, and the sensor
    /// itself gives it again on the first connection.
    @Test func aStateFromAnOlderBuildStillGivesTheLink() {
        let older = Fixture.state(extra: [
            "generation": NSNull(),
            "securityVersion": NSNull(),
            "region": NSNull(),
            "wearDurationMinutes": NSNull(),
            "warmupDurationMinutes": NSNull(),
            "firmwareVersion": NSNull()
        ])
        let link = TesseraLegacySensor.link(from: older, keys: { _ in nil })

        #expect(link?.serial == Fixture.serial)
        #expect(link?.generation == 0)
        #expect(link?.wearMinutes == 0)
        #expect(link?.firmware == "")
    }

    @Test func theNewestKeyLayoutCarriesTheIdentityThatPaired() {
        let keys = TesseraLegacySensor.parseKeys(Fixture.keys(magic: 0x04, label: "trio"))

        #expect(keys?.authKey == Data(repeating: 0xC0, count: 16))
        #expect(keys?.encryptionKey == Data(repeating: 0xA0, count: 16))
        #expect(keys?.encryptionIV == Data(repeating: 0xB0, count: 8))
        #expect(keys?.identityLabel == "trio")
    }

    @Test func theLayoutBeforeTheIdentityHasNoLabel() {
        let keys = TesseraLegacySensor.parseKeys(Fixture.keys(magic: 0x03))

        #expect(keys?.authKey == Data(repeating: 0xC0, count: 16))
        #expect(keys?.identityLabel == nil)
    }

    @Test func theLayoutWithoutAReceiverStillCarriesItsKeys() {
        let payload = Fixture.keys(magic: 0x02).dropLast(4)
        let keys = TesseraLegacySensor.parseKeys(Data(payload))

        #expect(keys?.authKey == Data(repeating: 0xC0, count: 16))
        #expect(keys?.encryptionKey == Data(repeating: 0xA0, count: 16))
        #expect(keys?.encryptionIV == Data(repeating: 0xB0, count: 8))
    }

    /// The oldest layout has no authentication key. The sensor is adopted,
    /// and the first connection does the certificate exchange again.
    @Test func theOldestLayoutGivesNoAuthenticationKey() {
        var payload = Data(repeating: 0xA0, count: 16)
        payload.append(0xFF)
        payload.append(Data(repeating: 0xB0, count: 8))
        let keys = TesseraLegacySensor.parseKeys(payload)

        #expect(keys?.authKey == nil)
        #expect(keys?.encryptionKey == Data(repeating: 0xA0, count: 16))
        #expect(keys?.encryptionIV == Data(repeating: 0xB0, count: 8))
    }

    @Test func aPayloadOfNoKnownLayoutIsRefused() {
        #expect(TesseraLegacySensor.parseKeys(Data()) == nil)
        #expect(TesseraLegacySensor.parseKeys(Data([0x09, 0x01, 0x02])) == nil)
    }

    @Test func aSensorWithoutStoredKeysIsStillAdopted() {
        let link = TesseraLegacySensor.link(from: Fixture.state(), keys: { _ in nil })

        #expect(link != nil)
        #expect(link?.keys == nil)
    }

    @Test func theKeysOfTheSensorAreReadUnderItsOwnSerial() {
        var asked: String?
        let link = TesseraLegacySensor.link(from: Fixture.state(), keys: { serial in
            asked = serial
            return TesseraLegacySensor.parseKeys(Fixture.keys(magic: 0x04, label: "trio"))
        })

        #expect(asked == Fixture.serial)
        #expect(link?.keys?.identityLabel == "trio")
        #expect(link?.keys?.authKey == Data(repeating: 0xC0, count: 16))
    }
}

@MainActor @Suite struct LegacyHandoverTests {
    private func link(startedAgo: TimeInterval, wearMinutes: UInt16 = 21600) -> LegacySensorLink? {
        TesseraLegacySensor.link(
            from: Fixture.state(extra: [
                "activatedAt": Date().addingTimeInterval(-startedAgo),
                "wearDurationMinutes": Int(wearMinutes)
            ]),
            keys: { _ in nil }
        )
    }

    @Test func aSensorThatStillRunsIsOffered() {
        let offer = LegacyHandover.offer(link: { link(startedAgo: 3600) })

        #expect(offer?.serial == Fixture.serial)
        #expect((offer?.endsAt ?? Date()) > Date())
    }

    @Test func aSensorThatEndedIsNotOffered() {
        #expect(LegacyHandover.offer(link: { link(startedAgo: 20 * 86400) }) == nil)
    }

    @Test func aSensorWithNoWearTimeIsNotOffered() {
        #expect(LegacyHandover.offer(link: { link(startedAgo: 3600, wearMinutes: 0) }) == nil)
    }

    @Test func noStoredSensorOffersNothing() {
        #expect(LegacyHandover.offer(link: { nil }) == nil)
    }
}
