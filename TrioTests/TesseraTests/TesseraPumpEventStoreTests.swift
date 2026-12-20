import CoreData
import Foundation
import TesseraKit
import Testing

@testable import Trio

@Suite("TesseraPumpEventStore", .serialized) struct TesseraPumpEventStoreTests {
    let stack: CoreDataStack
    let store: TesseraPumpEventStore

    init() async throws {
        let stack = try await CoreDataStack.createForTests()
        self.stack = stack
        store = TesseraPumpEventStore(
            makeContext: { stack.newTaskContext() },
            insulinSnapshot: { TesseraInsulinSnapshot(insulinType: "lyumjev", actionDuration: 10, peakTime: 55) }
        )
    }

    /// Core Data rows are not Sendable. This type reads them on the context that owns them.
    struct Row {
        var id: String?
        var type: String?
        var isMutable = false
        var isUploadedToNS = false
        var note: String?
        var insulinType: String?
        var actionDuration: NSDecimalNumber?
        var peakTime: NSDecimalNumber?
        var hasBolus = false
        var amount: NSDecimalNumber?
        var programmedAmount: NSDecimalNumber?
        var isSMB = false
        var isProgrammedByPumpUI = false
        var hasTempBasal = false
        var rate: NSDecimalNumber?
        var duration: Int16?
        var startDate: Date?
        var endDate: Date?
        var deliveredUnits: NSDecimalNumber?
        var isScheduledBasal = false

        init(_ event: PumpEventStored) {
            id = event.id
            type = event.type
            isMutable = event.isMutable
            isUploadedToNS = event.isUploadedToNS
            note = event.note
            insulinType = event.insulinType
            actionDuration = event.actionDuration
            peakTime = event.peakTime
            if let bolus = event.bolus {
                hasBolus = true
                amount = bolus.amount
                programmedAmount = bolus.programmedAmount
                isSMB = bolus.isSMB
                isProgrammedByPumpUI = bolus.isProgrammedByPumpUI
            }
            if let temp = event.tempBasal {
                hasTempBasal = true
                rate = temp.rate
                duration = temp.duration
                startDate = temp.startDate
                endDate = temp.endDate
                deliveredUnits = temp.deliveredUnits
                isScheduledBasal = temp.isScheduledBasal
            }
        }
    }

    private func rows() async throws -> [Row] {
        let context = stack.newTaskContext()
        return try await context.perform {
            let request = PumpEventStored.fetchRequest() as NSFetchRequest<PumpEventStored>
            request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
            return try context.fetch(request).map(Row.init)
        }
    }

    private func row(_ identifier: String) async throws -> Row? {
        let context = stack.newTaskContext()
        return try await context.perform {
            let request = PumpEventStored.fetchRequest() as NSFetchRequest<PumpEventStored>
            request.predicate = NSPredicate(format: "syncIdentifier == %@", identifier)
            return try context.fetch(request).first.map(Row.init)
        }
    }

    @Test("A bolus becomes one row with its programmed and delivered amounts") func bolusInserted() async throws {
        let start = Date().addingTimeInterval(-60)
        let result = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "b1",
                kind: .bolus(requested: .init(milliunits: 2500), delivered: .init(milliunits: 2500), automatic: true),
                startDate: start,
                origin: .app
            )
        ], withdrawn: [])

        #expect(result.inserted == 1)
        let stored = try #require(try await row("b1"))
        #expect(stored.type == PumpEventStored.EventType.bolus.rawValue)
        #expect(stored.insulinType == "lyumjev")
        #expect(stored.actionDuration == 10 as NSDecimalNumber)
        #expect(stored.peakTime == 55 as NSDecimalNumber)
        #expect(stored.amount == 2.5 as NSDecimalNumber)
        #expect(stored.programmedAmount == 2.5 as NSDecimalNumber)
        #expect(stored.isSMB)
        #expect(stored.isProgrammedByPumpUI == false)
    }

    @Test("A bolus still running stands at what was asked for, then closes at what went in") func bolusClosesInPlace() async throws {
        let start = Date().addingTimeInterval(-120)
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "b2",
                kind: .bolus(requested: .init(milliunits: 3000), delivered: .zero, automatic: false),
                startDate: start,
                isMutable: true
            )
        ], withdrawn: [])

        var stored = try #require(try await row("b2"))
        #expect(stored.isMutable)
        #expect(stored.amount == 3 as NSDecimalNumber)

        let result = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "b2",
                kind: .bolus(requested: .init(milliunits: 3000), delivered: .init(milliunits: 1250), automatic: false),
                startDate: start,
                isMutable: false
            )
        ], withdrawn: [])

        #expect(result.updated == 1)
        #expect(result.inserted == 0)
        #expect(try await rows().count == 1)
        stored = try #require(try await row("b2"))
        #expect(stored.isMutable == false)
        #expect(stored.amount == 1.25 as NSDecimalNumber)
        #expect(stored.programmedAmount == 3 as NSDecimalNumber)
    }

    @Test("A settled row never changes, however often the pump reports it") func settledRowIsFinal() async throws {
        let start = Date().addingTimeInterval(-300)
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "b3",
                kind: .bolus(requested: .init(milliunits: 1000), delivered: .init(milliunits: 1000), automatic: false),
                startDate: start
            )
        ], withdrawn: [])

        let result = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "b3",
                kind: .bolus(requested: .init(milliunits: 1000), delivered: .init(milliunits: 200), automatic: false),
                startDate: start
            )
        ], withdrawn: [])

        #expect(result.updated == 0)
        let stored = try #require(try await row("b3"))
        #expect(stored.amount == 1 as NSDecimalNumber)
    }

    @Test("A temp basal is closed under its own identity, keeping the insulin it delivered") func tempBasalClosesInPlace() async throws {
        let start = Date().addingTimeInterval(-1800)
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "t1",
                kind: .tempBasal(rate: .init(milliunitsPerHour: 1200), delivered: nil),
                startDate: start,
                duration: 1800,
                isMutable: true,
                origin: .app
            )
        ], withdrawn: [])

        var stored = try #require(try await row("t1"))
        #expect(stored.isMutable)
        #expect(stored.duration == 30)
        #expect(stored.deliveredUnits == 0.6 as NSDecimalNumber)

        let result = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "t1",
                kind: .tempBasal(rate: .init(milliunitsPerHour: 1200), delivered: nil),
                startDate: start,
                duration: 600,
                isMutable: false,
                origin: .app
            )
        ], withdrawn: [])

        #expect(result.updated == 1)
        #expect(try await rows().count == 1)
        stored = try #require(try await row("t1"))
        #expect(stored.isMutable == false)
        #expect(stored.duration == 10)
        #expect(stored.rate == 1.2 as NSDecimalNumber)
        #expect(stored.endDate == start.addingTimeInterval(600))
        #expect(stored.deliveredUnits == 0.2 as NSDecimalNumber)
        #expect(stored.isScheduledBasal == false)
    }

    @Test("A scheduled basal is stored open-ended") func scheduledBasalIsOpenEnded() async throws {
        let start = Date().addingTimeInterval(-900)
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "s1",
                kind: .scheduledBasal(rate: .init(milliunitsPerHour: 800)),
                startDate: start,
                duration: nil,
                origin: .pump
            )
        ], withdrawn: [])

        let stored = try #require(try await row("s1"))
        #expect(stored.isScheduledBasal)
        #expect(stored.duration == 0)
        #expect(stored.startDate == stored.endDate)
        #expect(stored.deliveredUnits == nil)
    }

    @Test("A temp basal with no reported end is stored open-ended, not as a zero span") func tempBasalWithoutEnd() async throws {
        let start = Date().addingTimeInterval(-600)
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "t2",
                kind: .tempBasal(rate: .init(milliunitsPerHour: 500), delivered: nil),
                startDate: start,
                duration: nil,
                isMutable: true
            )
        ], withdrawn: [])

        let stored = try #require(try await row("t2"))
        #expect(stored.duration == 0)
        #expect(stored.deliveredUnits == nil)
        #expect(stored.isScheduledBasal == false)
    }

    @Test("An extended bolus over a span is stored as the span it delivers over") func extendedBolusWithSpan() async throws {
        let start = Date().addingTimeInterval(-3600)
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "e1",
                kind: .extendedBolus(requested: .init(milliunits: 2000), delivered: .init(milliunits: 2000)),
                startDate: start,
                duration: 3600
            )
        ], withdrawn: [])

        let stored = try #require(try await row("e1"))
        #expect(stored.type == PumpEventStored.EventType.tempBasal.rawValue)
        #expect(stored.rate == 2 as NSDecimalNumber)
        #expect(stored.duration == 60)
        #expect(stored.hasBolus == false)
    }

    @Test("An extended bolus with no span is a bolus") func extendedBolusWithoutSpan() async throws {
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "e2",
                kind: .extendedBolus(requested: .init(milliunits: 500), delivered: .init(milliunits: 500)),
                startDate: Date().addingTimeInterval(-60)
            )
        ], withdrawn: [])

        let stored = try #require(try await row("e2"))
        #expect(stored.type == PumpEventStored.EventType.bolus.rawValue)
        #expect(stored.amount == 0.5 as NSDecimalNumber)
    }

    @Test("Suspend, resume, rewind, prime and a replacement each get their own row") func otherKinds() async throws {
        let start = Date().addingTimeInterval(-600)
        let kinds: [(String, DoseEvent.Kind, PumpEventStored.EventType)] = [
            ("k1", .suspend, .pumpSuspend),
            ("k2", .resume, .pumpResume),
            ("k3", .rewind, .rewind),
            ("k4", .prime, .prime),
            ("k5", .replacement(.cannula), .siteChange)
        ]
        let doses = kinds.map { DoseEvent(syncIdentifier: $0.0, kind: $0.1, startDate: start) }
        let result = try await store.reconcile(doses, withdrawn: [])

        #expect(result.inserted == 5)
        for (identifier, _, type) in kinds {
            let stored = try #require(try await row(identifier))
            #expect(stored.type == type.rawValue)
            #expect(stored.hasBolus == false)
            #expect(stored.hasTempBasal == false)
        }
    }

    @Test("A withdrawn record is deleted, and an uploaded one is named for deletion upstream") func withdrawal() async throws {
        let start = Date().addingTimeInterval(-600)
        _ = try await store.reconcile([
            DoseEvent(syncIdentifier: "w1", kind: .suspend, startDate: start),
            DoseEvent(syncIdentifier: "w2", kind: .resume, startDate: start.addingTimeInterval(60))
        ], withdrawn: [])

        let context = stack.newTaskContext()
        let uploadedId: String = try await context.perform {
            let request = PumpEventStored.fetchRequest() as NSFetchRequest<PumpEventStored>
            request.predicate = NSPredicate(format: "syncIdentifier == %@", "w1")
            let event = try #require(try context.fetch(request).first)
            event.isUploadedToNS = true
            try context.save()
            return try #require(event.id)
        }

        let result = try await store.reconcile([], withdrawn: ["w1", "w2"])
        #expect(result.withdrawnRemoteIdentifiers == [uploadedId])
        #expect(try await rows().isEmpty)
    }

    @Test("A changed value on an uploaded row sends it to Nightscout again") func uploadFlagResets() async throws {
        let start = Date().addingTimeInterval(-600)
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "u1",
                kind: .bolus(requested: .init(milliunits: 1000), delivered: .zero, automatic: false),
                startDate: start,
                isMutable: true
            )
        ], withdrawn: [])

        let context = stack.newTaskContext()
        try await context.perform {
            let request = PumpEventStored.fetchRequest() as NSFetchRequest<PumpEventStored>
            request.predicate = NSPredicate(format: "syncIdentifier == %@", "u1")
            try #require(try context.fetch(request).first).isUploadedToNS = true
            try context.save()
        }

        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "u1",
                kind: .bolus(requested: .init(milliunits: 1000), delivered: .init(milliunits: 900), automatic: false),
                startDate: start,
                isMutable: false
            )
        ], withdrawn: [])

        let stored = try #require(try await row("u1"))
        #expect(stored.isUploadedToNS == false)
    }

    @Test("An empty identifier gets one of its own instead of a shared identity") func emptyIdentifier() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let dose = DoseEvent(
            syncIdentifier: "",
            kind: .bolus(requested: .init(milliunits: 100), delivered: .init(milliunits: 100), automatic: false),
            startDate: start
        )
        let other = DoseEvent(
            syncIdentifier: "",
            kind: .bolus(requested: .init(milliunits: 200), delivered: .init(milliunits: 200), automatic: false),
            startDate: start.addingTimeInterval(300)
        )

        let first = try await store.reconcile([dose, other], withdrawn: [])
        #expect(first.inserted == 2)

        let second = try await store.reconcile([dose, other], withdrawn: [])
        #expect(second.inserted == 0)
        #expect(try await rows().count == 2)
    }

    @Test("The stored-through date ignores a record that may still change") func latestEventDate() async throws {
        let settled = Date().addingTimeInterval(-3600)
        let mutable = Date().addingTimeInterval(-60)
        _ = try await store.reconcile([
            DoseEvent(syncIdentifier: "l1", kind: .suspend, startDate: settled),
            DoseEvent(
                syncIdentifier: "l2",
                kind: .bolus(requested: .init(milliunits: 100), delivered: .zero, automatic: false),
                startDate: mutable,
                isMutable: true
            )
        ], withdrawn: [])

        let latest = try #require(await store.latestEventDate())
        #expect(abs(latest.timeIntervalSince(settled)) < 1)
    }

    @Test("Nothing to reconcile touches nothing") func emptyBatch() async throws {
        let result = try await store.reconcile([], withdrawn: [])
        #expect(result == DoseReconciliation())
        #expect(try await rows().isEmpty)
    }

    @Test("A pump status is stored once per change of delivery state") func pumpStatus() async throws {
        await store.record(TesseraKit.PumpStatus(mode: .running))
        await store.record(TesseraKit.PumpStatus(mode: .running, reservoir: .init(milliunits: 50000)))
        await store.record(TesseraKit.PumpStatus(mode: .suspended))

        let context = stack.newTaskContext()
        let states: [String?] = try await context.perform {
            let request = PumpStatusStored.fetchRequest() as NSFetchRequest<PumpStatusStored>
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            return try context.fetch(request).map(\.basalDeliveryState)
        }
        #expect(states == ["active", "suspended"])
    }

    @Test("Every status is reported, and not only a change of delivery state") func statusReports() async throws {
        let reports = Collected<TesseraStatusReport>()
        let stack = self.stack
        let store = TesseraPumpEventStore(
            makeContext: { stack.newTaskContext() },
            onStatus: { report in reports.append(report) }
        )

        await store.record(TesseraKit.PumpStatus(mode: .running, reservoir: .init(milliunits: 50000), batteryPercent: 80))
        await store.record(TesseraKit.PumpStatus(mode: .running, reservoir: .init(milliunits: 40000), batteryPercent: 70))

        #expect(reports.values.map(\.reservoir) == [50, 40])
        #expect(reports.values.map(\.batteryPercent) == [80, 70])
    }

    @Test("Every pump mode maps to a delivery state") func deliveryStates() {
        #expect(TesseraPumpEventStore.deliveryState(of: .init(mode: .running)) == .active)
        #expect(TesseraPumpEventStore.deliveryState(of: .init(mode: .suspended)) == .suspended)
        #expect(TesseraPumpEventStore.deliveryState(of: .init(mode: .off)) == .inactive)
        #expect(TesseraPumpEventStore.deliveryState(of: .init(mode: .unknown)) == .unknown)
    }

    @Test("A record the pump keeps and Trio has no row for is kept as a dated note") func noteKinds() async throws {
        let start = Date().addingTimeInterval(-600)
        let clockLeft = Date(timeIntervalSince1970: 1_700_000_000)
        let kinds: [(String, DoseEvent.Kind)] = [
            ("n1", .dailyTotal(delivered: .init(milliunits: 42500))),
            ("n2", .clockChanged(from: clockLeft)),
            ("n3", .basalProfileChanged),
            ("n4", .limitChanged(.maximumBolus(.init(milliunits: 10000), previous: .init(milliunits: 8000)))),
            ("n5", .limitChanged(.maximumBasalRate(.init(milliunitsPerHour: 3000), previous: nil))),
            ("n6", .limitChanged(.bolusStep(.init(milliunits: 50)))),
            ("n7", .alarmCleared(code: 12))
        ]
        let doses = kinds.map { DoseEvent(syncIdentifier: $0.0, kind: $0.1, startDate: start) }
        let result = try await store.reconcile(doses, withdrawn: [])

        #expect(result.inserted == kinds.count)
        for (identifier, kind) in kinds {
            let stored = try #require(try await row(identifier))
            #expect(stored.type == PumpEventStored.EventType.nsNote.rawValue)
            #expect(stored.hasBolus == false)
            #expect(stored.hasTempBasal == false)
            #expect(stored.note == TesseraPumpEventStore.note(of: kind))
            #expect(stored.note?.isEmpty == false)
        }
    }

    @Test("Each note names what the pump did") func noteText() {
        // A note is read by a person, so its numbers follow the reader's locale.
        let total = TesseraPumpEventStore.note(of: .dailyTotal(delivered: .init(milliunits: 42500)))
        #expect(total?.contains(Decimal(42.5).formatted()) == true)
        let maximumBolus = TesseraPumpEventStore.note(
            of: .limitChanged(.maximumBolus(.init(milliunits: 10000), previous: nil))
        )
        #expect(maximumBolus?.contains(Decimal(10).formatted()) == true)
        let step = TesseraPumpEventStore.note(of: .limitChanged(.bolusStep(.init(milliunits: 50))))
        #expect(step?.contains(Decimal(string: "0.05")!.formatted()) == true)
        #expect(TesseraPumpEventStore.note(of: .alarmCleared(code: nil))?.isEmpty == false)
        #expect(TesseraPumpEventStore.note(of: .suspend) == nil)
    }

    @Test("The pump's own daily total is not written to Trio's own total") func dailyTotalStaysOutOfTDD() async throws {
        _ = try await store.reconcile([
            DoseEvent(
                syncIdentifier: "t1",
                kind: .dailyTotal(delivered: .init(milliunits: 42500)),
                startDate: Date().addingTimeInterval(-3600)
            )
        ], withdrawn: [])

        let context = stack.newTaskContext()
        let totals: Int = try await context.perform {
            let request = TDDStored.fetchRequest() as NSFetchRequest<TDDStored>
            return try context.count(for: request)
        }
        #expect(totals == 0)
    }
}

/// `onStatus` is called off the test's own isolation.
final class Collected<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    var values: [Value] {
        lock.withLock { stored }
    }

    func append(_ value: Value) {
        lock.withLock { stored.append(value) }
    }
}
