import CoreData
import Foundation
import TesseraKit
import Testing

@testable import Trio

/// A store written by the model before `syncIdentifier`, opened by the model that has it.
@Suite("TesseraGlucoseStore migration", .serialized) struct TesseraGlucoseMigrationTests {
    private let directory: URL
    private let storeURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera.glucose.migration.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storeURL = directory.appendingPathComponent("Trio.sqlite")
    }

    /// The shipped model, loaded fresh: a model that a store already uses cannot be changed.
    private static func currentModel() throws -> NSManagedObjectModel {
        let url = try #require(
            Bundle(for: CoreDataStack.self).url(forResource: "TrioCoreDataPersistentContainer", withExtension: "momd")
        )
        return try #require(NSManagedObjectModel(contentsOf: url))
    }

    /// The shipped model, without the column that this change adds: the previous model.
    private static func previousModel() throws -> NSManagedObjectModel {
        let model = try currentModel()
        for entity in model.entities where entity.name == "GlucoseStored" {
            // Core Data reads a filtered index list as a rename and throws an
            // Objective-C exception, which no test can catch. Clear the list,
            // then put back only the indexes that keep every property they name.
            let kept = entity.indexes.filter { index in
                !index.elements.contains { $0.property?.name == "syncIdentifier" }
            }
            entity.indexes = []
            entity.properties = entity.properties.filter { $0.name != "syncIdentifier" }
            entity.indexes = kept
        }
        return model
    }

    private func open(_ model: NSManagedObjectModel) throws -> NSPersistentStoreCoordinator {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL,
            options: [
                NSMigratePersistentStoresAutomaticallyOption: true,
                NSInferMappingModelAutomaticallyOption: true,
                NSPersistentHistoryTrackingKey: true
            ]
        )
        return coordinator
    }

    private func context(_ coordinator: NSPersistentStoreCoordinator) -> NSManagedObjectContext {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        return context
    }

    private func close(_ coordinator: NSPersistentStoreCoordinator) throws {
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test("A store written by the previous model opens, reads and accepts new readings") func migratesAndStores() async throws {
        defer { cleanUp() }
        let written = Date().addingTimeInterval(-600)

        let before = try open(Self.previousModel())
        let writing = context(before)
        try await writing.perform {
            let row = NSEntityDescription.insertNewObject(forEntityName: "GlucoseStored", into: writing)
            row.setValue(UUID(), forKey: "id")
            row.setValue(written, forKey: "date")
            row.setValue(Int16(142), forKey: "glucose")
            try writing.save()
        }
        try close(before)

        let after = try open(Self.currentModel())
        defer { try? close(after) }
        let coordinator = UncheckedBox(after)
        let store = TesseraGlucoseStore(makeContext: { self.context(coordinator.value) })

        let reading = context(after)
        let held = try await reading.perform {
            try reading.fetch(GlucoseStored.fetchRequest() as NSFetchRequest<GlucoseStored>)
                .map { ($0.glucose, $0.date, $0.syncIdentifier) }
        }
        #expect(held.count == 1)
        #expect(held.first?.0 == 142)
        #expect(held.first?.2 == nil)

        // The row written before has no identifier. Thus its date is what shows that it is already stored.
        let again = try await store.store([GlucoseSample(syncIdentifier: "s1", date: written, milligramsPerDeciliter: 142)])
        #expect(again.isEmpty)

        let fresh = try await store
            .store([GlucoseSample(syncIdentifier: "s2", date: Date().addingTimeInterval(-60), milligramsPerDeciliter: 110)])
        #expect(fresh.count == 1)

        let rows = try await reading.perform {
            try reading.fetch(GlucoseStored.fetchRequest() as NSFetchRequest<GlucoseStored>)
                .map { ($0.glucose, $0.syncIdentifier) }
                .sorted { $0.0 < $1.0 }
        }
        #expect(rows.map(\.0) == [110, 142])
        #expect(rows.map(\.1) == ["s2", nil])
    }
}

/// A Core Data coordinator that goes into a `@Sendable` closure. The test owns it and uses it on one task at a time.
private final class UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
