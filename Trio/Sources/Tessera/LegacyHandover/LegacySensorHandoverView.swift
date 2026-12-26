import SwiftUI

/// Offers the sensor that the previous CGM stack paired, before any step of
/// the setup. Shown only for a sensor that still runs.
struct LegacySensorHandoverView: View {
    let offer: LegacySensorOffer
    let onAdopt: (Data) -> Void
    let onNewSensor: () -> Void

    @State private var cannotAdopt = false

    var body: some View {
        List {
            Section {
                row(
                    title: String(localized: "Sensor number", comment: "The number printed on the sensor"),
                    value: offer.serial
                )
                row(
                    title: String(localized: "In use for", comment: "How long the sensor has run"),
                    value: Self.age(from: offer.startedAt, to: Date())
                )
                row(
                    title: String(localized: "Ends", comment: "When the sensor stops"),
                    value: offer.endsAt.formatted(date: .abbreviated, time: .shortened)
                )
            } header: {
                Text("This phone has a sensor that still runs.", comment: "Header of the sensor handover screen")
            }
            .listRowBackground(Color.chart)

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Trio reads the same sensor.", comment: "Handover explanation")
                    Text("Trio sends nothing to the sensor.", comment: "Handover explanation")
                    Text("You do not have to scan the sensor.", comment: "Handover explanation")
                    Text(
                        "The app that read this sensor before gets no more readings.",
                        comment: "Handover explanation"
                    )
                }
                .font(.footnote)
                .foregroundStyle(Color.secondary)
                .padding(.vertical, 4)
            }
            .listRowBackground(Color.chart)

            if cannotAdopt {
                Section {
                    Text(
                        "Trio cannot keep this sensor. Set up a new sensor.",
                        comment: "Shown when the handover fails"
                    )
                    .foregroundStyle(Color.critical)
                }
                .listRowBackground(Color.chart)
            }

            Section {
                Button {
                    Task { await adopt() }
                } label: {
                    Text("Use this sensor", comment: "Keeps the sensor the previous app paired")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .buttonStyle(.borderedProminent)

                Button(role: .cancel) {
                    info(.cgm, "legacy handover: the person sets up a new sensor")
                    onNewSensor()
                } label: {
                    Text("Set up a new sensor", comment: "Skips the handover")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .listRowBackground(Color.clear)
        }
        .navigationTitle(Text("Keep this sensor", comment: "Title of the sensor handover screen"))
        .navigationBarTitleDisplayMode(.inline)
        .tesseraChrome()
    }

    private func adopt() async {
        guard let state = await LegacyHandover.credential(for: offer) else {
            cannotAdopt = true
            return
        }
        onAdopt(state)
    }

    private func row(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(Color.secondary)
        }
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
