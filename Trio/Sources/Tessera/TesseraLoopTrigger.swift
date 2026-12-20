import Foundation
import TesseraKit

final class TesseraLoopTrigger: LoopTriggering {
    private let onGlucose: @Sendable ([GlucoseSample]) -> Void
    private let onPumpData: @Sendable () -> Void

    init(
        onGlucose: @escaping @Sendable ([GlucoseSample]) -> Void = { _ in },
        onPumpData: @escaping @Sendable () -> Void = {}
    ) {
        self.onGlucose = onGlucose
        self.onPumpData = onPumpData
    }

    func glucoseDidArrive(_ samples: [GlucoseSample]) async {
        onGlucose(samples)
    }

    func pumpDataDidChange() async {
        onPumpData()
    }
}

/// The driver reports the fault. The app decides how loud the alert is.
final class TesseraAlertRelay: DeviceAlertPresenting {
    private let onEvent: @Sendable (DeviceAlertEvent) -> Void

    init(onEvent: @escaping @Sendable (DeviceAlertEvent) -> Void = { _ in }) {
        self.onEvent = onEvent
    }

    func handle(_ event: DeviceAlertEvent) async {
        onEvent(event)
    }
}
