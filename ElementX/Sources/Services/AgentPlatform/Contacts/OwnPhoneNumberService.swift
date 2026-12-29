//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100): the account's own phone number, as the platform has it.
//

import Combine
import Foundation
import MatrixRustSDK

/// The account's own number, as it may be shown: the platform keeps no more of it.
nonisolated struct OwnPhoneNumber: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The platform's mask, the calling code and the last two digits, to be shown as it is.
    let display: String
    /// People who have the number find the account by it.
    let isFindable: Bool
    /// `false` also for a way this build doesn't know: then none is named.
    let isConfirmedInTelegram: Bool
    
    var description: String {
        "OwnPhoneNumber(…)"
    }

    var debugDescription: String {
        description
    }
}

nonisolated enum OwnPhoneNumberState: Equatable {
    /// Nothing was ever read. That says nothing of the server or the number: what depends on it isn't shown.
    case unknown
    /// Phone numbers are off on this server, or not for this account: the whole feature is hidden.
    case unavailable
    /// No number. `isReconfirmNeeded`: the platform had to forget it (ADR-0100, answer 10) and the person may be asked to
    /// confirm it again; `remove()` is their «no».
    case missing(isReconfirmNeeded: Bool)
    /// The account has a number. `number` is `nil` until this launch has read it: only that there is one is kept between two.
    /// `canLookUp`: whether the account may look its contacts up now.
    case added(OwnPhoneNumber?, canLookUp: Bool)
    
    /// The server has phone numbers for this account, so their screens show.
    var isOffered: Bool {
        switch self {
        case .unknown, .unavailable: false
        case .missing, .added: true
        }
    }
    
    var canLookUp: Bool {
        if case .added(_, let canLookUp) = self { canLookUp } else { false }
    }
}

// sourcery: AutoMockable
/// It belongs to the account, whichever phone it was added on, and may go without this one: read it each time a screen that
/// depends on it is shown.
protocol OwnPhoneNumberServiceProtocol: AnyObject {
    var statePublisher: CurrentValuePublisher<OwnPhoneNumberState, Never> { get }
    
    /// Reads it. `false` when that failed: the state stays as it was.
    @discardableResult
    func refresh() async -> Bool
    
    /// Whether people who have the number find the account by it. `false` when it wasn't changed, or it isn't known whether
    /// it was; the state is what the platform says after.
    func setFindable(_ isFindable: Bool) async -> Bool
    
    /// Removes the number for good, and with it who was found by it; also the answer to `isReconfirmNeeded` of someone who
    /// doesn't want it back. `false` when it wasn't removed, or it isn't known whether it was.
    func remove() async -> Bool
}

final class OwnPhoneNumberService: OwnPhoneNumberServiceProtocol {
    typealias Request = @MainActor (PhoneLookupRequest) async -> SpiralPhoneLookupAnswer
    
    private let request: Request
    private let store: ContactMatchStore
    private let stateSubject = CurrentValueSubject<OwnPhoneNumberState, Never>(.unknown)
    /// One request at a time, so that a read begun before a change never answers after it.
    private var lastRequest: Task<Void, Never>?
    private var isEnded = false
    /// The newest answer to `GET /me/phone`, as it came, from a screen or a round, for the next round of matching.
    private(set) var lastStatus: SpiralPhoneLookupAnswer?
    
    var statePublisher: CurrentValuePublisher<OwnPhoneNumberState, Never> {
        stateSubject.asCurrentValuePublisher()
    }
    
    init(store: ContactMatchStore, request: @escaping Request) {
        self.store = store
        self.request = request
        if let kept = (try? store.contacts())?.ownNumber {
            stateSubject.send(.init(kept))
        }
    }
    
    @discardableResult
    func refresh() async -> Bool {
        await inTurn { await self.read().isRead }
    }
    
    /// `GET /me/phone` for a round of matching: what it says is this service's state too.
    func answerForRound() async -> SpiralPhoneLookupAnswer {
        await inTurn { await self.read().answer }
    }
    
    func setFindable(_ isFindable: Bool) async -> Bool {
        await inTurn {
            let answer = await self.request(.setFindable(isFindable))
            guard let failure = spiralPhoneLookupFailure(answer: answer) else { return self.take(answer) }
            MXLog.warning("Whether the number finds the account couldn't be changed: \(failure)")
            // The number may be gone, or the change made and its answer lost.
            _ = await self.read()
            return false
        }
    }
    
    func remove() async -> Bool {
        await inTurn {
            if let failure = await spiralPhoneLookupFailure(answer: self.request(.removeNumber)) {
                MXLog.warning("The number couldn't be removed: \(failure)")
                _ = await self.read()
                return false
            }
            guard !self.isEnded else { return true }
            self.lastStatus = nil
            self.store.forgetThePhoneBook()
            self.keep(.missing(isReconfirmNeeded: false))
            return true
        }
    }
    
    /// The session is over: an answer still on its way changes nothing.
    func end() {
        isEnded = true
    }
    
    // MARK: - Private
    
    /// Waits for the requests before it, and goes on when the caller is gone: the screen that asked may close.
    private func inTurn<Value: Sendable>(_ operation: @escaping () async -> Value) async -> Value {
        let task = Task { [lastRequest] in
            await lastRequest?.value
            return await operation()
        }
        lastRequest = Task { _ = await task.value }
        return await task.value
    }
    
    private func read() async -> (answer: SpiralPhoneLookupAnswer, isRead: Bool) {
        guard !isEnded else { return (.notSent, false) }
        let answer = await request(.readNumber)
        if case .http = answer {
            lastStatus = answer
        }
        return (answer, take(answer))
    }
    
    /// Takes what an answer with the number's status says. `false` when it says nothing. Whether it can be read, whether the
    /// account may look its contacts up and whether whom it found goes are Rust's rules, the last by the round this answer would
    /// end: a refused account's stay only through one that may be a pause.
    private func take(_ answer: SpiralPhoneLookupAnswer) -> Bool {
        guard !isEnded else { return false }
        let round = SpiralPhoneLookupRound(start: .init(canReadContacts: true, reason: .refreshed, nowMs: 0, memory: nil, lastStatus: nil))
        _ = round.start()
        guard case .done(let outcome) = round.status(answer: answer) else {
            return keep(answer, canLookUp: true)
        }
        if outcome.store == .empty {
            store.forgetThePhoneBook()
        }
        switch spiralPhoneLookupRefusal(status: answer) {
        case .unavailable, .notForThisAccount:
            keep(.unavailable)
            return true
        case .numberRequired:
            return keep(answer, canLookUp: false)
        default:
            // It says nothing of the account; a server that doesn't know the route is here too. What was known stands.
            MXLog.warning("The account's own number couldn't be read: \(outcome.result)")
            return false
        }
    }
    
    private func keep(_ answer: SpiralPhoneLookupAnswer, canLookUp: Bool) -> Bool {
        guard case .http(_, let body, _) = answer, let status = try? JSONDecoder().decode(PhoneStatusBody.self, from: Data(body.utf8)) else {
            MXLog.error("The account's own number came in a form this build can't read")
            return false
        }
        if let phone = status.phone {
            keep(.added(OwnPhoneNumber(display: phone.display,
                                       isFindable: phone.discoverable,
                                       isConfirmedInTelegram: phone.verified_via == "telegram"),
                        canLookUp: canLookUp))
        } else {
            keep(.missing(isReconfirmNeeded: status.reconfirm_needed ?? false))
        }
        return true
    }
    
    private func keep(_ state: OwnPhoneNumberState) {
        store.update { $0.ownNumber = .init(state) }
        stateSubject.send(state)
    }
}

/// `GET /me/phone`, as far as the app shows it. Lenient where the answer may grow.
private nonisolated struct PhoneStatusBody: Decodable {
    struct Phone: Decodable {
        let display: String
        let discoverable: Bool
        let verified_via: String?
    }
    
    let phone: Phone?
    let reconfirm_needed: Bool?
}

private nonisolated extension StoredContacts.OwnNumber {
    init?(_ state: OwnPhoneNumberState) {
        switch state {
        case .unknown: return nil
        case .unavailable: self.init(isAvailable: false, isAdded: false, canLookUp: false, isReconfirmNeeded: false)
        case .missing(let isReconfirmNeeded): self.init(isAvailable: true, isAdded: false, canLookUp: false, isReconfirmNeeded: isReconfirmNeeded)
        case .added(_, let canLookUp): self.init(isAvailable: true, isAdded: true, canLookUp: canLookUp, isReconfirmNeeded: false)
        }
    }
}

private nonisolated extension OwnPhoneNumberState {
    init(_ kept: StoredContacts.OwnNumber) {
        self = if !kept.isAvailable {
            .unavailable
        } else if kept.isAdded {
            .added(nil, canLookUp: kept.canLookUp)
        } else {
            .missing(isReconfirmNeeded: kept.isReconfirmNeeded)
        }
    }
}
