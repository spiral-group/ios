//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.28): whether a published post's manifest `origin` is its generation thread
// (`post-draft-origin-vectors.json`, the crate's `crates/spiral-app-artifact/tests/data/` at SDK `62f8b6705`, the same
// file as docs `DESIGNS/android/`, agreed with Android 2026-12-09 and written by hand from the rule), run through the
// Rust FFI's `spiralPostOriginCheck` as the app maps it. What the app gathers for the question is
// `SpiralAppPostOriginTests`.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@Suite
struct SpiralPostOriginCheckVectorsTests {
    @Test
    func everyCaseGivesTheAgreedAnswer() throws {
        let cases = try Self.cases.get()
        #expect(cases.count == 51)
        var failures: [String] = []
        for vector in cases {
            let name = vector["name"] as? String ?? "?"
            do {
                let origin = try (vector["origin"] as? [String: Any]).orThrowOrigin("\(name): no origin")
                let answer = try spiralPostOriginCheck(origin: SpiralPostOrigin(roomId: (origin["room_id"] as? String).orThrowOrigin("\(name): no room_id"),
                                                                                threadRoot: (origin["thread_root"] as? String).orThrowOrigin("\(name): no thread_root")),
                                                       agentDms: Self.agentDMs(vector["agent_dms"], name: name),
                                                       rootEvent: Self.rootEvent(vector["root_event"], name: name),
                                                       ownUserId: (vector["own_user_id"] as? String).orThrowOrigin("\(name): no own_user_id"))
                let expected = try (vector["expect"] as? String).orThrowOrigin("\(name): no expect")
                if Self.name(of: answer) != expected {
                    failures.append("\(name): \(Self.name(of: answer)) ≠ \(expected)")
                }
            } catch {
                failures.append("\(error)")
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    // MARK: - Helpers

    /// `post-draft-origin-vectors.json` as the posts crate holds it at SDK `62f8b6705`, the commit spiral.28 is built
    /// from (`crates/spiral-app-artifact/tests/data/SHA256`), and as the docs copy is.
    private static let vectorsSHA256 = "1eeb348ac9c951ee9d0857cfc7fa9381538218f4ac830f7f2fc502cee8dc7223"

    private static let cases: Result<[[String: Any]], Error> = Result {
        let url = try Bundle(for: OriginCheckVectorsBundleToken.self).url(forResource: "post-draft-origin-vectors", withExtension: "json")
            .orThrowOrigin("post-draft-origin-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw OriginCheckFailure("the vectors are not the agreed ones: \(digest)") }
        let file = try (JSONDecoder().decode(VectorJSON.self, from: data).value as? [String: Any]).orThrowOrigin("the vectors are not an object")
        return try (file["origin_check"] as? [[String: Any]]).orThrowOrigin("the vectors have no cases")
    }

    /// The agent DMs as the file writes them: `[{agent_user_id, owner_dm_room_id}]`.
    private static func agentDMs(_ value: Any?, name: String) throws -> [SpiralPostAgentDm] {
        let pairs = try (value as? [[String: Any]]).orThrowOrigin("\(name): no agent_dms")
        return try pairs.map { pair in
            try SpiralPostAgentDm(agentUserId: (pair["agent_user_id"] as? String).orThrowOrigin("\(name): a pair has no agent_user_id"),
                                  ownerDmRoomId: (pair["owner_dm_room_id"] as? String).orThrowOrigin("\(name): a pair has no owner_dm_room_id"))
        }
    }

    /// The root as the file writes it: null, a string, or parts concatenated in order (`{"text"}`, `{"repeat", "count"}`).
    private static func rootEvent(_ value: Any?, name: String) throws -> String? {
        if value is NSNull { return nil }
        if let text = value as? String { return text }
        let parts = try (value as? [[String: Any]]).orThrowOrigin("\(name): root_event is neither null, a string nor parts")
        return try parts.map { part in
            if let text = part["text"] as? String { return text }
            let repeated = try (part["repeat"] as? String).orThrowOrigin("\(name): a part is neither text nor repeat")
            let count = try (part["count"] as? Int).orThrowOrigin("\(name): a repeat has no count")
            return String(repeating: repeated, count: count)
        }.joined()
    }

    private static func name(of answer: SpiralPostOriginCheck) -> String {
        switch answer {
        case .thread: "thread"
        case .notThread: "not_thread"
        case .rootNotAtHand: "root_not_at_hand"
        }
    }
}

private final class OriginCheckVectorsBundleToken { }

private struct OriginCheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) {
        self.description = description
    }
}

private extension Optional {
    func orThrowOrigin(_ message: String) throws -> Wrapped {
        guard let self else { throw OriginCheckFailure(message) }
        return self
    }
}
