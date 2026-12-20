import Foundation
import TesseraKit

/// What a renderer needs from whatever drives a page: the settings page of a
/// device, or one step of its setup.
@MainActor protocol DevicePageDriving: AnyObject {
    var page: SettingsPage { get }
    var pending: DeviceSettingsModel.Pending? { get }
    var note: String? { get }
    var runningID: String? { get }

    func choose(_ choice: SettingsPage.Choice, value: String) async
    func run(_ action: SettingsPage.Action) async
    func setToggle(id: String, isOn: Bool) async
    func enter(id: String, value: String) async
    func confirm()
    func cancel()
    func dismissNote()
}

/// Walks a `SettingsPage` for any device. It holds no device type and no
/// pump word, so a sensor uses it unchanged.
@MainActor @Observable final class DeviceSettingsModel: DevicePageDriving {
    struct Pending: Equatable {
        let change: SettingsChange
        let confirmation: SettingsPage.Confirmation
        /// Read once the person confirms. Closing at the tap would take the
        /// confirmation down with the page.
        var closesPage = false
    }

    /// What one touch on a row leads to.
    enum Intent: Equatable {
        case send(SettingsChange)
        case ask(Pending)
        case ignore
    }

    private(set) var page = SettingsPage()
    private(set) var pending: Pending?
    private(set) var note: String?
    private(set) var runningID: String?
    /// The confirmed change, while it runs. Held so a test can wait for it.
    private(set) var work: Task<Void, Never>?

    let artwork: DeviceArtwork?

    private let device: any DeviceSettings

    init(device: any DeviceSettings, artwork: DeviceArtwork? = nil) {
        self.device = device
        self.artwork = artwork
    }

    func load() async {
        page = await device.settingsPage()
    }

    func choose(_ choice: SettingsPage.Choice, value: String) async {
        await act(on: Self.intent(choosing: value, in: choice))
    }

    func run(_ action: SettingsPage.Action) async {
        await act(on: Self.intent(running: action))
    }

    func setToggle(id: String, isOn: Bool) async {
        await act(on: .send(.toggle(id: id, isOn: isOn)))
    }

    func enter(id: String, value: String) async {
        await act(on: .send(.enter(id: id, value: value)))
    }

    /// Takes the pending change before returning. Dismissing the alert
    /// calls `cancel()` at once, and an async hop would let it win.
    func confirm() {
        guard let pending else { return }
        self.pending = nil
        work = Task { await send(pending.change) }
    }

    func cancel() {
        pending = nil
    }

    func dismissNote() {
        note = nil
    }

    // MARK: The decision, without a screen

    static func intent(choosing value: String, in choice: SettingsPage.Choice) -> Intent {
        guard choice.availability.isOn, value != choice.selected else { return .ignore }
        let change = SettingsChange.choose(id: choice.id, value: value)
        guard let confirmation = choice.options.first(where: { $0.value == value })?.confirm else {
            return .send(change)
        }
        return .ask(Pending(change: change, confirmation: confirmation))
    }

    static func intent(running action: SettingsPage.Action) -> Intent {
        guard action.availability.isOn, !action.isRunning else { return .ignore }
        let change = SettingsChange.run(id: action.id)
        guard let confirmation = action.confirm else { return .send(change) }
        return .ask(Pending(change: change, confirmation: confirmation, closesPage: action.closesPage))
    }

    private func act(on intent: Intent) async {
        switch intent {
        case .ignore: return
        case let .ask(pending): self.pending = pending
        case let .send(change): await send(change)
        }
    }

    private func send(_ change: SettingsChange) async {
        runningID = change.id
        let outcome = await device.apply(change)
        runningID = nil
        note = outcome.note
        // One row can change others, so the model reads the whole page again.
        page = await device.settingsPage()
    }
}
