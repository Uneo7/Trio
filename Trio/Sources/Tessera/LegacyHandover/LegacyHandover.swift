import Foundation
import SwiftUI
import TesseraKit
import TesseraTrio

/// The one door to the sensor handover. Everything else about it is in this
/// folder.
///
/// The handover is temporary. It lets a person keep the sensor that the
/// previous CGM stack paired, so a change of stack does not waste a sensor.
/// Delete this folder and the one call to `screen` in `TesseraSensorSheet`
/// when the LoopKit CGM path goes, and the feature goes with it.
///
/// Order matters. The link is read, and the credential is made, before the
/// caller switches the glucose source: the switch erases the store that
/// holds the link. The caller gets the credential first, attaches the
/// sensor, and switches last.
enum LegacyHandover {
    /// Makes the state a new driver starts from, out of the link the
    /// previous stack left. The driver kit installs it. Nothing here reads
    /// the secrets in the link.
    @MainActor static var mintCredential: (@Sendable(LegacySensorLink) async throws -> Data)?

    /// Puts the adapter behind the seam. One call, at launch. Delete it with
    /// this folder.
    @MainActor static func install() {
        mintCredential = { link in
            try await TesseraSensorHandover.adopt(
                LegacySensorParts(
                    serial: link.serial,
                    address: link.bleAddress,
                    blePin: link.blePin,
                    receiverID: link.receiverID,
                    // The previous stack reads Libre 3 and Libre 3 Plus only.
                    productType: 4,
                    generation: link.generation,
                    securityVersion: link.securityVersion,
                    region: link.region,
                    wearMinutes: link.wearMinutes,
                    warmupMinutes: link.warmupMinutes,
                    firmware: link.firmware,
                    identityLabel: link.keys?.identityLabel,
                    authKey: link.keys?.authKey,
                    encryptionKey: link.keys?.encryptionKey,
                    encryptionIV: link.keys?.encryptionIV
                ),
                log: { message in TesseraPumpService.log(DeviceLogEntry(.debug, message)) }
            )
        }
    }

    /// The screen to show before the setup, or nil when this phone holds no
    /// sensor that still runs.
    ///
    /// - Parameter onAdopt: gets the state of the adopted sensor. The caller
    /// attaches the sensor with it, and only then switches the source.
    /// - Parameter onNewSensor: the person wants a new sensor instead.
    @MainActor static func screen(
        driverIdentifier: String,
        onAdopt: @escaping (Data) -> Void,
        onNewSensor: @escaping () -> Void
    ) -> AnyView? {
        guard mintCredential != nil else {
            debug(.cgm, "legacy handover: no driver can adopt a sensor in this build")
            return nil
        }
        guard let offer = offer() else { return nil }
        return AnyView(LegacySensorHandoverView(
            offer: offer,
            driverIdentifier: driverIdentifier,
            onAdopt: onAdopt,
            onNewSensor: onNewSensor
        ))
    }

    /// The sensor this phone can hand over, or nil. A sensor that ended is
    /// never offered: the app says nothing about it.
    @MainActor static func offer(
        now: Date = Date(),
        link: () -> LegacySensorLink? = { TesseraLegacySensor.link() }
    ) -> LegacySensorOffer? {
        guard let link = link() else { return nil }
        guard let started = link.activatedAt, link.wearMinutes > 0 else {
            debug(.cgm, "legacy handover: the stored sensor does not say when it runs")
            return nil
        }
        let ends = started.addingTimeInterval(TimeInterval(link.wearMinutes) * 60)
        guard ends > now, started <= now else {
            debug(.cgm, "legacy handover: the stored sensor does not run any more")
            return nil
        }
        info(.cgm, "legacy handover: \(link.serial) still runs and can be kept")
        return LegacySensorOffer(startedAt: started, endsAt: ends, link: link)
    }

    /// The state of the adopted sensor, or nil when this build cannot make
    /// one. Never logs what the link holds.
    @MainActor static func credential(for offer: LegacySensorOffer) async -> Data? {
        guard let mintCredential else {
            warning(.cgm, "legacy handover: nothing can make the state of the adopted sensor")
            return nil
        }
        do {
            let state = try await mintCredential(offer.link)
            info(.cgm, "legacy handover: \(offer.link.serial) is adopted, \(state.count) bytes of state")
            return state
        } catch {
            warning(.cgm, "legacy handover: the sensor could not be adopted", error: error)
            return nil
        }
    }
}

/// A sensor that still runs, as the handover screen shows it. The serial and
/// the dates are safe to show. The link holds what is not.
struct LegacySensorOffer {
    var startedAt: Date
    var endsAt: Date
    fileprivate(set) var link: LegacySensorLink

    var serial: String { link.serial }
}
