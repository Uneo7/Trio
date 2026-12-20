import Combine
import Foundation
import LoopKit

enum BasalProfileEditor {
    enum Config {}

    class Item: Identifiable, Hashable, Equatable {
        let id = UUID()
        var rateIndex: Int
        var timeIndex: Int

        init(rateIndex: Int, timeIndex: Int) {
            self.rateIndex = rateIndex
            self.timeIndex = timeIndex
        }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.rateIndex == rhs.rateIndex && lhs.timeIndex == rhs.timeIndex
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(rateIndex)
            hasher.combine(timeIndex)
        }
    }
}

protocol BasalProfileEditorProvider: Provider {
    var profile: [BasalProfileEntry] { get }
    var supportedBasalRates: [Decimal]? { get }
    /// The shortest schedule entry the pump can hold, which is also the
    /// spacing of the times it will accept. A pump with one slot per hour
    /// refuses a half past, and refuses it only when the schedule is written
    /// — so the editor must not offer one.
    var minimumScheduleEntryDuration: TimeInterval { get }
    /// The grid of the attached Tessera device, which answers on its own
    /// actor. Nil when no device is attached.
    func deviceBasalGrid() async -> DeviceBasalGrid?
    func saveProfile(_ profile: [BasalProfileEntry]) -> AnyPublisher<Void, Error>
}
