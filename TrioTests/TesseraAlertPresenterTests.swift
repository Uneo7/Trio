import Foundation
import LoopKit
import TesseraKit
import Testing

@testable import Trio

/// The driver names the fault. Trio sets how loud the alert is.
@Suite("TesseraAlertPresenter") struct TesseraAlertPresenterTests {
    private static let device = "open-source-aid-pump"

    private func alert(
        _ alertIdentifier: String,
        fault: DeviceAlert.Fault? = nil,
        sound: DeviceAlert.Sound? = nil,
        trigger: DeviceAlert.Trigger = .immediate
    ) -> DeviceAlert {
        DeviceAlert(
            identifier: DeviceAlert.Identifier(
                deviceIdentifier: Self.device,
                alertIdentifier: alertIdentifier
            ),
            foregroundContent: DeviceAlert.Content(title: "Front", body: "Body", acknowledgeActionLabel: "OK"),
            backgroundContent: DeviceAlert.Content(title: "Back", body: "Body", acknowledgeActionLabel: "OK"),
            trigger: trigger,
            sound: sound,
            fault: fault,
            metadata: ["code": "7"]
        )
    }

    @Test("The device identifier carries into the alert identifier") func identifier() {
        let converted = TesseraAlertPresenter.alert(from: alert("alarm.occlusion"))
        #expect(converted.identifier == Alert.Identifier(
            managerIdentifier: Self.device,
            alertIdentifier: "alarm.occlusion"
        ))
    }

    @Test("The catalog answers the identifier the driver issues") func catalogMatches() {
        let identifier = Alert.Identifier(managerIdentifier: Self.device, alertIdentifier: "alarm.occlusion")
        let entry = AlertCatalogRegistry.lookup(identifier)
        #expect(entry?.interruptionLevel == .critical)
        #expect(entry?.concept == .occlusion)
    }

    @Test("An alarm the driver does not name keeps its code") func unnamedAlarm() {
        let identifier = Alert.Identifier(managerIdentifier: Self.device, alertIdentifier: "alarm.code.42")
        #expect(AlertCatalogRegistry.lookup(identifier)?.interruptionLevel == .critical)
    }

    @Test("Every alarm the driver names has a catalog entry") func catalogIsComplete() {
        let names = [
            "alarm.occlusion", "alarm.reservoirLow", "alarm.reservoirEmpty", "alarm.batteryLow",
            "alarm.batteryEmpty", "alarm.autoOff", "alarm.noDelivery", "alarm.batteryRemoved",
            "alarm.batteryRejected", "alarm.lipoDischarged", "alarm.noCartridge", "alarm.cartridgeError",
            "alarm.deviceError", "alarm.userTest", "alarm.rewindFailed", "alarm.primeFailed",
            "alarm.endOfLife", "alarm.bolusCancelled", "alarm.tempBasalEnded", "alarm.pumpStopped",
            "alarm.bleFailed"
        ]
        for name in names {
            let identifier = Alert.Identifier(managerIdentifier: Self.device, alertIdentifier: name)
            #expect(AlertCatalogRegistry.lookup(identifier) != nil, "no catalog entry for \(name)")
        }
    }

    @Test("The catalog sets the level of a known alarm") func catalogLevel() {
        let converted = TesseraAlertPresenter.alert(from: alert("alarm.reservoirLow", fault: .init(kind: .reservoirLow)))
        #expect(converted.interruptionLevel == .timeSensitive)
    }

    @Test("A driver with no catalog entry gets its level from the fault") func faultLevel() {
        let converted = TesseraAlertPresenter.alert(from: DeviceAlert(
            identifier: DeviceAlert.Identifier(deviceIdentifier: "another-pump", alertIdentifier: "alarm.occlusion"),
            foregroundContent: nil,
            backgroundContent: DeviceAlert.Content(title: "Back", body: "Body", acknowledgeActionLabel: "OK"),
            fault: DeviceAlert.Fault(kind: .occlusion)
        ))
        #expect(converted.interruptionLevel == .critical)
        #expect(converted.foregroundContent == nil)
    }

    @Test("An alert with no fault and no entry stays time sensitive") func defaultLevel() {
        #expect(TesseraAlertPresenter.level(for: nil) == .timeSensitive)
        #expect(TesseraAlertPresenter.level(for: .alarmTest) == .active)
        #expect(TesseraAlertPresenter.level(for: .batteryEmpty) == .critical)
    }

    @Test("Content, trigger, sound and metadata carry over") func payload() {
        let converted = TesseraAlertPresenter.alert(from: alert(
            "alarm.bleFailed",
            sound: .named("ping.caf"),
            trigger: .delayed(seconds: 120)
        ))
        #expect(converted.foregroundContent?.title == "Front")
        #expect(converted.backgroundContent.body == "Body")
        #expect(converted.backgroundContent.actions.first?.label == "OK")
        #expect(converted.trigger == .delayed(interval: 120))
        #expect(converted.sound == .sound(name: "ping.caf"))
        #expect(converted.metadata?["code"] == Alert.MetadataValue("7"))
    }

    @Test("A repeating trigger carries over") func repeatingTrigger() {
        let converted = TesseraAlertPresenter.alert(from: alert("alarm.bleFailed", trigger: .repeating(everySeconds: 300)))
        #expect(converted.trigger == .repeating(repeatInterval: 300))
    }

    @Test("A retraction reaches the alert manager") func retraction() async {
        let manager = SpyAlertManager()
        let presenter = TesseraAlertPresenter(alerts: { manager })
        await presenter.handle(.retracted(
            DeviceAlert.Identifier(deviceIdentifier: Self.device, alertIdentifier: "alarm.occlusion"),
            byDevice: true
        ))
        #expect(manager.retractedIdentifiers == [
            Alert.Identifier(managerIdentifier: Self.device, alertIdentifier: "alarm.occlusion")
        ])
        #expect(manager.issuedAlerts.isEmpty)
    }

    @Test("An issued alert reaches the alert manager") func issue() async {
        let manager = SpyAlertManager()
        let presenter = TesseraAlertPresenter(alerts: { manager })
        await presenter.handle(.issued(alert("alarm.occlusion", fault: .init(kind: .occlusion))))
        #expect(manager.issuedAlerts.count == 1)
        #expect(manager.issuedAlerts.first?.identifier.alertIdentifier == "alarm.occlusion")
    }
}
