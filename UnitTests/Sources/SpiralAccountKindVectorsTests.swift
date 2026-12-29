//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, SDK spiral.5): who an account is, by its Matrix ID
// (`account-kind-vectors.json`, the SDK's `crates/spiral-platform/tests/vectors/account-kind.json`, agreed with
// Android), run through the Rust FFI's `spiralAccountKind` and through the app's two questions of it: people search
// shows only people (`SpiralServiceAccount.isService`), presence and feed sharing leave out bridges (`isBridge`).
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

struct SpiralAccountKindVectorsTests {
    @Test
    func rustGivesEveryCaseTheAgreedKind() throws {
        let cases = try Self.cases()
        #expect(cases.count == 54)
        for vector in cases {
            let kind = spiralAccountKind(userId: vector.userId, ownServerName: vector.ownServerName)
            #expect(Self.name(kind) == vector.expect, "\(vector.name)")
        }
    }

    @Test
    func theAppsQuestionsReadTheKind() throws {
        for vector in try Self.cases() {
            #expect(SpiralServiceAccount.isService(vector.userId, ownServerName: vector.ownServerName) == (vector.expect != "person"),
                    "\(vector.name)")
            #expect(SpiralServiceAccount.isBridge(vector.userId, ownServerName: vector.ownServerName) == (vector.expect == "bridge"),
                    "\(vector.name)")
        }
    }

    @Test(arguments: [("@alice:spiral.md", "spiral.md"), ("@alice:localhost:8448", "localhost:8448"), ("alice", nil), ("@alice:", nil)])
    func theServerNameOfAnID(userID: String, serverName: String?) {
        #expect(SpiralServiceAccount.serverName(of: userID) == serverName)
    }

    // MARK: - The vectors

    /// The SDK's `account-kind.json` as it was agreed: a stale copy fails here.
    private static let vectorsSHA256 = "39c2c9400341558f4c435487b9a4b6544c68f860ba56838c95df0f2f50f1baaf"

    private static func name(_ kind: SpiralAccountKind) -> String {
        switch kind {
        case .person: "person"
        case .assistant: "assistant"
        case .agent: "agent"
        case .bridge: "bridge"
        case .service: "service"
        }
    }

    private static func cases() throws -> [Vector] {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "account-kind-vectors", withExtension: "json"))
        let data = try Data(contentsOf: url)
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == vectorsSHA256)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(File.self, from: data).cases
    }

    private final class BundleToken { }

    private struct File: Decodable {
        let cases: [Vector]
    }

    private struct Vector: Decodable {
        let name: String
        let userId: String
        let ownServerName: String
        let expect: String
    }
}
