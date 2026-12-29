//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md § 10): the rule agreed with Android (`age-gate-vectors.json`, the
// SDK's `age-gate.json`), run through the Rust FFI's `spiralAgeCheck`, which decides for both apps.
//

import CryptoKit
import Foundation
import MatrixRustSDK
import Testing

struct SpiralAgeGateVectorsTests {
    @Test
    func everyCaseGivesTheAgreedOutcome() throws {
        let cases = try Self.cases()
        #expect(cases.count == 308)
        for vector in cases {
            let outcome = try spiralAgeCheck(check: SpiralAgeCheck(law: vector.lawValue(),
                                                                   answer: vector.answerValue(),
                                                                   situation: vector.situationValue(),
                                                                   record: vector.record?.value(),
                                                                   nowMs: vector.nowMs,
                                                                   revision: vector.revision,
                                                                   isCheckAgain: vector.isCheckAgain))
            #expect(try outcome == SpiralAgeOutcome(decision: vector.decisionValue(), keep: vector.keep?.value(), requestAge: vector.requestAge), "\(vector.id)")
        }
    }
    
    /// The SDK's `age-gate.json` as it was agreed: a stale copy fails here.
    private static let vectorsSHA256 = "6d37a9a6421a6a0d7b5d6674d9a34aa5ee13a8d04ba82a6b0ab7661b2cc69787"
    
    private static func cases() throws -> [Vector] {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "age-gate-vectors", withExtension: "json"))
        let data = try Data(contentsOf: url)
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == vectorsSHA256)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([Vector].self, from: data)
    }
    
    private final class BundleToken { }
    
    private struct UnknownWord: Error { let word: String }
    
    private struct Record: Decodable {
        let adult: UInt32?
        let revision: UInt32?
        let closed: String?
        
        func value() throws -> SpiralAgeRecord {
            switch closed {
            case nil: try .adult(checkedOn: #require(adult), revision: #require(revision))
            case "refused": .closed(reason: .refused)
            case "not_shared": .closed(reason: .notShared)
            case "verification_needed": .closed(reason: .verificationNeeded)
            case let word?: throw UnknownWord(word: word)
            }
        }
    }
    
    private struct Vector: Decodable {
        let id: String
        let law: String
        let answer: String
        let lowerBound: Int32?
        let upperBound: Int32?
        let situation: String
        let record: Record?
        let nowMs: UInt64
        let revision: UInt32
        let isCheckAgain: Bool
        let decision: String
        let keep: Record?
        let requestAge: Bool
        
        func lawValue() throws -> SpiralAgeLaw {
            switch law {
            case "applies": .applies
            case "does_not_apply": .doesNotApply
            case "unknown": .unknown
            default: throw UnknownWord(word: law)
            }
        }
        
        func answerValue() throws -> SpiralAgeAnswer {
            switch answer {
            case "not_asked": .notAsked
            case "shared": .shared(lowerBound: lowerBound, upperBound: upperBound)
            case "not_shared": .notShared
            case "verification_needed": .verificationNeeded
            case "error": .error
            default: throw UnknownWord(word: answer)
            }
        }
        
        func situationValue() throws -> SpiralAgeSituation {
            switch situation {
            case "create_account": .createAccount
            case "sign_in": .signIn
            case "signed_in": .signedIn
            default: throw UnknownWord(word: situation)
            }
        }
        
        func decisionValue() throws -> SpiralAgeDecision {
            switch decision {
            case "allow": .allow
            case "allow_for_now": .allowForNow
            case "ask_to_share": .askToShare
            case "ask_to_verify": .askToVerify
            case "ask_to_try_again": .askToTryAgain
            case "refuse": .refuse
            default: throw UnknownWord(word: decision)
            }
        }
    }
}
