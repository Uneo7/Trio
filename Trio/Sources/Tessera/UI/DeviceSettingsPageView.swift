import SwiftUI
import TesseraKit

/// One renderer for every device. It reads a `SettingsPage` and knows no
/// driver.
struct DeviceSettingsPageView: View {
    let model: DeviceSettingsModel
    /// Where an action that closes the page lands. The page is pushed inside
    /// the settings and presented as a sheet from the home header, and only
    /// the side that opened it knows the way back out.
    var onClose: () -> Void = {}

    var body: some View {
        DevicePageList(model: model, onClose: onClose, artwork: model.artwork)
            .navigationTitle(model.page.title ?? "")
            .task { await model.load() }
    }
}

/// The rows of a page, the confirmation and the note. A settings page and a
/// setup step both draw through this.
struct DevicePageList: View {
    let model: any DevicePageDriving
    var onClose: () -> Void = {}
    var artwork: DeviceArtwork?

    var body: some View {
        List {
            if let artwork {
                Section {
                    DeviceArtworkView(artwork: artwork)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(model.page.sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        RowView(row: row, model: model, onClose: onClose)
                    }
                } header: {
                    if let title = section.title { Text(title) }
                } footer: {
                    if let footer = section.footer { Text(footer) }
                }
            }
        }
        .devicePageAlerts(model, onClose: onClose)
    }
}

extension View {
    func devicePageAlerts(_ model: any DevicePageDriving, onClose: @escaping () -> Void = {}) -> some View {
        alert(
            model.pending?.confirmation.title ?? "",
            isPresented: Binding(
                get: { model.pending != nil },
                set: { if !$0 { model.cancel() } }
            )
        ) {
            if let pending = model.pending {
                Button(
                    pending.confirmation.confirmLabel,
                    role: pending.confirmation.isDestructive ? .destructive : nil
                ) {
                    model.confirm()
                    if pending.closesPage { onClose() }
                }
            }
            Button("Cancel", role: .cancel) { model.cancel() }
        } message: {
            if let message = model.pending?.confirmation.message { Text(message) }
        }
        .alert(
            model.note ?? "",
            isPresented: Binding(
                get: { model.note != nil },
                set: { if !$0 { model.dismissNote() } }
            )
        ) {
            Button("OK") { model.dismissNote() }
        }
    }
}

private struct RowView: View {
    let row: SettingsPage.Row
    let model: any DevicePageDriving
    var onClose: () -> Void = {}

    var body: some View {
        switch row {
        case let .info(_, title, value):
            LabeledContent(title) { Text(value) }

        case let .notice(_, level, title, message):
            NoticeView(level: level, title: title, message: message)

        case let .choice(choice):
            ChoiceView(choice: choice, model: model)

        case let .toggle(id, title, isOn, availability):
            Toggle(title, isOn: Binding(
                get: { isOn },
                set: { value in Task { await model.setToggle(id: id, isOn: value) } }
            ))
                .disabled(!availability.isOn)
                .reason(availability)

        case let .field(field):
            FieldView(field: field, model: model)

        case let .action(action):
            ActionView(action: action, model: model, onClose: onClose)

        case let .gauge(gauge):
            GaugeRow(gauge: gauge)

        case let .state(_, title, value, level):
            LabeledContent(title) {
                HStack(spacing: 6) {
                    Circle().fill(level.tint).frame(width: 9, height: 9)
                    Text(value)
                }
            }
        }
    }
}

/// A figure that runs down: the number large, what is left as a bar.
private struct GaugeRow: View {
    let gauge: SettingsPage.Gauge

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(gauge.value)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let unit = gauge.unit {
                    Text(unit).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if let caption = gauge.caption {
                    Text(caption).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let fraction = gauge.fraction {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(tint).frame(width: proxy.size.width * fraction)
                    }
                }
                .frame(height: 6)
            }
            Text(gauge.title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var tint: Color { gauge.level.tint }
}

extension SettingsPage.Level {
    var tint: Color {
        switch self {
        case .info: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}

private struct NoticeView: View {
    let level: SettingsPage.Level
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: level == .warning ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.headline)
                .foregroundStyle(level == .warning ? Color.orange : Color.accentColor)
            Text(message).font(.footnote).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ChoiceView: View {
    let choice: SettingsPage.Choice
    let model: any DevicePageDriving

    var body: some View {
        if choice.availability.isOn {
            Picker(choice.title, selection: Binding(
                get: { choice.selected ?? "" },
                set: { value in Task { await model.choose(choice, value: value) } }
            )) {
                ForEach(choice.options) { option in
                    Text(option.label).tag(option.value)
                }
            }
        } else {
            // A row that comes and goes reads as a fault, so an unavailable
            // setting stays on screen with its reason.
            LabeledContent(choice.title) {
                Text(choice.availability.reason ?? "").foregroundStyle(.secondary)
            }
        }
    }
}

private struct FieldView: View {
    let field: SettingsPage.Field
    let model: any DevicePageDriving

    @State private var text = ""

    var body: some View {
        LabeledContent(field.title) {
            Group {
                if field.kind == .secret {
                    SecureField(field.placeholder ?? "", text: $text)
                } else {
                    TextField(field.placeholder ?? "", text: $text)
                }
            }
            .multilineTextAlignment(.trailing)
            .keyboardType(field.kind == .number ? .numberPad : .default)
            .disabled(!field.availability.isOn)
            .onAppear { text = field.value }
            .onSubmit { Task { await model.enter(id: field.id, value: text) } }
        }
        .reason(field.availability)
    }
}

private struct ActionView: View {
    let action: SettingsPage.Action
    let model: any DevicePageDriving
    var onClose: () -> Void = {}

    /// The page is read again only once the action ends, so its own flag
    /// cannot show a run that has just begun. The model knows at once.
    private var isRunning: Bool { action.isRunning || model.runningID == action.id }

    var body: some View {
        Button(role: action.isDestructive ? .destructive : nil) {
            // An action that asks first closes once the person confirms.
            if action.closesPage, action.confirm == nil { onClose() }
            Task { await model.run(action) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title)
                    if let note = action.note {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isRunning { ProgressView().controlSize(.small) }
            }
        }
        .disabled(!action.availability.isOn || isRunning)
        .reason(action.availability)
    }
}

private extension View {
    @ViewBuilder func reason(_ availability: Availability) -> some View {
        if let reason = availability.reason {
            VStack(alignment: .leading, spacing: 2) {
                self
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            self
        }
    }
}
