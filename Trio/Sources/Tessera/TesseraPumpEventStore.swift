import CoreData
import Foundation
import TesseraKit

/// TesseraKit carries no insulin type. The store writes these values when it inserts the row.
/// It does not change them again.
struct TesseraInsulinSnapshot: Sendable {
    var insulinType: String?
    var actionDuration: Decimal?
    var peakTime: Decimal?

    init(insulinType: String? = nil, actionDuration: Decimal? = nil, peakTime: Decimal? = nil) {
        self.insulinType = insulinType
        self.actionDuration = actionDuration
        self.peakTime = peakTime
    }

    /// The app owns the insulin type. The insulin curve in the settings is the only source.
    init(curve: InsulinCurve, actionDuration: Decimal?, peakTime: Decimal?) {
        self.init(
            insulinType: TesseraInsulinSnapshot.insulinType(for: curve),
            actionDuration: actionDuration,
            peakTime: peakTime
        )
    }

    /// The reverse of `SettingsManager.updateInsulinCurve`. A bilinear curve names no insulin.
    static func insulinType(for curve: InsulinCurve) -> String? {
        switch curve {
        case .rapidActing: return "novolog"
        case .ultraRapid: return "fiasp"
        case .bilinear: return nil
        }
    }
}

/// The Tessera path and the LoopKit path meet on `PumpEventStored` and nowhere else.
final class TesseraPumpEventStore: PumpEventStoring {
    private let makeContext: @Sendable() -> NSManagedObjectContext
    private let insulinSnapshot: @Sendable() -> TesseraInsulinSnapshot
    private let didChange: @Sendable() -> Void
    private let onStatus: @Sendable(TesseraStatusReport) -> Void

    init(
        makeContext: @escaping @Sendable() -> NSManagedObjectContext = { CoreDataStack.shared.newTaskContext() },
        insulinSnapshot: @escaping @Sendable() -> TesseraInsulinSnapshot = { TesseraInsulinSnapshot() },
        didChange: @escaping @Sendable() -> Void = {},
        onStatus: @escaping @Sendable(TesseraStatusReport) -> Void = { _ in }
    ) {
        self.makeContext = makeContext
        self.insulinSnapshot = insulinSnapshot
        self.didChange = didChange
        self.onStatus = onStatus
    }

    func reconcile(_ doses: [DoseEvent], withdrawn: [String]) async throws -> DoseReconciliation {
        guard !doses.isEmpty || !withdrawn.isEmpty else { return DoseReconciliation() }
        let snapshot = insulinSnapshot()
        let context = makeContext()
        context.name = "tesseraReconcilePumpEvents"
        context.mergePolicy = NSMergeByPropertyStoreTrumpMergePolicy

        let result: DoseReconciliation = try await context.perform {
            var reconciliation = DoseReconciliation()
            let identities = doses.map(Self.identity(of:))

            let request = PumpEventStored.fetchRequest() as NSFetchRequest<PumpEventStored>
            request.predicate = NSPredicate(format: "syncIdentifier IN %@", identities + withdrawn)
            request.relationshipKeyPathsForPrefetching = ["bolus", "tempBasal"]
            var rows = Dictionary(
                try context.fetch(request).compactMap { row in row.syncIdentifier.map { ($0, row) } },
                uniquingKeysWith: { first, _ in first }
            )

            for (dose, identity) in zip(doses, identities) {
                if let row = rows[identity] {
                    // The pump can report a settled dose again. A second read must not change it.
                    guard row.isMutable else { continue }
                    Self.update(row, with: dose)
                    reconciliation.updated += 1
                    continue
                }
                guard let row = Self.insert(dose, identity: identity, snapshot: snapshot, into: context) else { continue }
                rows[identity] = row
                reconciliation.inserted += 1
            }

            for identifier in withdrawn {
                guard let row = rows.removeValue(forKey: identifier) else { continue }
                if row.isUploadedToNS, let id = row.id {
                    reconciliation.withdrawnRemoteIdentifiers.append(id)
                }
                context.delete(row)
            }

            guard context.hasChanges else { return reconciliation }
            do {
                try context.save()
            } catch let error as NSError {
                context.rollback()
                warning(.storage, "Reconciling pump events failed", error: error)
                throw error
            }
            return reconciliation
        }

        // The insulin the loop counts comes from these rows, so the count of
        // each kind is stated on every read.
        info(
            .pump,
            """
            tessera history: \(doses.count) dose(s) read, \(result.inserted) new, \(result.updated) updated,             \(result.withdrawnRemoteIdentifiers.count) withdrawn
            """
        )
        if result.inserted > 0 || result.updated > 0 || !result.withdrawnRemoteIdentifiers.isEmpty {
            didChange()
        }
        return result
    }

    func latestEventDate() async -> Date? {
        let context = makeContext()
        context.name = "tesseraLatestPumpEventDate"
        return await context.perform {
            let request = PumpEventStored.fetchRequest() as NSFetchRequest<PumpEventStored>
            request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "isMutable == NO")
            return (try? context.fetch(request))?.first?.timestamp
        }
    }

    func record(_ status: TesseraKit.PumpStatus) async {
        let state = Self.deliveryState(of: status)
        let context = makeContext()
        context.name = "tesseraPumpStatus"
        await context.perform {
            do {
                if let last = try context.fetch(PumpStatusStored.fetchLast()).first, last.deliveryState == state {
                    return
                }
                let stored = PumpStatusStored(context: context)
                stored.date = Date()
                stored.basalDeliveryState = state.rawValue
                try context.save()
            } catch {
                context.rollback()
                warning(.storage, "Saving pump status failed", error: error)
            }
        }
        let report = TesseraStatusReport(status)
        debug(
            .pump,
            """
            tessera status: \(state.rawValue), reservoir \(report.reservoir.map { "\($0) U" } ?? "unknown"),             battery \(report.batteryPercent.map { "\($0)%" } ?? "unknown")
            """
        )
        onStatus(report)
    }

    /// An empty identifier would give every record of that kind one shared identity.
    static func identity(of dose: DoseEvent) -> String {
        guard dose.syncIdentifier.isEmpty else { return dose.syncIdentifier }
        return "\(Self.eventType(of: dose.kind).rawValue)-\(Int(dose.startDate.timeIntervalSince1970))"
    }

    static func eventType(of kind: DoseEvent.Kind) -> PumpEventStored.EventType {
        switch kind {
        case .bolus:
            return .bolus
        case .extendedBolus:
            return .bolus
        case .scheduledBasal,
             .tempBasal:
            return .tempBasal
        case .suspend:
            return .pumpSuspend
        case .resume:
            return .pumpResume
        case .rewind:
            return .rewind
        case .prime:
            return .prime
        case let .replacement(part):
            switch part {
            case .reservoir: return .nsInsulinChange
            case .battery: return .pumpBattery
            case .cannula,
                 .infusionSet,
                 .patch: return .siteChange
            }
        case .alarm:
            return .pumpAlarm
        // Trio has no row of its own for these. They carry no insulin, so they are kept as a dated
        // note: the record of what the pump did stays, and nothing reads it as delivery.
        case .alarmCleared,
             .basalProfileChanged,
             .clockChanged,
             .dailyTotal,
             .limitChanged:
            return .nsNote
        }
    }

    /// What a note row says. The pump's own daily total is not Trio's: `TDDStored` holds what Trio
    /// counted from the dose stream, and the two accounts must not be mixed.
    static func note(of kind: DoseEvent.Kind) -> String? {
        switch kind {
        case let .dailyTotal(delivered):
            return String(
                localized: "Pump daily total: \(delivered.units.formatted()) U",
                comment: "Pump event in history"
            )
        case let .clockChanged(from):
            return String(
                localized: "Pump clock changed from \(from.formatted(date: .abbreviated, time: .shortened))",
                comment: "Pump event in history"
            )
        case .basalProfileChanged:
            return String(localized: "Basal profile changed on the pump", comment: "Pump event in history")
        case let .limitChanged(limit):
            switch limit {
            case let .maximumBolus(value, _):
                return String(
                    localized: "Maximum bolus changed to \(value.units.formatted()) U",
                    comment: "Pump event in history"
                )
            case let .maximumBasalRate(value, _):
                return String(
                    localized: "Maximum basal rate changed to \(value.unitsPerHour.formatted()) U/h",
                    comment: "Pump event in history"
                )
            case let .bolusStep(value):
                return String(
                    localized: "Bolus step changed to \(value.units.formatted()) U",
                    comment: "Pump event in history"
                )
            }
        case .alarmCleared:
            return String(localized: "Alarm cleared", comment: "Pump event in history")
        default:
            return nil
        }
    }

    /// Trio has no extended bolus row. Trio stores delivery over a span as an absolute basal row.
    private static func isSpanned(_ kind: DoseEvent.Kind, duration: TimeInterval?) -> Bool {
        if case .extendedBolus = kind { return (duration ?? 0) > 0 }
        return false
    }

    private static func storedType(of dose: DoseEvent) -> PumpEventStored.EventType {
        isSpanned(dose.kind, duration: dose.duration) ? .tempBasal : eventType(of: dose.kind)
    }

    /// A running bolus holds the requested amount. Zero would remove it from insulin on board.
    static func bolusAmount(requested: InsulinAmount, delivered: InsulinAmount, isMutable: Bool) -> Decimal {
        (isMutable && delivered == .zero ? requested : delivered).units
    }

    /// A rate with no duration runs until another record supersedes it. The reader finds its end.
    static func span(start: Date, duration: TimeInterval?) -> (duration: Int16, start: Date, end: Date) {
        guard let duration, duration > 0 else { return (0, start, start) }
        return (Int16(clamping: Int(round(duration / 60))), start, start.addingTimeInterval(duration))
    }

    /// A rate carries no delivered amount. The YpsoPump emulates an absolute temp basal.
    /// Its history has no record of that emulation. This row is the only account of that insulin.
    static func deliveredUnits(rate: InsulinRate, duration: TimeInterval?) -> Decimal? {
        guard let duration, duration > 0 else { return nil }
        return rate.unitsPerHour * Decimal(duration) / 3600
    }

    private static func basalRate(of dose: DoseEvent) -> (rate: InsulinRate, isScheduled: Bool)? {
        switch dose.kind {
        case let .tempBasal(rate, _):
            return (rate, false)
        case let .scheduledBasal(rate):
            return (rate, true)
        case let .extendedBolus(_, delivered):
            guard let duration = dose.duration, duration > 0 else { return nil }
            let perHour = delivered.milliunits * 3600 / Int(duration)
            return (InsulinRate(milliunitsPerHour: perHour), false)
        default:
            return nil
        }
    }

    private static func insert(
        _ dose: DoseEvent,
        identity: String,
        snapshot: TesseraInsulinSnapshot,
        into context: NSManagedObjectContext
    ) -> PumpEventStored? {
        let type = storedType(of: dose)
        let row = PumpEventStored(context: context)
        row.id = UUID().uuidString
        // A record with a date after the clock hides every record that follows it.
        row.timestamp = min(dose.startDate, Date())
        row.type = type.rawValue
        row.syncIdentifier = identity
        row.isMutable = dose.isMutable
        row.note = note(of: dose.kind)
        row.isUploadedToNS = false
        row.isUploadedToHealth = false
        row.isUploadedToTidepool = false
        row.insulinType = snapshot.insulinType
        row.actionDuration = snapshot.actionDuration.map { $0 as NSDecimalNumber }
        row.peakTime = snapshot.peakTime.map { $0 as NSDecimalNumber }

        switch type {
        case .bolus:
            let bolus = BolusStored(context: context)
            bolus.pumpEvent = row
            apply(dose, to: bolus)
        case .tempBasal:
            guard let basal = basalRate(of: dose) else {
                context.delete(row)
                return nil
            }
            let tempBasal = TempBasalStored(context: context)
            tempBasal.pumpEvent = row
            tempBasal.tempType = PumpEventStored.TempType.absolute.rawValue
            apply(dose, rate: basal.rate, isScheduled: basal.isScheduled, to: tempBasal)
        default:
            break
        }
        return row
    }

    private static func update(_ row: PumpEventStored, with dose: DoseEvent) {
        switch storedType(of: dose) {
        case .bolus:
            guard let bolus = row.bolus else { break }
            let previousAmount = bolus.amount
            apply(dose, to: bolus)
            if row.isUploadedToNS, bolus.amount != previousAmount { row.isUploadedToNS = false }
        case .tempBasal:
            guard let tempBasal = row.tempBasal, let basal = basalRate(of: dose) else { break }
            let previousRate = tempBasal.rate
            let previousDuration = tempBasal.duration
            apply(dose, rate: basal.rate, isScheduled: basal.isScheduled, to: tempBasal)
            if row.isUploadedToNS, tempBasal.rate != previousRate || tempBasal.duration != previousDuration {
                row.isUploadedToNS = false
            }
        default:
            break
        }
        row.isMutable = dose.isMutable
    }

    private static func apply(_ dose: DoseEvent, to bolus: BolusStored) {
        let requested: InsulinAmount
        let delivered: InsulinAmount
        var automatic = false
        switch dose.kind {
        case let .bolus(asked, given, isAutomatic):
            requested = asked
            delivered = given
            automatic = isAutomatic
        case let .extendedBolus(asked, given):
            requested = asked
            delivered = given
        default:
            return
        }
        bolus.amount = bolusAmount(requested: requested, delivered: delivered, isMutable: dose.isMutable) as NSDecimalNumber
        bolus.programmedAmount = requested.units as NSDecimalNumber
        bolus.isSMB = automatic
        bolus.isExternal = false
        bolus.isProgrammedByPumpUI = dose.origin == .pump
    }

    private static func apply(_ dose: DoseEvent, rate: InsulinRate, isScheduled: Bool, to tempBasal: TempBasalStored) {
        // A scheduled basal is a rate the pump asserts. It is not a span of delivery.
        let measured = isScheduled ? nil : dose.duration
        let span = span(start: dose.startDate, duration: measured)
        tempBasal.isScheduledBasal = isScheduled
        tempBasal.rate = rate.unitsPerHour as NSDecimalNumber
        tempBasal.duration = span.duration
        tempBasal.startDate = span.start
        tempBasal.endDate = span.end
        // An extended bolus reports the amount delivered. A rate does not, so the span gives it.
        let delivered: Decimal?
        switch dose.kind {
        case let .extendedBolus(_, given):
            delivered = given.units
        case let .tempBasal(_, given?):
            delivered = given.units
        default:
            delivered = deliveredUnits(rate: rate, duration: measured)
        }
        tempBasal.deliveredUnits = delivered.map { $0 as NSDecimalNumber }
    }

    static func deliveryState(of status: TesseraKit.PumpStatus) -> PumpStatusStored.DeliveryState {
        switch status.mode {
        case .running: return .active
        case .suspended: return .suspended
        case .off: return .inactive
        case .unknown: return .unknown
        }
    }
}
