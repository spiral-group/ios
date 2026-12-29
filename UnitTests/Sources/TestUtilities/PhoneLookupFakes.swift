//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): a phone book and a platform for the tests of phone lookup. The rules are Rust's own.
//

import Combine
import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Synchronization

/// Each test's own files and keys, gone with it.
final nonisolated class TemporaryContactMatchFiles: Sendable {
    let directory = FileManager.default.temporaryDirectory.appending(path: "spiral-contacts-\(UUID().uuidString)", directoryHint: .isDirectory)
    let files: ContactMatchFiles
    private let keychainService = "test.spiralContacts.\(UUID().uuidString)"
    
    /// When each key kept may be read.
    var keyAccessibilities: [String] {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService, kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return [] }
        return (found as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccessible] as? String }
    }
    
    var names: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path())) ?? []
    }
    
    init() {
        files = ContactMatchFiles(directory: directory, keychainService: keychainService)
    }
    
    deinit {
        files.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }
}

final nonisolated class FakePhoneBook: PhoneBookProtocol {
    private struct State {
        var access: PhoneBookAccess
        var numbers: [PhoneBookNumber]
        var isUnreadable = false
        var region: String?
        var reads = 0
        var questions = 0
        var accessRequests = 0
    }
    
    private let state: Mutex<State>
    private nonisolated(unsafe) let changesSubject = PassthroughSubject<Void, Never>()
    let accessGivenWhenAsked: PhoneBookAccess
    
    init(access: PhoneBookAccess = .full, accessGivenWhenAsked: PhoneBookAccess = .full, numbers: [PhoneBookNumber] = []) {
        self.accessGivenWhenAsked = accessGivenWhenAsked
        state = Mutex(State(access: access, numbers: numbers))
    }
    
    var access: PhoneBookAccess {
        state.withLock { $0.access }
    }
    
    var changesPublisher: AnyPublisher<Void, Never> {
        changesSubject.eraseToAnyPublisher()
    }
    
    var reads: Int {
        state.withLock { $0.reads }
    }
    
    /// What a ring asked: each takes some two tenths of a second in a big book.
    var questions: Int {
        state.withLock { $0.questions }
    }
    
    var accessRequests: Int {
        state.withLock { $0.accessRequests }
    }
    
    /// `region`: the phone's own country, by which iOS reads a number without a code; until it is given, one none of the numbers is of.
    func change(access: PhoneBookAccess? = nil, numbers: [PhoneBookNumber]? = nil, isUnreadable: Bool = false, region: String? = nil) {
        state.withLock {
            $0.region = region ?? $0.region
            $0.access = access ?? $0.access
            $0.numbers = numbers ?? $0.numbers
            $0.isUnreadable = isUnreadable
        }
        changesSubject.send()
    }
    
    func requestAccess() async -> PhoneBookAccess {
        state.withLock {
            $0.accessRequests += 1
            $0.access = accessGivenWhenAsked
            return $0.access
        }
    }
    
    func numbers() async throws -> [PhoneBookNumber] {
        try state.withLock {
            $0.reads += 1
            if $0.isUnreadable { throw CocoaError(.fileReadUnknown) }
            return $0.numbers
        }
    }
    
    func names(ofContacts contactIDs: Set<String>) async throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: contactIDs.map { ($0, "Name of \($0)") })
    }
    
    func numbers(ofContact contactID: String) throws -> [String] {
        try state.withLock {
            $0.questions += 1
            if $0.isUnreadable { throw CocoaError(.fileReadUnknown) }
            return $0.numbers.filter { $0.contactID == contactID }.map(\.number)
        }
    }
    
    /// Its numbers are compared as they are written, as iOS does with one of another country than the phone's; and as the phone's own
    /// country reads them.
    func contacts(withNumber number: String) throws -> [PhoneBookContact] {
        try state.withLock { state in
            state.questions += 1
            if state.isUnreadable { throw CocoaError(.fileReadUnknown) }
            func read(_ written: String) -> String? {
                state.region.flatMap { PhoneNumberNormalizer().normalize([written], region: $0).first ?? nil }
            }
            let asked = read(number)
            return state.numbers.filter { $0.number == number || (asked != nil && read($0.number) == asked) }
                .map { found in
                    PhoneBookContact(id: found.contactID, name: "Name of \(found.contactID)", numbers: state.numbers.filter { $0.contactID == found.contactID }.map(\.number))
                }
        }
    }
}

/// The platform's phone routes.
@MainActor
final class FakePhonePlatform {
    /// Who has which number and may be found.
    var people: [String: String] = [:]
    var hasNumber = true
    var isReconfirmNeeded = false
    var isAvailable = true
    var isFindable = true
    var verifiedVia = "telegram"
    var remainingToday = 3000
    /// In place of the answer to requests of this kind: a refusal, no network.
    var statusAnswer: SpiralPhoneLookupAnswer?
    var changeAnswer: SpiralPhoneLookupAnswer?
    var lookupAnswers: [SpiralPhoneLookupAnswer] = []
    /// Runs before a request is answered: to hold it, or to change the world meanwhile.
    var willAnswer: ((PhoneLookupRequest) async -> Void)?
    
    private(set) var requests: [PhoneLookupRequest] = []
    
    var lookups: [[String]] {
        requests.compactMap { if case .lookup(let hashes) = $0 { hashes } else { nil } }
    }
    
    var statusReads: Int {
        requests.count { $0 == .readNumber }
    }
    
    func answer(to request: PhoneLookupRequest) async -> SpiralPhoneLookupAnswer {
        requests.append(request)
        await willAnswer?(request)
        switch request {
        case .readNumber:
            return statusAnswer ?? .http(status: 200, body: status)
        case .setFindable(let isFindable):
            if let changeAnswer { return changeAnswer }
            self.isFindable = isFindable
            return .http(status: 200, body: status)
        case .removeNumber:
            if let changeAnswer { return changeAnswer }
            hasNumber = false
            isReconfirmNeeded = false
            return .http(status: 204, body: "")
        case .lookup(let hashes):
            if !lookupAnswers.isEmpty { return lookupAnswers.removeFirst() }
            remainingToday -= hashes.count
            let matches = people.map { (Self.hash($0.key), $0.value) }.filter { hashes.contains($0.0) }.map { #"{"hash":"\#($0.0)","user_id":"\#($0.1)"}"# }
            return .http(status: 200, body: #"{"matches":[\#(matches.joined(separator: ","))],"remaining_today":\#(remainingToday),"resets_at":"2026-12-23T00:00:00Z"}"#)
        }
    }
    
    static func problem(_ status: UInt16, _ type: String) -> SpiralPhoneLookupAnswer {
        .http(status: status, body: #"{"type":"/errors/\#(type)","title":"x","status":\#(status)}"#)
    }
    
    /// ADR-0100 § 2, written here by itself so that a wrong hash finds nobody.
    static func hash(_ number: String) -> String {
        Data(SHA256.hash(data: Data("spiral-phone-hash:v1:\(number)".utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    
    private var status: String {
        let phone = hasNumber ? #"{"display":"+380 ••••••• 67","calling_code":"380","region":"UA","last_digits":"67","discoverable":\#(isFindable),"verified_at":"2026-12-21T10:15:00Z","verified_via":"\#(verifiedVia)"}"# : "null"
        return #"{"available":\#(isAvailable),"phone":\#(phone),"reconfirm_needed":\#(isReconfirmNeeded),"lookup":{"allowed":\#(hasNumber),"remaining_today":\#(max(0, remainingToday)),"resets_at":"2026-12-23T00:00:00Z"}}"#
    }
}
