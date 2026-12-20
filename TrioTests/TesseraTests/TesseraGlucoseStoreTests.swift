import CoreData
import Foundation
import TesseraKit
import Testing

@testable import Trio

@Suite("TesseraGlucoseStore", .serialized) struct TesseraGlucoseStoreTests {
    let stack: CoreDataStack
    let store: TesseraGlucoseStore

    init() async throws {
        let stack = try await CoreDataStack.createForTests()
        self.stack = stack
        store = TesseraGlucoseStore(makeContext: { stack.newTaskContext() })
    }

    private func stored() async throws -> [(date: Date?, glucose: Int16, direction: String?, isManual: Bool)] {
        let context = stack.newTaskContext()
        return try await context.perform {
            let request = GlucoseStored.fetchRequest() as NSFetchRequest<GlucoseStored>
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            return try context.fetch(request).map { ($0.date, $0.glucose, $0.direction, $0.isManual) }
        }
    }

    private func sample(_ id: String, minutesAgo: Double, mgdL: Int = 100, trend: GlucoseTrend? = .flat) -> GlucoseSample {
        GlucoseSample(
            syncIdentifier: id,
            date: Date().addingTimeInterval(-minutesAgo * 60),
            milligramsPerDeciliter: mgdL,
            trend: trend
        )
    }

    @Test("New readings are stored and returned, oldest first") func storesNewSamples() async throws {
        let fresh = try await store.store([sample("g2", minutesAgo: 5), sample("g1", minutesAgo: 10)])
        #expect(fresh.map(\.syncIdentifier) == ["g1", "g2"])
        #expect(try await stored().count == 2)
        #expect(try await stored().first?.direction == "Flat")
    }

    @Test("A reading already stored is not stored again") func deduplicates() async throws {
        let one = sample("g1", minutesAgo: 5)
        _ = try await store.store([one])
        let again = try await store.store([one, sample("g2", minutesAgo: 1)])
        #expect(again.map(\.syncIdentifier) == ["g2"])
        #expect(try await stored().count == 2)
    }

    @Test("A reading that the sensor dates again is not stored two times") func deduplicatesOnSyncIdentifier() async throws {
        _ = try await store.store([sample("g1", minutesAgo: 5)])
        let again = try await store.store([sample("g1", minutesAgo: 20)])
        #expect(again.isEmpty)
        #expect(try await stored().count == 1)
    }

    @Test("A reading dated ahead of the clock is dropped") func dropsFutureReadings() async throws {
        let fresh = try await store.store([sample("g1", minutesAgo: -30)])
        #expect(fresh.isEmpty)
        #expect(try await stored().isEmpty)
    }

    @Test("A reading below the sensor floor is raised to it") func clampsLowReadings() async throws {
        _ = try await store.store([sample("g1", minutesAgo: 5, mgdL: 12)])
        #expect(try await stored().first?.glucose == 39)
    }

    @Test("A manual reading is marked as one") func manualReading() async throws {
        let manual = GlucoseSample(
            syncIdentifier: "m1",
            date: Date().addingTimeInterval(-60),
            milligramsPerDeciliter: 120,
            source: .manual
        )
        _ = try await store.store([manual])
        #expect(try await stored().first?.isManual == true)
        #expect(try await stored().first?.direction == nil)
    }

    @Test("The newest stored reading is the filter date") func latestSampleDate() async throws {
        #expect(await store.latestSampleDate() == nil)
        let newest = sample("g2", minutesAgo: 1)
        _ = try await store.store([sample("g1", minutesAgo: 20), newest])
        let latest = try #require(await store.latestSampleDate())
        #expect(abs(latest.timeIntervalSince(newest.date)) < 1)
    }

    @Test("Every trend maps to a direction Trio knows") func trendMapping() {
        let expected: [GlucoseTrend: String] = [
            .risingQuickly: "DoubleUp",
            .rising: "SingleUp",
            .risingSlowly: "FortyFiveUp",
            .flat: "Flat",
            .fallingSlowly: "FortyFiveDown",
            .falling: "SingleDown",
            .fallingQuickly: "DoubleDown"
        ]
        for trend in GlucoseTrend.allCases {
            #expect(TesseraGlucoseStore.direction(of: trend) == expected[trend])
            #expect(BloodGlucose.Direction(rawValue: TesseraGlucoseStore.direction(of: trend)) != nil)
        }
    }

    @Test("An empty batch stores nothing") func emptyBatch() async throws {
        #expect(try await store.store([]).isEmpty)
    }
}
