import CoreData
import SwiftUI

extension History.RootView {
    var treatmentsList: some View {
        List {
            HStack {
                filterTreatmentsButton
                Spacer()
                Text("Time").foregroundStyle(.secondary)
            }
            if !filteredPumpEvents.isEmpty {
                ForEach(filteredPumpEvents) { item in
                    treatmentView(item)
                }
            } else {
                ContentUnavailableView(
                    String(localized: "No data."),
                    systemImage: "syringe"
                )
            }
        }.listRowBackground(Color.chart)
    }

    var filteredPumpEvents: [PumpEventStored] {
        pumpEventStored.filter { item in
            // First filter by date
            let passesDateFilter = !showFutureEntries ? item.timestamp ?? Date() <= Date() : true

            guard passesDateFilter else { return false }

            // Then filter by treatment type
            if let bolus = item.bolus {
                if bolus.isSMB {
                    return selectedTreatmentTypes.contains(.smb)
                } else if bolus.isExternal {
                    return selectedTreatmentTypes.contains(.externalBolus)
                } else {
                    return selectedTreatmentTypes.contains(.bolus)
                }
            } else if item.tempBasal != nil {
                return selectedTreatmentTypes.contains(.tempBasal)
            } else if item.type == "PumpSuspend" {
                return selectedTreatmentTypes.contains(.suspend)
            } else {
                return selectedTreatmentTypes.contains(.other)
            }
        }
    }

    @ViewBuilder func treatmentView(_ item: PumpEventStored) -> some View {
        HStack {
            // `amount` is what has come out so far, and it is zero until the
            // dose settles. A bolus still running would otherwise read as a
            // bolus of nothing, then change under the reader a minute later.
            if let bolus = item.bolus,
               let amount = item.isMutable ? bolus.programmedAmount ?? bolus.amount : bolus.amount
            {
                Image(systemName: "circle.fill").foregroundColor(Color.insulin)
                    .accessibilityHidden(true)
                Text(bolus.isSMB ? "SMB" : item.type ?? "Bolus")
                Text(
                    (Formatter.decimalFormatterWithThreeFractionDigits.string(from: amount) ?? "0") +
                        String(localized: " U", comment: "Insulin unit")
                )
                .foregroundColor(.secondary)
                if bolus.isExternal {
                    Text(String(localized: "External", comment: "External Insulin")).foregroundColor(.secondary)
                }
                if bolus.isProgrammedByPumpUI {
                    Image(systemName: "keyboard.onehanded.left")
                        .foregroundColor(.secondary)
                        .accessibilityLabel(
                            String(
                                localized: "Programmed on pump",
                                comment: "Accessibility label for bolus programmed on the pump itself"
                            )
                        )
                }
            } else if let tempBasal = item.tempBasal, let rate = tempBasal.rate {
                // A temp basal at zero is a suspension of basal delivery, not
                // a rate. On a pump whose temp basal is delivered as an
                // extended bolus it is also the vehicle for one — the
                // scheduled rate is switched off so the bolus can replace it —
                // and reading "Temp Basal 0 U/hr" beside the rate that
                // replaced it says the opposite of what happened.
                let suspendsBasal = rate == 0 && !tempBasal.isScheduledBasal
                Image(systemName: suspendsBasal ? "pause.circle.fill" : "circle.fill")
                    .foregroundColor(Color.insulin.opacity(0.4))
                Text(
                    suspendsBasal ? String(
                        localized: "Basal Suspended",
                        comment: "Treatment label in history for a temp basal of zero"
                    ) :
                        tempBasal
                        .isScheduledBasal ? String(
                            localized: "Basal",
                            comment: "Treatment label in history for scheduled basal"
                        ) :
                        String(
                            localized: "Temp Basal",
                            comment: "Treatment label in history for temporary basal"
                        )
                )
                .accessibilityHidden(true)
                if !suspendsBasal {
                    Text(
                        (Formatter.decimalFormatterWithThreeFractionDigits.string(from: rate) ?? "0") +
                            String(localized: " U/hr", comment: "Unit insulin per hour")
                    )
                    .foregroundColor(.secondary)
                }
                if tempBasal.duration > 0 {
                    let duration = Duration.seconds(Int(tempBasal.duration) * 60)
                    Text(duration.formattedTimeSpan()).foregroundColor(.secondary)
                        .accessibilityLabel(duration.formattedSpokenTimeSpan())
                }
            } else {
                Image(systemName: "circle.fill").foregroundColor(Color.loopGray)
                    .accessibilityHidden(true)
                Text(item.type ?? "Pump Event")
            }
            Spacer()
            Text(Formatter.dateFormatter.string(from: item.timestamp ?? Date())).moveDisabled(true)
        }
        .contextMenu {
            if item.bolus != nil {
                Button(
                    "Delete",
                    systemImage: "trash.fill",
                    role: .destructive,
                    action: { requestDelete(.insulin(item)) }
                ).tint(.red)
            }
        }
        .swipeActions {
            if item.bolus != nil {
                Button(
                    "Delete",
                    systemImage: "trash.fill",
                    role: .none,
                    action: { requestDelete(.insulin(item)) }
                ).tint(.red)
            }
        }
    }
}
