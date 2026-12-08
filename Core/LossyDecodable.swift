import Foundation

/// Decodes an array element while absorbing type mismatches on individual entries
/// so one malformed item never drops the rest of a third-party response.
struct LossyElement<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
