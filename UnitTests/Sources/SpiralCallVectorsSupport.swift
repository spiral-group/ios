//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// One of the SDK's golden vector files (`crates/spiral-platform/tests/vectors`), run through the Swift binding: the same
/// cases Rust and Android run. The hash is the file as it was agreed, so a stale copy fails before any case does.
struct SpiralCallVectors {
    let json: SpiralVectorObject
    let cases: [SpiralVectorObject]

    init(_ name: String, sha256: String) throws {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "\(name)-vectors", withExtension: "json"))
        let data = try Data(contentsOf: url)
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256)
        json = try SpiralVectorObject(#require(JSONSerialization.jsonObject(with: data) as? [String: Any]))
        cases = json.objects("cases")
    }

    /// Runs every case of the areas, and fails for an area with another number of cases or one nobody runs.
    func run(_ areas: [(name: String, count: Int, body: (SpiralVectorObject) throws -> String?)]) {
        #expect(Set(cases.map { $0.text("area") }) == Set(areas.map(\.name)))
        for area in areas {
            let cases = cases.filter { $0.text("area") == area.name }
            #expect(cases.count == area.count, "\(area.name)")
            for vector in cases {
                do {
                    let problem = try area.body(vector)
                    #expect(problem == nil, "\(area.name), \(vector.text("name")): \(problem ?? "")")
                } catch {
                    Issue.record("\(area.name), \(vector.text("name")): \(error)")
                }
            }
        }
    }

    private final class BundleToken { }
}

/// A JSON object of a vector file, read without ceremony: a field that isn't there is its empty value.
struct SpiralVectorObject {
    let fields: [String: Any]

    init(_ fields: [String: Any]) {
        self.fields = fields
    }

    subscript(_ key: String) -> Any? {
        fields[key].flatMap { $0 is NSNull ? nil : $0 }
    }

    func has(_ key: String) -> Bool {
        fields[key] != nil
    }

    func text(_ key: String) -> String {
        self[key] as? String ?? ""
    }

    func textOrNil(_ key: String) -> String? {
        self[key] as? String
    }

    func flag(_ key: String, default value: Bool = false) -> Bool {
        self[key] as? Bool ?? value
    }

    func time(_ key: String) -> UInt64 {
        timeOrNil(key) ?? 0
    }

    func timeOrNil(_ key: String) -> UInt64? {
        (self[key] as? NSNumber)?.uint64Value
    }

    func texts(_ key: String) -> [String] {
        self[key] as? [String] ?? []
    }

    func items(_ key: String) -> [Any] {
        self[key] as? [Any] ?? []
    }

    /// The rows of a table written as arrays; a null cell is nil.
    func rows(_ key: String) -> [[String?]] {
        items(key).compactMap { $0 as? [Any] }.map { $0.map { $0 as? String } }
    }

    func object(_ key: String) -> SpiralVectorObject {
        SpiralVectorObject(self[key] as? [String: Any] ?? [:])
    }

    func objects(_ key: String) -> [SpiralVectorObject] {
        items(key).compactMap { $0 as? [String: Any] }.map(SpiralVectorObject.init)
    }
}

/// What differs between an answer and the vector's, nil when nothing does. An object is compared by the keys the vector
/// names; everything else whole. `got` is built of dictionaries, arrays, strings, numbers, flags and nils.
func spiralDiffers(_ got: Any?, _ expected: Any?, at path: String = "") -> String? {
    let got = spiralUnwrapped(got)
    let expected = spiralUnwrapped(expected)
    switch (got, expected) {
    case (nil, nil):
        return nil
    case (let got as [String: Any?], let expected as [String: Any]):
        for (key, value) in expected.sorted(by: { $0.key < $1.key }) {
            guard got.keys.contains(key) else { return "\(path).\(key): the test doesn't read it" }
            if let problem = spiralDiffers(got[key] ?? nil, value, at: "\(path).\(key)") { return problem }
        }
        return nil
    case (let got as [Any?], let expected as [Any]):
        guard got.count == expected.count else { return "\(path): \(got) isn't \(expected)" }
        for (index, value) in expected.enumerated() {
            if let problem = spiralDiffers(got[index], value, at: "\(path)[\(index)]") { return problem }
        }
        return nil
    case (let got as String, let expected as String):
        return got == expected ? nil : "\(path): \(got) isn't \(expected)"
    case (let got as Bool, let expected as Bool):
        return got == expected ? nil : "\(path): \(got) isn't \(expected)"
    default:
        if let got = spiralNumber(got), let expected = spiralNumber(expected), abs(got - expected) < 0.0001 { return nil }
        return "\(path): \(got ?? "nil") isn't \(expected ?? "nil")"
    }
}

private func spiralUnwrapped(_ value: Any?) -> Any? {
    guard let value, !(value is NSNull) else { return nil }
    let mirror = Mirror(reflecting: value)
    guard mirror.displayStyle == .optional else { return value }
    return mirror.children.first.flatMap { spiralUnwrapped($0.value) }
}

private func spiralNumber(_ value: Any?) -> Double? {
    switch value {
    case let value as UInt64: Double(value)
    case let value as Int64: Double(value)
    case let value as UInt32: Double(value)
    case let value as Int32: Double(value)
    case let value as UInt16: Double(value)
    case let value as Int: Double(value)
    case let value as Float: Double(value)
    case let value as Double: value
    case let value as NSNumber: value.doubleValue
    default: nil
    }
}

// MARK: - The call's facts, as the vectors write them

enum SpiralCallVectorFacts {
    /// An agent's document: an object, its raw text, or none.
    static func document(_ value: Any?) throws -> String? {
        switch value {
        case let text as String: text
        case let object as [String: Any]: try String(decoding: JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
        default: nil
        }
    }

    /// `[user, identity, language]`.
    static func memberships(_ call: SpiralVectorObject) -> [MatrixRtcMembership] {
        call.rows("memberships").map { MatrixRtcMembership(userId: $0[0] ?? "", deviceId: "", identity: $0[1] ?? "", language: $0.count > 2 ? $0[2] : nil) }
    }

    static func participants(_ call: SpiralVectorObject, documents: SpiralVectorObject = .init([:])) throws -> [SpiralCallParticipant] {
        try call.objects("participants").map { participant in
            // A document's name, or the document itself.
            let state = participant["state"].flatMap { value in (value as? String).flatMap { documents[$0] } ?? value }
            return try SpiralCallParticipant(identity: participant.text("identity"),
                                             isLivekitAgent: participant.flag("agent"),
                                             agentState: document(state),
                                             isSpeaking: participant.flag("speaking"))
        }
    }

    static func listeningInputs(_ call: SpiralVectorObject, documents: SpiralVectorObject = .init([:])) throws -> SpiralCallListeningInputs {
        try SpiralCallListeningInputs(ownUserId: call.text("me"),
                                      choice: call.textOrNil("choice"),
                                      isCallEncrypted: call.flag("encrypted"),
                                      memberships: memberships(call),
                                      participants: participants(call, documents: documents),
                                      tracks: call.objects("tracks").enumerated().map { index, track in
                                          SpiralCallAudioPublication(identity: track.text("identity"),
                                                                     sid: "TR_\(index)",
                                                                     name: track.text("name"),
                                                                     isScreenShareAudio: track.flag("screen_share_audio"),
                                                                     isSubscribed: track.flag("subscribed", default: true),
                                                                     isMuted: track.flag("muted"),
                                                                     isEncrypted: track.flag("encrypted", default: true))
                                      })
    }

    static func gains(_ listening: SpiralCallListening) -> [Any?] {
        listening.trackGains.map { [$0.sid, Double($0.gain)] as [Any?] }
    }
}
