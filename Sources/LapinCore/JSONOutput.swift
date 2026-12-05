import Foundation

/// Encodes the value as JSON with two-space indentation, sorted keys, `"key": value`, and `[]`/`{}`
/// for empty containers: easier to read than Foundation's `.prettyPrinted`.
public func prettyJSON<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(value)
    return prettyJSON(object: try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
}

/// The same formatting for a `JSONSerialization` object.
public func prettyJSON(object: Any) -> String {
    var output = ""
    write(object, indent: "", to: &output)
    return output
}

private func write(_ value: Any, indent: String, to output: inout String) {
    let inner = indent + "  "
    switch value {
    case let dictionary as [String: Any]:
        guard !dictionary.isEmpty else { output += "{}"; return }
        output += "{\n"
        for (index, key) in dictionary.keys.sorted().enumerated() {
            output += inner + quoted(key) + ": "
            write(dictionary[key]!, indent: inner, to: &output)
            output += index < dictionary.count - 1 ? ",\n" : "\n"
        }
        output += indent + "}"
    case let array as [Any]:
        guard !array.isEmpty else { output += "[]"; return }
        output += "[\n"
        for (index, element) in array.enumerated() {
            output += inner
            write(element, indent: inner, to: &output)
            output += index < array.count - 1 ? ",\n" : "\n"
        }
        output += indent + "]"
    case let string as String:
        output += quoted(string)
    case let number as NSNumber:
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            output += number.boolValue ? "true" : "false"
        } else {
            output += number.stringValue
        }
    default:
        output += "null"
    }
}

private func quoted(_ string: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return (try? encoder.encode(string)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
}
