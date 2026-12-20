import Foundation
import LoopKit
import TesseraKit

/// The driver names the fault. Trio sets how loud the alert is.
///
/// This type is the only place where a TesseraKit alert becomes a Trio alert.
/// The Tessera path itself holds no LoopKit.
final class TesseraAlertPresenter: DeviceAlertPresenting {
    private let alerts: @Sendable() -> TrioAlertManager?

    init(alerts: @escaping @Sendable() -> TrioAlertManager?) {
        self.alerts = alerts
    }

    func handle(_ event: DeviceAlertEvent) async {
        guard let manager = alerts() else {
            warning(.alerts, "tessera alerts: no alert manager, the device alert reaches nobody")
            return
        }
        switch event {
        case let .issued(alert):
            let built = Self.alert(from: alert)
            info(.alerts, "tessera alerts: raising \(built.identifier.value), level \(built.interruptionLevel)")
            manager.issueAlert(built)
        case let .retracted(identifier, _):
            let value = Self.identifier(from: identifier)
            info(.alerts, "tessera alerts: clearing \(value.value)")
            manager.retractAlert(identifier: value)
        }
    }

    static func identifier(from identifier: DeviceAlert.Identifier) -> Alert.Identifier {
        Alert.Identifier(
            managerIdentifier: identifier.deviceIdentifier,
            alertIdentifier: identifier.alertIdentifier
        )
    }

    static func alert(from alert: DeviceAlert) -> Alert {
        let identifier = identifier(from: alert.identifier)
        return Alert(
            identifier: identifier,
            foregroundContent: alert.foregroundContent.map(content(from:)),
            backgroundContent: content(from: alert.backgroundContent),
            trigger: trigger(from: alert.trigger),
            interruptionLevel: AlertCatalogRegistry.lookup(identifier)?.interruptionLevel
                ?? level(for: alert.fault?.kind),
            sound: sound(from: alert.sound),
            metadata: alert.metadata.mapValues { Alert.MetadataValue($0) }
        )
    }

    /// A driver with no entry in the catalog gets its level from the fault.
    static func level(for kind: DeviceAlert.Fault.Kind?) -> Alert.InterruptionLevel {
        switch kind {
        case .autoOff,
             .batteryEmpty,
             .batteryMissing,
             .deviceExpired,
             .deviceFailed,
             .noDelivery,
             .occlusion,
             .reservoirEmpty,
             .reservoirMissing,
             .sensorFailed:
            return .critical
        case .alarmTest,
             .tempBasalEnded:
            return .active
        default:
            return .timeSensitive
        }
    }

    private static func content(from content: DeviceAlert.Content) -> Alert.Content {
        Alert.Content(
            title: content.title,
            body: content.body,
            acknowledgeActionButtonLabel: content.acknowledgeActionLabel
        )
    }

    private static func trigger(from trigger: DeviceAlert.Trigger) -> Alert.Trigger {
        switch trigger {
        case .immediate: return .immediate
        case let .delayed(seconds): return .delayed(interval: seconds)
        case let .repeating(seconds): return .repeating(repeatInterval: seconds)
        }
    }

    private static func sound(from sound: DeviceAlert.Sound?) -> Alert.Sound? {
        switch sound {
        case .none: return nil
        case .vibrate: return .vibrate
        case let .named(name): return .sound(name: name)
        }
    }
}
