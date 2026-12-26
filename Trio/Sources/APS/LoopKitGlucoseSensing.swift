import Combine
import Foundation
import LoopKit
import LoopKitUI

/// Reads a LoopKit `CGMManagerUI` through the glucose seam.
///
/// A LoopKit driver pushes its readings to its delegate. `PluginSource`
/// converts them and gives them to `FetchGlucoseManager`, which calls
/// `report`. This is where they enter the seam.
///
/// A LoopKit driver asks for its own deletion and clears its own state, so
/// `delete` keeps the default and does nothing.
final class LoopKitGlucoseSensing: GlucoseSensing {
    private let manager: CGMManagerUI
    private let subject = PassthroughSubject<[BloodGlucose], Never>()

    init(_ manager: CGMManagerUI) {
        self.manager = manager
    }

    var isAttached: Bool { true }

    var readings: AnyPublisher<[BloodGlucose], Never> { subject.eraseToAnyPublisher() }

    func report(_ glucose: [BloodGlucose]) {
        subject.send(glucose)
    }

    var state: GlucoseSensorState {
        GlucoseSensorState(
            display: manager.cgmStatusHighlight.map {
                CgmDisplayState(
                    localizedMessage: $0.localizedMessage,
                    imageName: $0.imageName,
                    status: CgmDisplayStatus.from($0.state)
                )
            },
            progress: manager.cgmLifecycleProgress
        )
    }

    var sampleInterval: TimeInterval { manager.expectedGlucoseSampleInterval }

    var providesHeartbeat: Bool { manager.providesBLEHeartbeat }

    var uploadsReadings: Bool { manager.shouldSyncToRemoteService }

    func setDisplayUnit(_ unit: GlucoseUnits) {
        let loopUnit: LoopUnit = unit == .mgdL ? .milligramsPerDeciliter : .millimolesPerLiter
        debug(.cgm, "\(type(of: manager)) units set to \(loopUnit.unitString)")
        manager.unitDidChange(to: loopUnit)
    }

    /// The driver expects this call on the queue it gives its delegate.
    func refresh() async {
        await withCheckedContinuation { continuation in
            let fetch = { self.manager.fetchNewDataIfNeeded { _ in continuation.resume() } }
            guard let queue = manager.delegateQueue else {
                fetch()
                return
            }
            queue.async(execute: fetch)
        }
    }
}
