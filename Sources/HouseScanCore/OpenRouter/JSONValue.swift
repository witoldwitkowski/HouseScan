import Foundation

/// A JSON value, used to build the response schemas sent to OpenRouter and to carry
/// loosely-typed fields back.
public enum JSONValue: Codable, Sendable, Hashable, ExpressibleByStringLiteral,
                       ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
                       ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: - Literals

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }

    // MARK: - Codable

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let d = try? c.decode(Double.self) { self = .number(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        if let o = try? c.decode([String: JSONValue].self) { self = .object(o); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unrecognized JSON value")
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let d):
            // Encode whole numbers as integers, which JSON Schema validators prefer.
            if d == d.rounded(), abs(d) < 1e15 { try c.encode(Int(d)) } else { try c.encode(d) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    // MARK: - Access

    public var stringValue: String? { if case .string(let s) = self { s } else { nil } }
    public var doubleValue: Double? { if case .number(let d) = self { d } else { nil } }
    public var intValue: Int? { doubleValue.map(Int.init) }
    public var boolValue: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }

    public subscript(key: String) -> JSONValue? { objectValue?[key] }

    // MARK: - Schema building helpers

    /// A JSON Schema object with the given properties; every one is required, which is what
    /// strict structured outputs demand.
    public static func schemaObject(
        _ properties: [String: JSONValue],
        required: [String]? = nil,
        additionalProperties: Bool = false
    ) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array((required ?? properties.keys.sorted()).map { .string($0) }),
            "additionalProperties": .bool(additionalProperties),
        ])
    }

    public static func schemaString(_ description: String, enumValues: [String]? = nil) -> JSONValue {
        var o: [String: JSONValue] = [
            "type": .string("string"),
            "description": .string(description),
        ]
        if let enumValues {
            o["enum"] = .array(enumValues.map { .string($0) })
        }
        return .object(o)
    }

    public static func schemaNumber(_ description: String) -> JSONValue {
        .object(["type": .string("number"), "description": .string(description)])
    }

    public static func schemaInteger(_ description: String) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }

    public static func schemaBool(_ description: String) -> JSONValue {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    public static func schemaArray(of items: JSONValue, _ description: String) -> JSONValue {
        .object([
            "type": .string("array"),
            "description": .string(description),
            "items": items,
        ])
    }

    /// A field that may also be null, which strict mode expresses as a type union.
    public static func schemaNullable(_ inner: JSONValue, type: String) -> JSONValue {
        guard var o = inner.objectValue else { return inner }
        o["type"] = .array([.string(type), .string("null")])
        return .object(o)
    }

    /// Pretty-printed JSON, for prompts and for writing schemas to disk.
    public func prettyPrinted() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    /// Compact JSON, for sending.
    public func compact() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}
