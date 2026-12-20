import Foundation
import TesseraKit
import Testing

@testable import Trio

private actor ScriptedDevice: DeviceSettings {
    private var pages: [SettingsPage]
    private(set) var changes: [SettingsChange] = []
    private let outcome: SettingsOutcome

    init(pages: [SettingsPage], outcome: SettingsOutcome = .applied()) {
        self.pages = pages
        self.outcome = outcome
    }

    func settingsPage() async -> SettingsPage {
        pages.count > 1 ? pages.removeFirst() : (pages.first ?? SettingsPage())
    }

    func apply(_ change: SettingsChange) async -> SettingsOutcome {
        changes.append(change)
        return outcome
    }
}

private let plainSpeed = SettingsPage.Choice(
    id: "ypso.bolusSpeed",
    title: "Bolus speed",
    options: [
        SettingsPage.Option(value: "0", label: "The pump's own speed"),
        SettingsPage.Option(value: "1", label: "1.5 units per minute")
    ],
    selected: "0"
)

private let confirmedMode = SettingsPage.Choice(
    id: "ypso.basalMode",
    title: "Basal mode",
    options: [
        SettingsPage.Option(value: "emulated", label: "Extended bolus"),
        SettingsPage.Option(
            value: "native",
            label: "Pump temp basal",
            confirm: SettingsPage.Confirmation(
                title: "Change the basal mode?",
                message: "The pump changes to Pump temp basal at the next loop.",
                confirmLabel: "Confirm"
            )
        )
    ],
    selected: "emulated"
)

private let removeDevice = SettingsPage.Action(
    id: "removeDevice",
    title: "Remove device",
    isDestructive: true,
    confirm: SettingsPage.Confirmation(
        title: "Remove this device?",
        confirmLabel: "Remove device",
        isDestructive: true
    )
)

private func page(_ rows: [SettingsPage.Row]) -> SettingsPage {
    SettingsPage(title: "YpsoPump", sections: [SettingsPage.Section(id: "settings", rows: rows)])
}

@MainActor
@Suite("What one touch on a row leads to") struct DeviceSettingsIntentTests {
    @Test("A choice with no confirmation goes straight to the device") func plainChoice() {
        #expect(
            DeviceSettingsModel.intent(choosing: "1", in: plainSpeed)
                == .send(.choose(id: "ypso.bolusSpeed", value: "1"))
        )
    }

    @Test("The value already selected changes nothing") func sameValue() {
        #expect(DeviceSettingsModel.intent(choosing: "0", in: plainSpeed) == .ignore)
    }

    @Test("A row that is off changes nothing") func unavailable() {
        var off = plainSpeed
        off.availability = .off(reason: "The pump is not connected.")
        #expect(DeviceSettingsModel.intent(choosing: "1", in: off) == .ignore)

        var action = removeDevice
        action.availability = .off(reason: "This device is not set up.")
        #expect(DeviceSettingsModel.intent(running: action) == .ignore)
    }

    @Test("An option that carries a confirmation asks first") func confirmedChoice() {
        let intent = DeviceSettingsModel.intent(choosing: "native", in: confirmedMode)
        guard case let .ask(pending) = intent else {
            Issue.record("the renderer did not ask")
            return
        }
        #expect(pending.change == .choose(id: "ypso.basalMode", value: "native"))
        #expect(pending.confirmation.title == "Change the basal mode?")

        #expect(
            DeviceSettingsModel.intent(choosing: "emulated", in: confirmedMode) == .ignore
        )
    }

    @Test("A destructive action asks first") func confirmedAction() {
        guard case let .ask(pending) = DeviceSettingsModel.intent(running: removeDevice) else {
            Issue.record("the renderer did not ask")
            return
        }
        #expect(pending.change == .run(id: "removeDevice"))
        #expect(pending.confirmation.isDestructive)
    }

    @Test("An action already running is not started again") func runningAction() {
        var running = SettingsPage.Action(id: "refreshNow", title: "Read the device now")
        running.isRunning = true
        #expect(DeviceSettingsModel.intent(running: running) == .ignore)
    }
}

@MainActor
@Suite("The renderer and the device") struct DeviceSettingsModelTests {
    @Test("The model reads the page from the device") func load() async {
        let model = DeviceSettingsModel(device: ScriptedDevice(pages: [page([.choice(plainSpeed)])]))
        #expect(model.page.sections.isEmpty)
        await model.load()
        #expect(model.page.title == "YpsoPump")
        #expect(model.page.sections[0].rows.count == 1)
    }

    @Test("A plain choice reaches the device and the page is read again") func sendsChange() async {
        let device = ScriptedDevice(pages: [
            page([.choice(plainSpeed)]),
            page([.info(id: "after", title: "After", value: "yes")])
        ])
        let model = DeviceSettingsModel(device: device)
        await model.load()
        await model.choose(plainSpeed, value: "1")
        #expect(await device.changes == [.choose(id: "ypso.bolusSpeed", value: "1")])
        #expect(model.page.rows.map(\.id) == ["after"])
        #expect(model.runningID == nil)
    }

    @Test("A confirmation holds the change until the person confirms it") func waitsForConfirmation() async {
        let device = ScriptedDevice(pages: [page([.action(removeDevice)])])
        let model = DeviceSettingsModel(device: device)
        await model.load()

        await model.run(removeDevice)
        #expect(model.pending?.change == .run(id: "removeDevice"))
        #expect(await device.changes.isEmpty)

        model.confirm()
        await model.work?.value
        #expect(model.pending == nil)
        #expect(await device.changes == [.run(id: "removeDevice")])
    }

    @Test("A cancel sends nothing") func cancel() async {
        let device = ScriptedDevice(pages: [page([.action(removeDevice)])])
        let model = DeviceSettingsModel(device: device)
        await model.load()
        await model.run(removeDevice)
        model.cancel()
        #expect(model.pending == nil)
        #expect(await device.changes.isEmpty)

        model.confirm()
        await model.work?.value
        #expect(await device.changes.isEmpty)
    }

    @Test("A refusal is shown in the words the driver used") func refusal() async {
        let device = ScriptedDevice(
            pages: [page([.choice(plainSpeed)])],
            outcome: .refused(reason: "The pump is not connected.")
        )
        let model = DeviceSettingsModel(device: device)
        await model.load()
        await model.choose(plainSpeed, value: "1")
        #expect(model.note == "The pump is not connected.")
        model.dismissNote()
        #expect(model.note == nil)
    }

    @Test("A note from an action is shown") func note() async {
        let device = ScriptedDevice(
            pages: [page([.action(SettingsPage.Action(id: "ypso.syncLog", title: "Sync pump log"))])],
            outcome: .applied(note: "Read 42 records.")
        )
        let model = DeviceSettingsModel(device: device)
        await model.load()
        await model.run(SettingsPage.Action(id: "ypso.syncLog", title: "Sync pump log"))
        #expect(model.note == "Read 42 records.")
    }

    @Test("A toggle and a field reach the device") func toggleAndField() async {
        let device = ScriptedDevice(pages: [page([])])
        let model = DeviceSettingsModel(device: device)
        await model.setToggle(id: "beep", isOn: true)
        await model.enter(id: "serial", value: "10155555")
        #expect(await device.changes == [
            .toggle(id: "beep", isOn: true),
            .enter(id: "serial", value: "10155555")
        ])
    }
}
