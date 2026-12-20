import CoreData
import Foundation
import TesseraKit

/// `GlucoseStored` has no sync identifier, so this store matches on the date, as `BaseGlucoseStorage` does.
/// A device that changes the date of a reading can store that reading twice.
final class TesseraGlucoseStore: GlucoseStoring {
    /// mg/dL. This is the Libre and Dexcom floor. Below it, oref drops the reading and the loop has no glucose.
    static let minimumGlucose = 39
    static let dedupeWindow: TimeInterval = 1

    private let makeContext: @Sendable () -> NSManagedObjectContext
    private let didChange: @Sendable () -> Void

    init(
        makeContext: @escaping @Sendable () -> NSManagedObjectContext = { CoreDataStack.shared.newTaskContext() },
        didChange: @escaping @Sendable () -> Void = {}
    ) {
        self.makeContext = makeContext
        self.didChange = didChange
    }

    func store(_ samples: [GlucoseSample]) async throws -> [GlucoseSample] {
        let now = Date()
        let candidates = samples
            .filter { $0.date <= now }
            .sorted { $0.date < $1.date }
        guard !candidates.isEmpty else { return [] }

        let context = makeContext()
        context.name = "tesseraStoreGlucose"
        let stored: [GlucoseSample] = try await context.perform {
            let request = GlucoseStored.fetchRequest() as NSFetchRequest<GlucoseStored>
            request.predicate = NSPredicate(
                format: "date >= %@ AND date <= %@",
                (candidates[0].date - Self.dedupeWindow) as NSDate,
                (candidates[candidates.count - 1].date + Self.dedupeWindow) as NSDate
            )
            var taken = try context.fetch(request).compactMap(\.date)

            var fresh: [GlucoseSample] = []
            for sample in candidates {
                guard !taken.contains(where: { abs($0.timeIntervalSince(sample.date)) <= Self.dedupeWindow })
                else { continue }
                taken.append(sample.date)
                let row = GlucoseStored(context: context)
                row.id = UUID()
                row.date = sample.date
                row.glucose = Int16(clamping: max(sample.milligramsPerDeciliter, Self.minimumGlucose))
                row.direction = sample.trend.map(Self.direction(of:))
                row.isManual = sample.source == .manual
                row.isUploadedToNS = false
                row.isUploadedToHealth = false
                row.isUploadedToTidepool = false
                fresh.append(sample)
            }

            guard context.hasChanges else { return fresh }
            do {
                try context.save()
            } catch let error as NSError {
                context.rollback()
                warning(.storage, "Storing glucose failed", error: error)
                throw error
            }
            return fresh
        }

        if !stored.isEmpty { didChange() }
        return stored
    }

    func latestSampleDate() async -> Date? {
        let context = makeContext()
        context.name = "tesseraLatestGlucoseDate"
        return await context.perform {
            let request = GlucoseStored.fetchRequest() as NSFetchRequest<GlucoseStored>
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            request.fetchLimit = 1
            return (try? context.fetch(request))?.first?.date
        }
    }

    static func direction(of trend: GlucoseTrend) -> String {
        switch trend {
        case .risingQuickly: return BloodGlucose.Direction.doubleUp.rawValue
        case .rising: return BloodGlucose.Direction.singleUp.rawValue
        case .risingSlowly: return BloodGlucose.Direction.fortyFiveUp.rawValue
        case .flat: return BloodGlucose.Direction.flat.rawValue
        case .fallingSlowly: return BloodGlucose.Direction.fortyFiveDown.rawValue
        case .falling: return BloodGlucose.Direction.singleDown.rawValue
        case .fallingQuickly: return BloodGlucose.Direction.doubleDown.rawValue
        }
    }
}
