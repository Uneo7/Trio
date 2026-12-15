import CoreData
import Foundation
import Testing

@testable import Trio

/// `historyLabel` reads the stored raw type, which is `PumpEventStored.EventType`
/// and not the Nightscout spelling. A type without a case of its own falls back
/// to "Pump event", which tells the user nothing.
@Suite("Pump Event History Label Tests", .serialized) struct PumpEventHistoryLabelTests {
    private let coreDataStack: CoreDataStack
    private let context: NSManagedObjectContext

    init() async throws {
        coreDataStack = try await CoreDataStack.createForTests()
        context = coreDataStack.newTaskContext()
    }

    private func event(_ type: PumpEventStored.EventType, note: String? = nil) -> PumpEventStored {
        let stored = PumpEventStored(context: context)
        stored.id = UUID().uuidString
        stored.timestamp = Date()
        stored.type = type.rawValue
        stored.note = note
        return stored
    }

    @Test("Every type this adapter stores has a name of its own") func storedTypesAreNamed() {
        for type: PumpEventStored.EventType in [
            .pumpSuspend,
            .pumpResume,
            .pumpBattery,
            .rewind,
            .prime,
            .siteChange
        ] {
            let label = event(type).historyLabel
            #expect(label != "Pump event", "\(type.rawValue) has no label of its own")
            #expect(label != type.rawValue, "\(type.rawValue) is shown as its raw value")
        }
    }

    @Test("A site change reads the same whichever spelling stored it") func bothSiteChangesRead() {
        #expect(event(.siteChange).historyLabel == event(.nsSiteChange).historyLabel)
    }

    @Test("An alarm is called by its own name") func alarmUsesItsNote() {
        #expect(event(.pumpAlarm, note: "Occlusion").historyLabel == "Occlusion")
        #expect(event(.pumpAlarm).historyLabel != "Occlusion")
    }
}
