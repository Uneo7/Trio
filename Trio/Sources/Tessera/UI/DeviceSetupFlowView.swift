import SwiftUI
import TesseraKit

/// One renderer for every device's setup. It reads a `SetupStep` and knows no
/// driver.
struct DeviceSetupFlowView: View {
    let model: DeviceSetupModel
    var inbox: TesseraLinkInbox = .shared

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                ProgressView()
            case let .step(step):
                VStack(spacing: 0) {
                    StepHeader(step: step)
                    DevicePageList(model: model)
                }
                .navigationTitle(step.title)
            case .complete:
                CompleteView()
            }
        }
        .task {
            await model.load()
            guard !model.linkSchemes.isEmpty else { return }
            TesseraLinkInbox.declaredSchemes = model.linkSchemes
            inbox.listen { url in Task { await model.open(url) } }
        }
        .onDisappear {
            TesseraLinkInbox.declaredSchemes = []
            inbox.stopListening()
            model.stop()
        }
    }
}

private struct StepHeader: View {
    let step: SetupStep

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let statement = step.statement {
                Text(statement).fixedSize(horizontal: false, vertical: true)
            }
            if let progress = step.progress { ProgressRow(progress: progress) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.top)
    }
}

private struct ProgressRow: View {
    let progress: SetupStep.Progress

    var body: some View {
        switch progress {
        case let .running(label):
            ProgressView { label.map { Text($0) } }
        case let .fraction(value, label):
            ProgressView(value: value) { label.map { Text($0) } }
        }
    }
}

private struct CompleteView: View {
    var body: some View {
        ContentUnavailableView(
            String(localized: "This device is set up.", comment: "Shown when a device's setup is complete"),
            systemImage: "checkmark.circle"
        )
    }
}
