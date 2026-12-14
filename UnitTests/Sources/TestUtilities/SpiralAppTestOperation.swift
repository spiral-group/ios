//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 7): an operation as an app writes it,
// for the tests. The app no longer reads operations — the shared Rust crate
// does — so a test writes the `op` JSON text the bridge would hand over, and
// this only spells it. Numbers are written as given (`-0`, `0.5`, `1e+308`),
// because what the number rule refuses is the text every reader parses.
//

import Foundation
import MatrixRustSDK
@testable import Spiral

indirect enum SpiralAppTestValue {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SpiralAppTestValue])
    case object([String: SpiralAppTestValue])

    var json: String {
        switch self {
        case .null: "null"
        case .bool(let value): value ? "true" : "false"
        case .number(let value): Self.numberText(value)
        case .string(let value): Self.stringText(value)
        case .array(let items): "[" + items.map(\.json).joined(separator: ",") + "]"
        case .object(let members):
            "{" + members.keys.sorted().map { Self.stringText($0) + ":" + members[$0]!.json }.joined(separator: ",") + "}"
        }
    }

    static func numberText(_ value: Double) -> String {
        if value == 0, value.sign == .minus { return "-0" }
        if value.rounded() == value, abs(value) < 1e18 { return String(Int64(value)) }
        return "\(value)"
    }

    static func stringText(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

enum SpiralAppTestOperation {
    case set(path: [String], value: SpiralAppTestValue)
    case setIfAbsent(path: [String], value: SpiralAppTestValue)
    case delete(path: [String])
    case increment(path: [String], by: Double)
    case listAppend(path: [String], item: SpiralAppTestValue)
    case listRemove(path: [String], id: String)
    case batch([SpiralAppTestOperation])

    var json: String {
        func path(_ components: [String]) -> String {
            SpiralAppTestValue.array(components.map(SpiralAppTestValue.string)).json
        }
        return switch self {
        case .set(let at, let value): #"{"set":{"path":\#(path(at)),"value":\#(value.json)}}"#
        case .setIfAbsent(let at, let value): #"{"setIfAbsent":{"path":\#(path(at)),"value":\#(value.json)}}"#
        case .delete(let at): #"{"del":{"path":\#(path(at))}}"#
        case .increment(let at, let by): #"{"incr":{"path":\#(path(at)),"by":\#(SpiralAppTestValue.numberText(by))}}"#
        case .listAppend(let at, let item): #"{"listAppend":{"path":\#(path(at)),"item":\#(item.json)}}"#
        case .listRemove(let at, let id): #"{"listRemove":{"path":\#(path(at)),"id":\#(SpiralAppTestValue.stringText(id))}}"#
        case .batch(let members): #"{"batch":{"ops":[\#(members.map(\.json).joined(separator: ","))]}}"#
        }
    }
}

extension SpiralAppPostSession {
    func apply(_ operation: SpiralAppTestOperation,
               summary: [String: Any]? = nil,
               touched: Bool = true) async -> Result<Void, SpiralAppPostError> {
        await apply(operationJSON: operation.json, summaryJSON: summary.map { SpiralAppWireJSON.text($0) ?? "" }, touched: touched)
    }
}

extension SpiralAppStateReader.Snapshot {
    /// The state as an object, for comparing whole states in a test.
    var object: [String: Any] {
        state as? [String: Any] ?? [:]
    }

    /// The state of a post whose every value is a whole number.
    var numbers: [String: Int] {
        object.compactMapValues { ($0 as? NSNumber)?.intValue }
    }
}

extension SpiralAppSessionProtocol {
    /// One bridge call from a post granted all nine capabilities, as a
    /// catalogue template is: the arguments as the frame wrote them.
    func answer(method: String, args: Data, activation: SpiralAppActivation) async -> String {
        await answer(method: method, argsJSON: String(decoding: args, as: UTF8.self), granted: spiralPostCapabilities(), activation: activation)
    }
}
