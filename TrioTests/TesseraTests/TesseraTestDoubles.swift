import Foundation
import TesseraKit

actor FakeTesseraPumpDriver: PumpDriver {
    nonisolated let descriptor: DeviceDescriptor

    private var continuation: AsyncStream<PumpEvent>.Continuation?
    private(set) var filterStarts: [Date?] = []
    private(set) var deleted = false
    private(set) var commands: [String] = []

    var statusResult = TesseraKit.PumpStatus(mode: .running)
    var capabilitiesResult: PumpCapabilities? = PumpCapabilities(
        maximumBasalScheduleEntries: 24,
        minimumBasalScheduleEntryDuration: 1800,
        providesHistory: true,
        isPatch: false
    )

    init(identifier: String = "fake.tessera.pump", legacyIdentifiers: [String] = []) {
        descriptor = DeviceDescriptor(
            identifier: identifier,
            kind: .pump,
            displayName: "Fake Tessera Pump",
            legacyIdentifiers: legacyIdentifiers
        )
    }

    func emit(_ event: PumpEvent) {
        // A read gives the pump's own state, so an emitted status is what a
        // later read answers. Without this the service's read on attach puts
        // the default back.
        if case let .status(status) = event { statusResult = status }
        continuation?.yield(event)
    }

    func events() -> AsyncStream<PumpEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: PumpEvent.self)
        self.continuation = continuation
        return stream
    }

    func status() -> TesseraKit.PumpStatus { statusResult }
    func capabilities() -> PumpCapabilities? { capabilitiesResult }

    func refresh() -> TesseraKit.PumpStatus? {
        commands.append("refresh")
        continuation?.yield(.readCompleted)
        return statusResult
    }

    func floorBolus(_ amount: InsulinAmount) -> InsulinAmount? { amount }
    func floorBasalRate(_ rate: InsulinRate) -> InsulinRate? { rate }

    func enactBolus(_ amount: InsulinAmount, activation _: BolusActivation) -> DeliveryOutcome {
        commands.append("bolus \(amount.milliunits)")
        return .completed(nil)
    }

    func cancelBolus() -> DeliveryOutcome {
        commands.append("cancelBolus")
        return .completed(nil)
    }

    func enactTempBasal(_ rate: InsulinRate, duration: TimeInterval) -> DeliveryOutcome {
        commands.append("tempBasal \(rate.milliunitsPerHour) \(Int(duration))")
        return .completed(nil)
    }

    func cancelTempBasal() -> DeliveryOutcome {
        commands.append("cancelTempBasal")
        return .completed(nil)
    }

    func suspend() -> DeliveryOutcome {
        commands.append("suspend")
        return .completed(nil)
    }

    func resume() -> DeliveryOutcome {
        commands.append("resume")
        return .completed(nil)
    }

    func syncBasalSchedule(_: [BasalScheduleEntry]) -> DeliveryOutcome { .completed(nil) }
    func syncDeliveryLimits(_: DeliveryLimits) -> DeliveryOutcome { .completed(nil) }
    func setEventFilterStart(_ date: Date?) { filterStarts.append(date) }
    func delete() { deleted = true }
}

actor FakeTesseraLoop: LoopTriggering {
    private(set) var glucoseBatches: [[GlucoseSample]] = []
    private(set) var pumpChanges = 0

    func glucoseDidArrive(_ samples: [GlucoseSample]) { glucoseBatches.append(samples) }
    func pumpDataDidChange() { pumpChanges += 1 }
}

actor FakeTesseraAlerts: DeviceAlertPresenting {
    private(set) var events: [DeviceAlertEvent] = []
    func handle(_ event: DeviceAlertEvent) { events.append(event) }
}

/// The coordinator reaches the condition on its own task. Tests wait for it, and never sleep.
func eventually(
    timeout: TimeInterval = 5,
    _ condition: @Sendable() async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return await condition()
}
