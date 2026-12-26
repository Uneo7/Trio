import SwiftUI
import TesseraKit
import TesseraUI

/// A sensor this phone could go on reading, with the two answers about it.
///
/// Two screens ask the same question and draw the same rows: the handover
/// from the previous CGM stack, and the sensor Trio already runs when the
/// person opens the sensor setup again.
struct SensorOfferView: View {
    /// The driver that reads the sensor, for the picture its kit ships.
    let driverIdentifier: String
    let serial: String
    let startedAt: Date
    let endsAt: Date
    let keepLabel: String
    let isWorking: Bool
    let onKeep: () -> Void
    let newLabel: String
    /// Setting up another sensor ends this one. The answer is drawn as what
    /// it does.
    var newIsDestructive = false
    let onNew: () -> Void
    /// What stopped the first answer, when it did.
    var failure: String?

    @State private var artwork: DeviceArtwork?

    var body: some View {
        List {
            if let artwork {
                Section {
                    DeviceArtworkView(artwork: artwork)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }

            Section {
                LabeledContent(
                    String(localized: "Sensor number", comment: "The number printed on the sensor")
                ) { Text(serial) }
                LabeledContent(
                    String(localized: "In use for", comment: "How long the sensor has run")
                ) { Text(Self.age(from: startedAt, to: Date())) }
                LabeledContent(
                    String(localized: "Ends", comment: "When the sensor stops")
                ) { Text(endsAt.formatted(date: .abbreviated, time: .shortened)) }
            }
            .listRowBackground(Color.chart)

            Section {
                Button(action: onKeep) {
                    HStack {
                        Text(keepLabel)
                        Spacer()
                        if isWorking { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(isWorking)

                Button(role: newIsDestructive ? .destructive : .cancel, action: onNew) {
                    Text(newLabel)
                }
                .disabled(isWorking)
            } footer: {
                if let failure {
                    Text(failure).foregroundStyle(Color.critical)
                }
            }
            .listRowBackground(Color.chart)
        }
        // The same title and the same weight as every other screen of the
        // setup: one screen that names itself differently reads as another
        // part of the app.
        .navigationTitle(Text("Your sensor", comment: "Title of the screen that offers a sensor"))
        .tesseraChrome()
        .task { artwork = await TesseraDeviceRegistry.artwork(for: driverIdentifier) }
    }

    /// Days and hours, as a person counts them.
    static func age(from started: Date, to now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(started) / 60))
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        return formatter.string(from: TimeInterval(minutes * 60)) ?? ""
    }
}
