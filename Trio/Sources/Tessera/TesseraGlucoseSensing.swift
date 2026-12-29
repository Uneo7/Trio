import Combine
import Foundation
import TesseraKit

/// Takes the readings a Tessera sensor gives and hands them to the app.
///
/// The samples do not go to storage here. They go through the glucose seam,
/// where the app smooths them, stores them and runs the loop, so a Tessera
/// sensor and a LoopKit one take the same path.
final class TesseraReadingRelay: GlucoseStoring {
    /// Read when a reading arrives, not when this is built: the seam and the
    /// service each hold the other, and a build that resolved both here would
    /// never finish.
    private let subject: @Sendable() -> PassthroughSubject<[BloodGlucose], Never>?
    private let latest: @Sendable() async -> Date?

    init(
        subject: @escaping @Sendable() -> PassthroughSubject<[BloodGlucose], Never>?,
        latest: @escaping @Sendable() async -> Date?
    ) {
        self.subject = subject
        self.latest = latest
    }

    /// Every reading goes to the app, flagged or not. What is fit to dose on
    /// is the app's call, as it is for a LoopKit driver: a reading held back
    /// here is a reading the person never sees.
    func store(_ samples: [GlucoseSample]) async throws -> [GlucoseSample] {
        guard !samples.isEmpty else { return [] }
        guard let subject = subject() else {
            warning(.cgm, "tessera glucose: no glucose seam listens, \(samples.count) reading(s) are lost")
            return []
        }
        info(.cgm, "tessera glucose: \(samples.count) reading(s) go to the app")
        subject.send(samples.map(BloodGlucose.init))
        return samples
    }

    func latestSampleDate() async -> Date? { await latest() }
}

/// The Tessera sensor, as the app's glucose seam sees it.
final class TesseraGlucoseSensing: GlucoseSensing, @unchecked Sendable {
    private let service: @Sendable() -> TesseraSensorService?
    let subject = PassthroughSubject<[BloodGlucose], Never>()

    private let lock = NSLock()
    private var _attached: TesseraSensorService.Attachment?
    private var _sensorInfo: SensorInfo?

    /// What the service last reported about the sensor it runs. Written on
    /// the service's actor and read wherever the app asks.
    private var attached: TesseraSensorService.Attachment? { lock.withLock { _attached } }

    init(service: @escaping @Sendable() -> TesseraSensorService?) {
        self.service = service
    }

    func setAttachment(_ attachment: TesseraSensorService.Attachment?) {
        lock.withLock {
            _attached = attachment
            guard attachment == nil else { return }
            _sensorInfo = nil
        }
    }

    /// What the sensor last said about itself. The driver reports it, and
    /// the home screen reads it on its own clock.
    func setSensorInfo(_ info: SensorInfo?) {
        lock.withLock { _sensorInfo = info }
    }

    var sensorInfo: SensorInfo? { lock.withLock { _sensorInfo } }

    var isAttached: Bool { attached != nil }

    var readings: AnyPublisher<[BloodGlucose], Never> { subject.eraseToAnyPublisher() }

    var state: GlucoseSensorState { TesseraSensorDisplay.state(of: sensorInfo, at: Date()) }

    var sampleInterval: TimeInterval { attached?.sampleInterval ?? 300 }

    var providesHeartbeat: Bool { attached?.providesHeartbeat ?? false }

    /// The app uploads what it stores. The driver talks to no service.
    var uploadsReadings: Bool { false }

    /// The sensor reports mg/dL, and the app converts at the display edge.
    func setDisplayUnit(_: GlucoseUnits) {}

    func refresh() async {
        await service()?.refresh()
    }

    func delete() async {
        await service()?.detach()
    }
}

private extension BloodGlucose {
    init(_ sample: GlucoseSample) {
        let value = sample.milligramsPerDeciliter
        self.init(
            id: sample.syncIdentifier,
            sgv: value,
            direction: sample.trend.map(BloodGlucose.Direction.init),
            date: Decimal(Int(sample.date.timeIntervalSince1970 * 1000)),
            dateString: sample.date,
            unfiltered: Decimal(value),
            filtered: nil,
            noise: nil,
            glucose: value,
            type: "sgv"
        )
    }
}

private extension BloodGlucose.Direction {
    init(_ trend: GlucoseTrend) {
        switch trend {
        case .risingQuickly: self = .doubleUp
        case .rising: self = .singleUp
        case .risingSlowly: self = .fortyFiveUp
        case .flat: self = .flat
        case .fallingSlowly: self = .fortyFiveDown
        case .falling: self = .singleDown
        case .fallingQuickly: self = .doubleDown
        }
    }
}
