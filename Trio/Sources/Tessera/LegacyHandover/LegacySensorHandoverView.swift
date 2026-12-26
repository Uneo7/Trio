import SwiftUI
import TesseraKit
import TesseraUI

/// Offers the sensor that the previous CGM stack paired, before any step of
/// the setup. Shown only for a sensor that still runs.
///
/// It is drawn as a page of Tessera: the picture the kit ships, the rows
/// of the sensor, then the two answers.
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
        SensorOfferView(
            driverIdentifier: driverIdentifier,
            serial: offer.serial,
            startedAt: offer.startedAt,
            endsAt: offer.endsAt,
            keepLabel: String(localized: "Use this sensor", comment: "Keeps the sensor the previous app paired"),
            isWorking: isAdopting,
            onKeep: {
                isAdopting = true
                Task { await adopt() }
            },
            newLabel: String(localized: "Set up a new sensor", comment: "Skips the handover"),
            onNew: {
                info(.cgm, "legacy handover: the person sets up a new sensor")
                onNewSensor()
            },
            failure: cannotAdopt
                ? String(
                    localized: "Trio cannot keep this sensor. Set up a new sensor.",
                    comment: "Shown when the handover fails"
                )
                : nil
        )
    }

    private func adopt() async {
        guard let state = await LegacyHandover.credential(for: offer) else {
            isAdopting = false
            cannotAdopt = true
            return
        }
        onAdopt(state)
    }
}
