import Foundation
import TesseraKit
import Testing

@testable import Trio

private actor ScriptedSetup: DeviceSetup {
    private var steps: [SetupStep?]
    private(set) var changes: [SettingsChange] = []
    private(set) var links: [URL] = []
    private let outcome: SettingsOutcome

    nonisolated let setupLinkSchemes: [String]

    private var continuation: AsyncStream<SetupStep?>.Continuation?

    init(
        steps: [SetupStep?],
        outcome: SettingsOutcome = .applied(),
        linkSchemes: [String] = []
    ) {
        self.steps = steps
        self.outcome = outcome
        setupLinkSchemes = linkSchemes
    }

    func setupStep() async -> SetupStep? {
        steps.count > 1 ? steps.removeFirst() : (steps.first ?? nil)
    }

    func setupSteps() async -> AsyncStream<SetupStep?> {
        let (stream, continuation) = AsyncStream.makeStream(of: SetupStep?.self)
        self.continuation = continuation
        return stream
    }

    func push(_ step: SetupStep?) {
        continuation?.yield(step)
    }

    func open(_ link: URL) async -> SettingsOutcome {
        links.append(link)
        return outcome
    }

    func apply(_ change: SettingsChange) async -> SettingsOutcome {
        changes.append(change)
        return outcome
    }
}

private func step(
    _ id: String,
    rows: [SettingsPage.Row] = [],
    progress: SetupStep.Progress? = nil
) -> SetupStep {
    SetupStep(
        id: id,
        title: "Step \(id)",
        statement: "Do \(id).",
        page: SettingsPage(sections: [SettingsPage.Section(id: "main", rows: rows)]),
        progress: progress
    )
}

private let pairAction = SettingsPage.Action(id: "pair", title: "Pair")

private let confirmedAction = SettingsPage.Action(
    id: "erase",
    title: "Erase",
    isDestructive: true,
    confirm: SettingsPage.Confirmation(title: "Erase?", confirmLabel: "Erase", isDestructive: true)
)

@MainActor private final class Counter {
    var count = 0
}

@MainActor
@Suite("Device setup model") struct DeviceSetupModelTests {
    @Test("The first step is the one the device gives") func testFirstStep() async {
        let device = ScriptedSetup(steps: [step("one")])
        let model = DeviceSetupModel(device: device)

        await model.load()

        #expect(model.step?.id == "one")
        #expect(model.page.rows.isEmpty)
        #expect(model.phase == .step(step("one")))
    }

    @Test("A row sends its change and the next step is read") func testRowAdvances() async {
        let device = ScriptedSetup(steps: [step("one", rows: [.action(pairAction)]), step("two")])
        let model = DeviceSetupModel(device: device)
        await model.load()

        await model.run(pairAction)

        #expect(await device.changes == [.run(id: "pair")])
        #expect(model.step?.id == "two")
    }

    @Test("A row that needs a confirmation sends nothing first") func testConfirmation() async {
        let device = ScriptedSetup(steps: [step("one", rows: [.action(confirmedAction)]), step("two")])
        let model = DeviceSetupModel(device: device)
        await model.load()

        await model.run(confirmedAction)
        #expect(await device.changes.isEmpty)
        #expect(model.pending?.change == .run(id: "erase"))

        model.confirm()
        await model.work?.value
        #expect(await device.changes == [.run(id: "erase")])
        #expect(model.pending == nil)
    }

    @Test("Cancel drops the change") func testCancel() async {
        let device = ScriptedSetup(steps: [step("one", rows: [.action(confirmedAction)])])
        let model = DeviceSetupModel(device: device)
        await model.load()

        await model.run(confirmedAction)
        model.cancel()

        #expect(model.pending == nil)
        #expect(await device.changes.isEmpty)
    }

    @Test("A refusal is shown and the flow stays where it was") func testRefusal() async {
        let device = ScriptedSetup(
            steps: [step("one", rows: [.action(pairAction)])],
            outcome: .refused(reason: "The pump is off.")
        )
        let model = DeviceSetupModel(device: device)
        await model.load()

        await model.run(pairAction)

        #expect(model.note == "The pump is off.")
        #expect(model.step?.id == "one")
    }

    @Test("No step means the setup is complete, once") func testCompletes() async {
        let device = ScriptedSetup(steps: [nil])
        let completions = Counter()
        let model = DeviceSetupModel(device: device) { completions.count += 1 }

        await model.load()
        await model.refresh()

        #expect(model.phase == .complete)
        #expect(completions.count == 1)
    }

    @Test("A step the device pushes replaces the one on screen") func testStream() async {
        let device = ScriptedSetup(steps: [step("one")])
        let model = DeviceSetupModel(device: device)
        await model.load()

        await device.push(step("two"))
        for _ in 0 ..< 100 where model.step?.id != "two" {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.step?.id == "two")
    }

    @Test("A progress on the step is carried, not invented") func testProgress() async {
        let device = ScriptedSetup(steps: [step("one", progress: .fraction(0.5, label: "Reading"))])
        let model = DeviceSetupModel(device: device)

        await model.load()

        #expect(model.isWorking)
        #expect(model.step?.progress == .fraction(0.5, label: "Reading"))
    }

    @Test("A link goes to the device unread") func testLink() async {
        let device = ScriptedSetup(steps: [step("one"), step("two")], linkSchemes: ["trio"])
        let model = DeviceSetupModel(device: device)
        await model.load()

        #expect(model.linkSchemes == ["trio"])
        await model.open(URL(string: "trio://pump-session?d=secret")!)

        #expect(await device.links.map(\.absoluteString) == ["trio://pump-session?d=secret"])
        #expect(model.step?.id == "two")
    }

    @Test("A device that takes no link reports none") func testNoLink() async {
        let device = ScriptedSetup(steps: [step("one")])
        let model = DeviceSetupModel(device: device)
        await model.load()

        await model.open(URL(string: "trio://pump-session")!)

        #expect(model.linkSchemes.isEmpty)
        #expect(await device.links.isEmpty)
    }

    @Test("A device with no first step gets no flow") func testNoSetupInThisBuild() async {
        let device = ScriptedSetup(steps: [nil])

        let model = await DeviceSetupModel.forDevice(device)

        #expect(model == nil)
    }

    @Test("A device with a first step gets a flow") func testSetupInThisBuild() async {
        let device = ScriptedSetup(steps: [step("one")])

        let model = await DeviceSetupModel.forDevice(device)

        #expect(model != nil)
    }
}
