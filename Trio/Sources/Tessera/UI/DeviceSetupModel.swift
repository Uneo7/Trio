import Foundation
import TesseraKit

/// A device that pushes each setup step as it changes.
///
/// Delete when `DeviceSetup` itself carries the stream.
/// A device whose setup takes a link from outside the app.
///
/// Delete when `DeviceSetup` itself carries the links.
/// Walks a device's setup, one `SetupStep` at a time. The driver describes
/// the step. The app draws it. It holds no device type and no pump word.
@MainActor @Observable final class DeviceSetupModel: DevicePageDriving {
    enum Phase: Equatable {
        case loading
        case step(SetupStep)
        case complete
    }

    private(set) var phase: Phase = .loading
    private(set) var page = SettingsPage()
    private(set) var pending: DeviceSettingsModel.Pending?
    private(set) var note: String?
    private(set) var runningID: String?
    /// The confirmed change, while it runs. Held so a test can wait for it.
    private(set) var work: Task<Void, Never>?

    private let device: any DeviceSetup
    private let onComplete: @MainActor() async -> Void
    private var didComplete = false
    private var streamTask: Task<Void, Never>?

    init(device: any DeviceSetup, onComplete: @escaping @MainActor() async -> Void = {}) {
        self.device = device
        self.onComplete = onComplete
    }

    /// Nil when the device has no setup in this build.
    ///
    /// A device that answers with no first step is complete before it
    /// starts, and a flow that completes attaches the device. The app shows
    /// no flow for a device nobody can set up.
    static func forDevice(
        _ device: any DeviceSetup,
        onComplete: @escaping @MainActor() async -> Void = {}
    ) async -> DeviceSetupModel? {
        guard await device.setupStep() != nil else { return nil }
        return DeviceSetupModel(device: device, onComplete: onComplete)
    }

    var step: SetupStep? {
        if case let .step(step) = phase { return step }
        return nil
    }

    /// True while the step says work runs.
    var isWorking: Bool { step?.progress != nil }

    /// The schemes this device answers. Empty when it takes no link.
    var linkSchemes: [String] { device.setupLinkSchemes }

    func load() async {
        await advance()
        guard streamTask == nil else { return }
        let steps = await device.setupSteps()
        streamTask = Task { @MainActor [weak self] in
            for await step in steps {
                guard let self, !Task.isCancelled else { return }
                await show(step)
            }
        }
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
    }

    /// Read the step again without sending anything.
    func refresh() async {
        await advance()
    }

    /// Hand the device a link that arrived from outside the app. The device
    /// decides what the link is. The app never reads it.
    func open(_ link: URL) async {
        // A device reads only a scheme it declares. A link it never asked for
        // carries a secret it has no business seeing.
        guard let scheme = link.scheme?.lowercased(), linkSchemes.contains(scheme) else {
            warning(.pump, "tessera setup: the device does not read \(link.scheme ?? "a link with no scheme")")
            return
        }
        info(.pump, "tessera setup: reading a \(scheme) link")
        note = await device.open(link).note
        await advance()
    }

    func choose(_ choice: SettingsPage.Choice, value: String) async {
        await act(on: DeviceSettingsModel.intent(choosing: value, in: choice))
    }

    func run(_ action: SettingsPage.Action) async {
        await act(on: DeviceSettingsModel.intent(running: action))
    }

    func setToggle(id: String, isOn: Bool) async {
        await act(on: .send(.toggle(id: id, isOn: isOn)))
    }

    func enter(id: String, value: String) async {
        await act(on: .send(.enter(id: id, value: value)))
    }

    /// Takes the pending change before it returns. Dismissing the alert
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

    private func act(on intent: DeviceSettingsModel.Intent) async {
        switch intent {
        case .ignore: return
        case let .ask(pending): self.pending = pending
        case let .send(change): await send(change)
        }
    }

    private func send(_ change: SettingsChange) async {
        runningID = change.id
        info(.pump, "tessera setup: running \(change.id)")
        let outcome = await device.apply(change)
        runningID = nil
        note = outcome.note
        switch outcome {
        case .applied:
            info(.pump, "tessera setup: \(change.id) done")
        case let .refused(reason):
            warning(.pump, "tessera setup: \(change.id) refused, \(reason)")
        }
        await advance()
    }

    private func advance() async {
        await show(await device.setupStep())
    }

    /// A refused change leaves the flow where it was: the driver answers with
    /// the same step, and the reason is already in the note.
    private func show(_ step: SetupStep?) async {
        guard let step else {
            info(.pump, "tessera setup: the device says the setup is done")
            phase = .complete
            page = SettingsPage()
            stop()
            guard !didComplete else { return }
            didComplete = true
            await onComplete()
            return
        }
        phase = .step(step)
        page = step.page
    }
}
