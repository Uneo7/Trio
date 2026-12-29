import Foundation
import TesseraKit
import Testing
@testable import Trio

/// Opening "add a sensor" while a sensor runs offers to keep it. A sensor
/// that ended is not one to keep: it gives no more readings, and the offer
/// shows a dead sensor as a live one.
@Suite("The add-a-sensor sheet") struct TesseraSensorSheetTests {
    private let started = Date(timeIntervalSince1970: 1_700_000_000)
    private var ends: Date { started.addingTimeInterval(14 * 24 * 3600) }

    private func info(phase: SensorInfo.Phase = .running) -> SensorInfo {
        SensorInfo(serial: "ABC123", phase: phase, activatedAt: started, expiresAt: ends)
    }

    @Test("A running sensor is offered to keep") func aRunningSensorIsOffered() {
        let running = TesseraSensorSheet.running(info(), at: started.addingTimeInterval(3600))
        #expect(running?.0 == "ABC123")
        #expect(running?.1 == started)
        #expect(running?.2 == ends)
    }

    /// The sensor stopped speaking and kept the phase it last reported.
    @Test("A sensor past its end is not offered, whatever phase it holds") func anEndedSensorIsNotOffered() {
        #expect(TesseraSensorSheet.running(info(), at: ends.addingTimeInterval(600)) == nil)
    }

    @Test("A sensor that named its end is not offered") func aSensorThatNamedItsEndIsNotOffered() {
        #expect(TesseraSensorSheet.running(info(phase: .expired), at: started) == nil)
        #expect(TesseraSensorSheet.running(info(phase: .failed), at: started) == nil)
        #expect(TesseraSensorSheet.running(info(phase: .stopped), at: started) == nil)
    }

    @Test("A sensor that cannot name itself is not offered") func anUnnamedSensorIsNotOffered() {
        #expect(TesseraSensorSheet.running(nil, at: started) == nil)
        #expect(TesseraSensorSheet.running(SensorInfo(phase: .running), at: started) == nil)
    }
}
