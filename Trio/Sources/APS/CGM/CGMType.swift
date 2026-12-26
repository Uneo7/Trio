import Foundation

enum CGMType: String, JSON, CaseIterable, Identifiable {
    var id: String { rawValue }
    case none
    case nightscout
    case xdrip
    case simulator
    case plugin
    /// A sensor that a Tessera driver reads. The driver identifier is kept
    /// beside it, in `cgmPluginIdentifier`.
    case tessera

    var displayName: String {
        switch self {
        case .none:
            return "None"
        case .nightscout:
            return "Nightscout as CGM"
        case .xdrip:
            return "xDrip4iOS"
        case .simulator:
            return String(localized: "Glucose Simulator", comment: "Glucose Simulator CGM type")
        case .plugin:
            return "Plugin CGM"
        case .tessera:
            return String(localized: "Sensor", comment: "A sensor that Trio reads itself")
        }
    }

    var appURL: URL? {
        switch self {
        case .nightscout,
             .none:
            return nil
        case .xdrip:
            return URL(string: "xdripswift://")!
        case .simulator:
            return nil
        case .plugin,
             .tessera:
            return nil
        }
    }

    var externalLink: URL? {
        switch self {
        case .xdrip:
            return URL(string: "https://xdrip4ios.readthedocs.io/")!
        default: return nil
        }
    }

    var subtitle: String {
        switch self {
        case .none:
            return String(localized: "None", comment: "No CGM selected")
        case .nightscout:
            return String(localized: "Uses your Nightscout as CGM", comment: "Online or internal server")
        case .xdrip:
            return String(
                localized:
                "Using shared app group with external CGM app xDrip4iOS",
                comment: "Shared app group xDrip4iOS"
            )
        case .simulator:
            return String(localized: "Glucose Simulator for Demo Only", comment: "Simple simulator")
        case .plugin:
            return String(localized: "Plugin CGM", comment: "Plugin CGM")
        case .tessera:
            return String(localized: "Trio reads this sensor", comment: "Subtitle of a sensor Trio reads itself")
        }
    }
}

enum GlucoseDataError: Error {
    case noData
    case unreliableData
}
