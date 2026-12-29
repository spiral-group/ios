//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): phone lookup's rules agreed with Android (`phone-lookup-vectors.json`, the SDK's
// `phone-lookup.json`), run through the Rust FFI, which decides for both apps.
//

import CryptoKit
import Foundation
import MatrixRustSDK
import Testing

struct SpiralPhoneLookupVectorsTests {
    private typealias JSON = [String: Any]
    
    /// The SDK's `phone-lookup.json` as it was agreed: a stale copy fails here.
    private static let vectorsSHA256 = "dc46758f7a0a4cf1a53ae9bfda27af7f28f7f1177e464c7eca058ca63a959ef3"
    private static let areas = ["hash": 5, "e164": 18, "failure": 27, "refusal": 13, "round": 58, "rounds": 56, "profile": 9, "people": 2]
    /// A memory that nothing is in yet, with the secret of the SDK's own runner: the SDK makes a random one where there is no
    /// memory, and two numbers in thousands may share a mark, which ones being up to the secret.
    private static let freshMemory = #"{"v":1,"secret":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc","at":null,"spent_until":null,"paused_until":null,"region":null,"asked":"","waiting":""}"#
    
    @Test
    func everyCaseGivesTheAgreedAnswer() throws {
        let cases = try Self.cases()
        #expect(Dictionary(grouping: cases) { $0["area"] as? String ?? "" }.mapValues(\.count) == Self.areas)
        for vector in cases {
            let id = Comment(rawValue: vector["id"] as? String ?? "")
            switch vector["area"] as? String {
            case "hash": try expectHash(vector, id)
            case "e164": try #expect(spiralPhoneIsE164(number: #require(vector["number"] as? String)) == vector["is_e164"] as? Bool, id)
            case "failure":
                let failure = try spiralPhoneLookupFailure(answer: Self.answer(#require(vector["answer"])))
                #expect(Self.text(failure.map(Self.json) ?? NSNull()) == Self.text(vector["failure"]), id)
            case "refusal":
                let refusal = try spiralPhoneLookupRefusal(status: Self.answer(#require(vector["status"])))
                #expect(Self.text(refusal.map(Self.json) ?? NSNull()) == Self.text(vector["refusal"]), id)
            case "round": _ = try expectRound(vector, memory: Self.freshMemory, id)
            case "rounds":
                // Each with the memory the ones before it left.
                var memory = Self.freshMemory
                for round in try #require(vector["rounds"] as? [JSON]) {
                    memory = try expectRound(round, memory: memory, id)
                }
            case "profile": try #expect(spiralContactMatchStays(profile: Self.profile(vector["answer"])) == vector["stays"] as? Bool, id)
            case "people":
                let userIDs = try #require(vector["user_ids"] as? [String])
                #expect(spiralContactProfilesToCheck(userIds: userIDs) == vector["people"] as? [String], id)
            default: Issue.record("No test runs \(id)")
            }
        }
    }
    
    /// The hash isn't exported by itself: it is what a round of one number sends.
    private func expectHash(_ vector: JSON, _ id: Comment) throws {
        let round = SpiralPhoneLookupRound(start: .init(canReadContacts: true, reason: .refreshed, nowMs: 0, memory: nil, lastStatus: nil))
        _ = round.start()
        let status = #"{"available":true,"phone":{"region":"UA"},"lookup":{"allowed":true,"remaining_today":3000,"resets_at":"2026-12-22T00:00:00Z"}}"#
        _ = round.status(answer: .http(status: 200, body: status))
        let entry = try SpiralPhoneBookEntry(contact: 0, number: #require(vector["number"] as? String))
        let hash = try #require(vector["hash"] as? String)
        #expect(round.book(entries: [entry], stored: [], cursor: nil) == .lookup(batch: 1, hashes: [hash]), id)
    }
    
    /// Gives back the memory it leaves.
    private func expectRound(_ vector: JSON, memory: String, _ id: Comment) throws -> String {
        let given = try #require(vector["given"] as? JSON)
        var memory = given["memory"] as? String ?? memory
        let reason: SpiralPhoneLookupReason = switch given["reason"] as? String {
        case "opened": .opened
        case "book_changed": .bookChanged
        default: .refreshed
        }
        let lastStatus = try given["last_status"].flatMap { $0 is NSNull ? nil : $0 }.map(Self.answer)
        let round = SpiralPhoneLookupRound(start: .init(canReadContacts: given["can_read_contacts"] as? Bool ?? true,
                                                        reason: reason,
                                                        nowMs: (given["now"] as? NSNumber)?.int64Value ?? 1_797_800_000_000,
                                                        memory: memory,
                                                        lastStatus: lastStatus))
        for step in try #require(vector["steps"] as? [JSON]) {
            let got = try Self.take(#require(step["do"]), in: round)
            let expected = step["expect"]
            #expect(Self.text(got.map { Self.json($0, as: expected) } ?? NSNull()) == Self.text(Self.sorted(expected)), id)
            guard case .done(let outcome) = got else { continue }
            switch outcome.store {
            case .leave: break
            case .empty: memory = Self.freshMemory
            case .remember(let new), .write(_, let new, _, _): memory = new
            }
        }
        return memory
    }
    
    private static func take(_ call: Any, in round: SpiralPhoneLookupRound) throws -> SpiralPhoneLookupStep? {
        if let word = call as? String {
            return word == "start" ? round.start() : round.bookUnreadable()
        }
        let call = try #require(call as? JSON)
        if let status = call["status"] {
            return try round.status(answer: answer(status))
        }
        if let given = call["answer"] {
            return try round.answer(batch: #require(call["batch"] as? NSNumber).uint32Value, answer: answer(given))
        }
        let book = try #require(call["book"] as? JSON)
        let stored = try #require(book["stored"] as? [JSON]).map {
            try SpiralStoredContactMatch(id: #require($0["id"] as? String), contact: ($0["contact"] as? NSNumber)?.uint32Value,
                                         number: #require($0["number"] as? String), userId: #require($0["user_id"] as? String))
        }
        return try round.book(entries: entries(book["entries"]), stored: stored, cursor: book["cursor"] as? String)
    }
    
    private static func entries(_ given: Any?) throws -> [SpiralPhoneBookEntry] {
        if let list = given as? [[Any]] {
            return try list.map { try SpiralPhoneBookEntry(contact: #require($0[0] as? NSNumber).uint32Value, number: #require($0[1] as? String)) }
        }
        let many = try #require(given as? JSON)
        let digits = try #require(many["digits"] as? Int)
        let prefix = try #require(many["prefix"] as? String)
        return try (0..<#require(many["count"] as? Int)).map { place in
            let number = String(place)
            return SpiralPhoneBookEntry(contact: UInt32(place), number: prefix + String(repeating: "0", count: max(0, digits - number.count)) + number)
        }
    }
    
    private static func answer(_ given: Any) throws -> SpiralPhoneLookupAnswer {
        if let word = given as? String {
            return word == "no_platform" ? .noPlatform : .notSent
        }
        let given = try #require(given as? JSON)
        if let http = given["http"] as? [Any] {
            let body = try (http[1] as? String) ?? String(decoding: JSONSerialization.data(withJSONObject: http[1]), as: UTF8.self)
            return try .http(status: #require(http[0] as? NSNumber).uint16Value, body: body, retryAfterS: http.count > 2 ? (http[2] as? NSNumber)?.uint32Value : nil)
        }
        return try .noAnswer(mayHaveBeenSent: #require((given["no_answer"] as? JSON)?["may_have_been_sent"] as? Bool))
    }
    
    private static func profile(_ given: Any?) -> SpiralContactProfileAnswer {
        if let errcode = (given as? JSON)?["refused"] as? String {
            return .refused(errcode: errcode)
        }
        return given as? String == "found" ? .found : .noAnswer
    }
    
    // MARK: - In the words of the vectors
    
    private static func json(_ failure: SpiralPhoneLookupFailure) -> Any {
        switch failure {
        case .unavailable: "unavailable"
        case .numberRequired: "number_required"
        case .notForThisAccount: "not_for_this_account"
        case .quotaReached(let remaining, let resetsAtMs): ["quota_reached": ["remaining": orNull(remaining), "resets_at_ms": orNull(resetsAtMs)]]
        case .batchTooLarge: "batch_too_large"
        case .invalidRequest: "invalid_request"
        case .unauthorized: "unauthorized"
        case .network(let mayHaveBeenSent): ["network": ["may_have_been_sent": mayHaveBeenSent]]
        case .server(let status): ["server": orNull(status)]
        }
    }
    
    private static func json(_ step: SpiralPhoneLookupStep, as expected: Any?) -> Any {
        switch step {
        case .readStatus:
            return "read_status"
        case .readBook(let region):
            return ["read_book": ["region": orNull(region)]]
        case .lookup(let batch, let hashes):
            if ((expected as? JSON)?["lookup"] as? JSON)?["count"] == nil {
                return ["lookup": ["batch": batch, "hashes": hashes]]
            }
            return ["lookup": ["batch": batch, "count": hashes.count, "first": orNull(hashes.first), "last": orNull(hashes.last)]]
        case .done(let outcome):
            let result: Any = switch outcome.result {
            case .matched(let notAsked, let resetsAtMs): ["matched": ["not_asked": notAsked, "resets_at_ms": orNull(resetsAtMs)]]
            case .nothingToAsk: "nothing_to_ask"
            case .noContactsPermission: "no_contacts_permission"
            case .numberRequired: "number_required"
            case .unavailable: "unavailable"
            case .notForThisAccount: "not_for_this_account"
            case .bookUnreadable: "book_unreadable"
            case .failed(let failure): ["failed": json(failure)]
            }
            let store: Any = switch outcome.store {
            case .leave: "leave"
            case .empty: "empty"
            case .remember: "remember"
            case .write(let cursor, _, let keep, let add):
                ["write": ["cursor": orNull(cursor), "keep": keep, "add": add.map { [$0.entry, $0.userId] as [Any] }]]
            }
            return sorted(["done": ["result": result, "store": store, "check_profiles": outcome.checkProfiles]]) ?? NSNull()
        }
    }
    
    private static func orNull(_ value: Any?) -> Any {
        value ?? NSNull()
    }
    
    /// What goes into the store, and whose profiles are read, in one order.
    private static func sorted(_ step: Any?) -> Any? {
        guard var step = step as? JSON, var done = step["done"] as? JSON else { return step }
        func inOrder(_ list: Any?) -> [Any] {
            (list as? [Any] ?? []).sorted { text($0) < text($1) }
        }
        if var store = done["store"] as? JSON, var write = store["write"] as? JSON {
            write["keep"] = inOrder(write["keep"])
            write["add"] = inOrder(write["add"])
            store["write"] = write
            done["store"] = store
        }
        done["check_profiles"] = inOrder(done["check_profiles"])
        step["done"] = done
        return step
    }
    
    private static func text(_ json: Any?) -> String {
        let data = try? JSONSerialization.data(withJSONObject: json ?? NSNull(), options: [.fragmentsAllowed, .sortedKeys])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
    
    private static func cases() throws -> [JSON] {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "phone-lookup-vectors", withExtension: "json"))
        let data = try Data(contentsOf: url)
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == vectorsSHA256)
        return try #require((JSONSerialization.jsonObject(with: data) as? JSON)?["cases"] as? [JSON])
    }
    
    private final class BundleToken { }
}
