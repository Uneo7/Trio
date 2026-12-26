import SwiftUI
import TesseraKit
import TesseraUI

/// Offers the sensor that the previous CGM stack paired, before any step of
/// the setup. Shown only for a sensor that still runs.
///
/// It is drawn as a setup step of Tessera: the statement, then the rows.
struct LegacySensorHandoverView: View {
    let offer: LegacySensorOffer
    /// The driver that reads the sensor, for the picture its kit ships.
    let driverIdentifier: String
    let onAdopt: (Data) -> Void
    let onNewSensor: () -> Void

    @State private var artwork: DeviceArtwork?
    @State private var isAdopting = false
    @State private var cannotAdopt = false

    var body: some View {
        VStack(spacing: 0) {
            Text(
                "Trio reads the sensor you wear now. You do not scan it, and Trio sends nothing to the sensor. The app that reads it now gets no more readings.",
                comment: "What the sensor handover does"
            )
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top)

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
                    ) { Text(offer.serial) }
                    LabeledContent(
                        String(localized: "In use for", comment: "How long the sensor has run")
                    ) { Text(Self.age(from: offer.startedAt, to: Date())) }
                    LabeledContent(
                        String(localized: "Ends", comment: "When the sensor stops")
                    ) { Text(offer.endsAt.formatted(date: .abbreviated, time: .shortened)) }
                }
                .listRowBackground(Color.chart)

                Section {
                    Button {
                        isAdopting = true
                        Task { await adopt() }
                    } label: {
                        HStack {
                            Text("Use this sensor", comment: "Keeps the sensor the previous app paired")
                            Spacer()
                            if isAdopting { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isAdopting)

                    Button(role: .cancel) {
                        info(.cgm, "legacy handover: the person sets up a new sensor")
                        onNewSensor()
                    } label: {
                        Text("Set up a new sensor", comment: "Skips the handover")
                    }
                    .disabled(isAdopting)
                } footer: {
                    if cannotAdopt {
                        Text(
                            "Trio cannot keep this sensor. Set up a new sensor.",
                            comment: "Shown when the handover fails"
                        )
                        .foregroundStyle(Color.critical)
                    }
                }
                .listRowBackground(Color.chart)
            }
        }
        .navigationTitle(Text("Your sensor", comment: "Title of the sensor handover screen"))
        .navigationBarTitleDisplayMode(.inline)
        .tesseraChrome()
        .task { artwork = await TesseraDeviceRegistry.artwork(for: driverIdentifier) }
    }

    private func adopt() async {
        guard let state = await LegacyHandover.credential(for: offer) else {
            isAdopting = false
            cannotAdopt = true
            return
        }
        onAdopt(state)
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
