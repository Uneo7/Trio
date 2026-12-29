import Foundation
import LoopKit
import TesseraKit
import Testing
@testable import Trio

/// The home screen reads a ring and a tag. A Tessera sensor reports neither:
/// it reports its phase and its dates. These tests cover the one place that
/// turns the second into the first.
@Suite("A Tessera sensor on the home screen") struct TesseraSensorDisplayTests {
    private let started = Date(timeIntervalSince1970: 1_700_000_000)
    private var ends: Date { started.addingTimeInterval(14 * 24 * 3600) }

    private func info(phase: SensorInfo.Phase = .running) -> SensorInfo {
        SensorInfo(serial: "ABC123", phase: phase, activatedAt: started, expiresAt: ends)
    }

    @Test("A sensor halfway through its life fills half the ring") func halfway() {
        let state = TesseraSensorDisplay.state(
            of: info(),
            at: started.addingTimeInterval(7 * 24 * 3600)
        )
        #expect(state.progress?.percentComplete == 0.5)
        #expect(state.progress?.progressState == .normalCGM)
        // The ring says it. A sentence over it says it twice.
        #expect(state.display == nil)
        #expect(state.expiresAt == ends)
    }

    @Test("The ring warns before the end and turns critical near it") func theRingWarnsBeforeTheEnd() {
        let warning = TesseraSensorDisplay.state(of: info(), at: ends.addingTimeInterval(-6 * 3600))
        #expect(warning.progress?.progressState == .warning)
        let critical = TesseraSensorDisplay.state(of: info(), at: ends.addingTimeInterval(-3600))
        #expect(critical.progress?.progressState == .critical)
    }

    /// The sensor stopped speaking and kept the phase it last reported. Read
    /// on its own, that phase says a dead sensor runs.
    @Test("A sensor past its end reads as ended, whatever phase it holds") func pastItsEnd() {
        let state = TesseraSensorDisplay.state(of: info(), at: ends.addingTimeInterval(600))
        #expect(state.progress?.percentComplete == 1)
        #expect(state.progress?.progressState == .critical)
        #expect(state.display?.status == .critical)
        // The text is translated, so the icon is what a test can pin.
        #expect(state.display?.imageName == "exclamationmark.circle")
        #expect(state.display?.localizedMessage.isEmpty == false)
        // No reading will follow to make it visible again.
        #expect(state.display?.alwaysShow == true)
    }

    /// A pause ends by itself and asks the person for nothing. A tag for
    /// each one would have shown 249 times in one night.
    @Test("A pause says nothing on the home screen") func paused() {
        let state = TesseraSensorDisplay.state(
            of: info(phase: .paused),
            at: started.addingTimeInterval(7 * 24 * 3600)
        )
        #expect(state.display == nil)
        #expect(state.progress?.progressState == .normalCGM)
    }

    @Test("A sensor that failed says so rather than that it ended") func failed() {
        let state = TesseraSensorDisplay.state(of: info(phase: .failed), at: started)
        #expect(state.display?.imageName == "xmark.circle")
        #expect(state.progress?.progressState == .critical)
    }

    /// The person waits on the warm-up, so the ring fills with it. A ring
    /// barely off zero for a whole hour says nothing is happening.
    @Test("A warm-up drives the ring and the countdown") func warmup() {
        var warming = info(phase: .warmingUp)
        warming.warmupEndsAt = started.addingTimeInterval(3600)
        let state = TesseraSensorDisplay.state(of: warming, at: started.addingTimeInterval(1800))
        #expect(state.warmupEndsAt == warming.warmupEndsAt)
        #expect(state.display?.isWarmingUp == true)
        #expect(state.progress?.percentComplete == 0.5)
        #expect(state.progress?.progressState == .warning)
    }

    /// A sensor that ended during its warm-up is finished, not warming.
    @Test("A warm-up past the sensor end reads as ended") func warmupPastTheEnd() {
        var warming = info(phase: .warmingUp)
        warming.warmupEndsAt = started.addingTimeInterval(3600)
        let state = TesseraSensorDisplay.state(of: warming, at: ends.addingTimeInterval(60))
        #expect(state.progress?.percentComplete == 1)
        #expect(state.progress?.progressState == .critical)
    }

    @Test("A sensor the app knows nothing about draws nothing") func nothingKnown() {
        let state = TesseraSensorDisplay.state(of: nil, at: started)
        #expect(state.progress == nil)
        #expect(state.display == nil)
        #expect(state.expiresAt == nil)
    }
}
