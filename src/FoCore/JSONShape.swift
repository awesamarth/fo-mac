import Foundation

/// Developer aid: keeps a payload's structure while removing content.
/// Keys, numbers, booleans and short identifier-like strings (tool names, statuses, surfaces) are kept.
/// Anything with spaces, digits, or more than 48 characters becomes "<N chars>".
public enum JSONShape {
    public static func redact(_ data: Data) -> Data? {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return try? JSONSerialization.data(withJSONObject: redact(value), options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
    }

    static func redact(_ value: Any) -> Any {
        switch value {
        case let object as [String: Any]: object.mapValues(redact)
        case let array as [Any]: array.map(redact)
        case let string as String: keeps(string) ? string : "<\(string.count) chars>"
        default: value
        }
    }

    static func keeps(_ string: String) -> Bool {
        string.wholeMatch(of: /[A-Za-z_][A-Za-z_:.\-\/]{0,47}/) != nil
    }
}
