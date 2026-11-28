import Foundation
import CoreFoundation

// A template may expose selected existing scalar POST fields, never URL,
// method, headers, object keys, nested values or authentication material.
enum StellaAPIFieldsError: LocalizedError {
    case invalid
    var errorDescription: String? { "Invalid API template or parameter values. Use only owner-enabled scalar fields with matching types." }
}
enum StellaAPIFields {
    enum Kind: String { case string, boolean, number }
    static func kind(_ value: Any) -> Kind? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .boolean }
            return number.doubleValue.isFinite ? .number : nil
        }
        if value is String { return .string }
        return nil
    }
    static func object(_ text: String) throws -> [String: Any] {
        guard text.utf8.count <= 16384,
              let data = text.data(using: .utf8),
              let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StellaAPIFieldsError.invalid
        }
        return value
    }
    static func validate(_ keys: [String], template: String, method: String) throws -> [String: String] {
        guard keys.count <= 6, Set(keys).count == keys.count else { throw StellaAPIFieldsError.invalid }
        if keys.isEmpty { return [:] }
        guard method == "POST" else { throw StellaAPIFieldsError.invalid }
        let base = try object(template)
        var types: [String: String] = [:]
        for key in keys {
            guard (1...64).contains(key.utf8.count), key.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
            }), let value = base[key], let type = kind(value) else { throw StellaAPIFieldsError.invalid }
            types[key] = type.rawValue
        }
        return types
    }
    static func render(template: String, method: String, allowed: [String], arguments: String?) throws -> String {
        let types = try validate(allowed, template: template, method: method)
        guard let arguments else {
            guard allowed.isEmpty else { throw StellaAPIFieldsError.invalid }
            return template
        }
        guard !allowed.isEmpty, arguments.utf8.count <= 4096 else { throw StellaAPIFieldsError.invalid }
        let values = try object(arguments)
        guard Set(values.keys) == Set(allowed) else { throw StellaAPIFieldsError.invalid }
        var base = try object(template)
        for (key, value) in values {
            guard let valueType = kind(value), valueType.rawValue == types[key] else { throw StellaAPIFieldsError.invalid }
            if let text = value as? String {
                guard text.count <= 500, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw StellaAPIFieldsError.invalid
                }
            }
            if valueType == .number, let number = value as? NSNumber {
                guard abs(number.doubleValue) <= 1_000_000_000 else { throw StellaAPIFieldsError.invalid }
            }
            base[key] = value
        }
        let data = try JSONSerialization.data(withJSONObject: base, options: [.sortedKeys, .prettyPrinted])
        // The entire parameterized request must fit in the confirmation preview.
        guard data.count <= 2048 else { throw StellaAPIFieldsError.invalid }
        return String(decoding: data, as: UTF8.self)
    }
}
