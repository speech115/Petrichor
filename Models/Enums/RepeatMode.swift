import Foundation

enum RepeatMode: String, Codable {
    case off
    case one
    case all

    /// The repeat control's state, worded as the Music app's.
    var tooltip: String {
        switch self {
        case .off: return String(localized: "do not repeat")
        case .one: return String(localized: "repeat one")
        case .all: return String(localized: "repeat all")
        }
    }
}
