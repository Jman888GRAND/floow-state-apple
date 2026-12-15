import Foundation
import Testing
@testable import FloowKit

enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSONValue? {
        get { if case .object(let o) = self { o[key] } else { nil } }
        set {
            guard case .object(var o) = self else { return }
            o[key] = newValue
            self = .object(o)
        }
    }

    var string: String? { if case .string(let s) = self { s } else { nil } }
    var array: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
    var object: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }

    static func parse(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }
}

func json<T: Encodable>(_ value: T) -> JSONValue? {
    guard let data = try? JSONEncoder().encode(value) else { return nil }
    return try? JSONValue.parse(data)
}

func decoded<T: Decodable>(_ type: T.Type, _ value: JSONValue) -> T? {
    guard let data = try? JSONEncoder().encode(value) else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
}

enum Schema {
    static let root: JSONValue = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // FloowKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // FloowKit
            .deletingLastPathComponent() // repository root
            .appendingPathComponent("Schema/api-schema.json")
        return try! JSONValue.parse(Data(contentsOf: url))
    }()

    static var shapes: [String: JSONValue] { root["shapes"]?.object ?? [:] }

    static var routes: [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for route in root["routes"]?.array ?? [] {
            out["\(route["method"]?.string ?? "") \(route["path"]?.string ?? "")"] = route
        }
        return out
    }

    static func resolve(_ node: JSONValue) -> JSONValue {
        if let ref = node["ref"]?.string {
            guard let shape = shapes[ref] else {
                Issue.record("schema ref \(ref) has no shape")
                return .object([:])
            }
            return resolve(shape)
        }
        return node
    }

    // A value with every property present and non-null, as the server could send it.
    static func sample(_ node: JSONValue) -> JSONValue {
        let node = resolve(node)
        if let first = node["enum"]?.array?.first { return first }
        switch node["type"]?.string {
        case "string": return .string("s")
        case "integer": return .int(1_765_000_000_000)
        case "boolean": return .bool(true)
        case "array": return .array([sample(node["items"] ?? .null)])
        default: return .object((node["properties"]?.object ?? [:]).mapValues(sample))
        }
    }

    // Shapes that can come back from the API, directly or inside another shape.
    static func responseShapes() -> Set<String> {
        var found: Set<String> = []
        func walk(_ node: JSONValue) {
            if let ref = node["ref"]?.string, found.insert(ref).inserted, let shape = shapes[ref] { walk(shape) }
            for child in (node["properties"]?.object ?? [:]).values { walk(child) }
            if let items = node["items"] { walk(items) }
        }
        for route in routes.values {
            for response in (route["responses"]?.object ?? [:]).values { walk(response) }
        }
        return found
    }

    /// Whether an enumLocations key is inside something the API sends back.
    static func isResponse(_ location: String, responseShapes: Set<String>) -> Bool {
        let parts = location.split(separator: " ")
        if parts.count == 3 {
            return Int(parts[2].prefix { $0 != "." }) != nil
        }
        return responseShapes.contains(String(location.prefix { $0 != "." }))
    }

    // Every enum in the schema, keyed by where it sits: "Shape.prop" or "METHOD /path part.prop".
    static func enumLocations() -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        func walk(_ node: JSONValue, _ path: String) {
            if let values = node["enum"]?.array { out[path] = Set(values.compactMap(\.string)) }
            for (key, child) in node["properties"]?.object ?? [:] { walk(child, "\(path).\(key)") }
            if let items = node["items"] { walk(items, "\(path)[]") }
        }
        for (name, shape) in shapes { walk(shape, name) }
        for (id, route) in routes {
            if let request = route["request"], request["oneOf"] == nil { walk(request, "\(id) request") }
            if let query = route["query"] { walk(query, "\(id) query") }
            for (status, response) in route["responses"]?.object ?? [:] { walk(response, "\(id) \(status)") }
        }
        return out
    }
}

/// Fails unless `T` has exactly the schema node's keys, accepts a missing or null value only where the
/// schema allows one (not required, or nullable), and accepts exactly the schema's enum values.
func checkModel<T: Codable>(_ type: T.Type, _ node: JSONValue, _ at: String,
                            sourceLocation: SourceLocation = #_sourceLocation) {
    let shape = Schema.resolve(node)
    let properties = shape["properties"]?.object ?? [:]
    let required = Set(shape["required"]?.array?.compactMap(\.string) ?? [])
    let name = "\(at) (\(T.self))"
    #expect(required.isSubset(of: Set(properties.keys)), "\(name): required names a missing property", sourceLocation: sourceLocation)

    let full = Schema.sample(shape)
    guard let value = decoded(T.self, full) else {
        Issue.record("\(name) does not decode a value with every schema property", sourceLocation: sourceLocation)
        return
    }
    #expect(Mirror(reflecting: value).children.count == properties.count,
            "\(name) stored properties differ from the schema's \(properties.keys.sorted())", sourceLocation: sourceLocation)
    #expect(json(value) == full, "\(name) does not encode back to the schema's keys", sourceLocation: sourceLocation)

    for (key, property) in properties {
        let optional = !required.contains(key) || property["nullable"] == .bool(true)
        var missing = full
        missing[key] = nil
        #expect((decoded(T.self, missing) != nil) == optional,
                "\(name).\(key): missing key should \(optional ? "decode" : "fail")", sourceLocation: sourceLocation)
        var null = full
        null[key] = .null
        #expect((decoded(T.self, null) != nil) == optional,
                "\(name).\(key): null should \(optional ? "decode" : "fail")", sourceLocation: sourceLocation)

        if let values = property["enum"]?.array {
            for v in values {
                var one = full
                one[key] = v
                #expect(decoded(T.self, one).flatMap(json) == one, "\(name).\(key): \(v) does not round-trip", sourceLocation: sourceLocation)
            }
            var unknown = full
            unknown[key] = .string("not_in_schema")
            if unknownCatchingLocations.contains("\(node["ref"]?.string ?? at).\(key)") {
                #expect(decoded(T.self, unknown).flatMap(json)?[key] == .string("unknown"),
                        "\(name).\(key): a value outside the enum should decode as unknown", sourceLocation: sourceLocation)
            } else {
                #expect(decoded(T.self, unknown) == nil, "\(name).\(key) accepts a value outside the enum", sourceLocation: sourceLocation)
            }
        }
    }
}
