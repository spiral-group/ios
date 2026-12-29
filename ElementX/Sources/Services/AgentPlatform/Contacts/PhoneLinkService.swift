//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 1): adding or changing the account's number. A page of ours in the browser
// confirms it and puts it nowhere; its way back carries a one-time code, and the number goes on the account that sends it, if
// that account asked for the page.
//

import Combine
import Foundation

/// Why a confirmed number isn't on the account.
enum PhoneLinkEnd: Equatable {
    /// Another account asked for the page. The link is dead now.
    case otherAccount
    /// It has to be started again: the ten minutes are over, the link was used or refused before, or the account's token was
    /// refused, after which no retry here can work.
    case expired
    /// The number came to another account less than 7 days ago.
    case taken
    case tooManyTries
    /// No answer came, or the server couldn't give one: the same code can be sent again.
    case notSent
    case failed
    
    var words: String {
        switch self {
        case .otherAccount: UntranslatedL10n.screenPhoneNumberLinkOtherAccount
        case .expired: UntranslatedL10n.screenPhoneNumberLinkExpired
        case .taken: UntranslatedL10n.screenPhoneNumberTaken
        case .tooManyTries: UntranslatedL10n.screenFeedComposerErrorRateLimitedLater
        case .notSent: L10n.errorNetworkOrServerIssue
        case .failed: L10n.errorUnknown
        }
    }
}

enum PhoneLinkState: Equatable {
    /// Nothing is on its way, and there is nothing to say: also once the number is on the account, which the number itself says.
    case idle
    case finishing
    case ended(PhoneLinkEnd)
}

// sourcery: AutoMockable
protocol PhoneLinkServiceProtocol: AnyObject {
    var statePublisher: CurrentValuePublisher<PhoneLinkState, Never> { get }
    
    /// A page that confirms a number, to be opened in the browser and never in a web view; `nil` when there is none now. The one
    /// left before it was over is the same page again: its link is spent once the code is sent, and it takes up its step in the
    /// browser that spent it. Call `pageClosed(canContinue:)` once it is gone.
    func start() async -> URL?
    
    /// - Parameter canContinue: the person closed the browser rather than leave the page itself.
    func pageClosed(canContinue: Bool)
    
    /// `start()` would bring back a page the person has left.
    var hasPageToContinue: Bool { get }
    
    /// Whether this account asked for the page `nonce` came back from: only its newest page counts, as asking for it ended the
    /// one before.
    func hasAsked(forPageOf nonce: String) -> Bool
    
    /// Puts the confirmed number on this account, whatever the screens do meanwhile: this account asked for its page, and the
    /// state says how it went. `false` when the session is over.
    func finish(_ code: PhoneLinkCode) -> Bool
    
    /// Sends a code whose page this account didn't ask for: the server's refusal is what kills it. Neither the state nor the
    /// page left open hears of it. `false` when the session is over.
    /// - Parameter refused: how it ended, said once; not called when the number is on the account after all.
    func finishUnasked(_ code: PhoneLinkCode, refused: @escaping (PhoneLinkEnd) -> Void) -> Bool
    
    /// The code that couldn't be sent, once more.
    func sendAgain()
    
    /// The person has read how it ended.
    func dismiss()
}

/// Every code that comes back is sent, in the order they came: one that is dropped can be finished by whoever made its link
/// until it dies, and the server's refusal is what kills it. Neither a code nor a nonce is ever logged.
final class PhoneLinkService: PhoneLinkServiceProtocol {
    /// The server asks for five seconds when it can't tell; a wait of ten or more is the person's to choose.
    private static let usualWait = Duration.seconds(5)
    private static let tooLongAWait = Duration.seconds(10)
    private static let sends = 3
    /// Shorter than the 15 minutes the server takes an unused link for: with under three left the page calls it used.
    private static let pageLifetime: TimeInterval = 12 * 60
    
    private struct Sending {
        let code: PhoneLinkCode
        /// `nil` for a page this account asked for: the state says how that ended.
        var refused: ((PhoneLinkEnd) -> Void)?
        let isAsked: Bool
        /// To be sent now. One that couldn't go waits for the next time.
        var isDue = true
    }
    
    private let number: OwnPhoneNumberServiceProtocol
    private let store: ContactMatchStore
    private let createLink: () async -> Result<IdentityPageLink, AgentPlatformError>
    private let complete: (PhoneLinkCode) async -> PhoneLinkAnswer
    private let wait: (Duration) async -> Void
    private let now: () -> Date
    
    private let stateSubject = CurrentValueSubject<PhoneLinkState, Never>(.idle)
    /// In memory only, and until each has its answer.
    private var sendings: [Sending] = []
    private var codeOnItsWay: PhoneLinkCode?
    private var isSending = false
    private var isEnded = false
    /// Also in the store. Here for the page that is open when the store can't be written.
    private var newestNonce: String?
    /// In memory only: whoever has its link can type a number into it.
    private var page: (url: URL, until: Date)?
    private var isPageOpen = false
    
    var hasPageToContinue: Bool {
        page.map { $0.until > now() } ?? false
    }
    
    var statePublisher: CurrentValuePublisher<PhoneLinkState, Never> {
        stateSubject.asCurrentValuePublisher()
    }
    
    init(number: OwnPhoneNumberServiceProtocol,
         store: ContactMatchStore,
         createLink: @escaping () async -> Result<IdentityPageLink, AgentPlatformError>,
         complete: @escaping (PhoneLinkCode) async -> PhoneLinkAnswer,
         wait: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         now: @escaping () -> Date = { .now }) {
        self.number = number
        self.store = store
        self.createLink = createLink
        self.complete = complete
        self.wait = wait
        self.now = now
    }
    
    func start() async -> URL? {
        if let page, hasPageToContinue {
            isPageOpen = true
            return page.url
        }
        switch await createLink() {
        case .success(let link):
            guard !isEnded else { return nil }
            // Before the page opens: without it the way back would find no account but the one on screen.
            newestNonce = link.returnNonce
            if !store.update({ $0.phoneLinkNonce = link.returnNonce }) {
                MXLog.warning("Whose page confirms a phone number couldn't be kept")
            }
            page = (link.url, now().addingTimeInterval(Self.pageLifetime))
            isPageOpen = true
            return link.url
        case .failure(let error):
            MXLog.warning("No page to confirm a phone number: \(PhoneLookupLog.kind(of: error))")
            // The feature may be off by now, and then its screens go.
            await number.refresh()
            return nil
        }
    }
    
    func pageClosed(canContinue: Bool) {
        isPageOpen = false
        if !canContinue {
            page = nil
        }
    }
    
    func hasAsked(forPageOf nonce: String) -> Bool {
        nonce == (newestNonce ?? (try? store.contacts())?.phoneLinkNonce)
    }
    
    func finish(_ code: PhoneLinkCode) -> Bool {
        guard !isEnded else { return false }
        add(Sending(code: code, isAsked: true))
        // Those that couldn't go before go first, so that the newest number stays.
        sendAgain()
        return true
    }
    
    func finishUnasked(_ code: PhoneLinkCode, refused: @escaping (PhoneLinkEnd) -> Void) -> Bool {
        guard !isEnded else { return false }
        add(Sending(code: code, refused: refused, isAsked: false))
        sendDue()
        return true
    }
    
    func sendAgain() {
        for index in sendings.indices where sendings[index].code != codeOnItsWay {
            sendings[index].isDue = true
        }
        sendDue()
    }
    
    func dismiss() {
        guard case .ended = stateSubject.value else { return }
        sendings.removeAll { $0.isAsked }
        stateSubject.send(.idle)
    }
    
    /// The session is over: nothing is sent after, and an answer still on its way changes nothing.
    func end() {
        isEnded = true
        sendings.removeAll()
        page = nil
    }
    
    // MARK: - Private
    
    /// The same link tapped twice is one.
    private func add(_ sending: Sending) {
        guard sending.code != codeOnItsWay else { return }
        if let index = sendings.firstIndex(where: { $0.code == sending.code }) {
            sendings[index] = sending
        } else {
            sendings.append(sending)
        }
    }
    
    /// Each that is due once, those that come meanwhile too. How the newest of the account's own ended is what the state says.
    private func sendDue() {
        guard !isEnded else { return }
        if stateSubject.value != .finishing, sendings.contains(where: { $0.isAsked && $0.isDue }) {
            stateSubject.send(.finishing)
        }
        guard !isSending, sendings.contains(where: \.isDue) else { return }
        isSending = true
        Task {
            var end: PhoneLinkEnd?
            while let index = sendings.firstIndex(where: \.isDue) {
                sendings[index].isDue = false
                let sending = sendings[index]
                codeOnItsWay = sending.code
                let answer = await send(sending)
                codeOnItsWay = nil
                guard !isEnded else { return }
                MXLog.info("Confirming a phone number ended: \(answer.map { "\($0)" } ?? "done")\(sending.isAsked ? "" : ", its page wasn't asked for here")")
                settle(sending, answer: answer)
                if sending.isAsked {
                    end = answer
                }
            }
            isSending = false
            if stateSubject.value == .finishing {
                stateSubject.send(end.map(PhoneLinkState.ended) ?? .idle)
            }
        }
    }
    
    private func settle(_ sending: Sending, answer end: PhoneLinkEnd?) {
        if end != .notSent {
            sendings.removeAll { $0.code == sending.code }
            // Its page is over too, unless it can still give another code. Anybody can make a dead link: only an answer to this
            // account's own page ends it.
            if sending.isAsked, !isPageOpen {
                page = nil
            }
        } else if let index = sendings.firstIndex(where: { $0.code == sending.code }) {
            sendings[index].refused = nil
        }
        if let end {
            sending.refused?(end)
        }
    }
    
    /// `nil` once there is nothing more to say than the number itself.
    private func send(_ sending: Sending) async -> PhoneLinkEnd? {
        var sends = 1
        while true {
            let answer = await complete(sending.code)
            guard !isEnded else { return nil }
            guard case .notNow(let retryAfter) = answer, sends < Self.sends, (retryAfter ?? Self.usualWait) < Self.tooLongAWait else {
                return await end(after: answer, isAsked: sending.isAsked)
            }
            await wait(retryAfter ?? Self.usualWait)
            guard !isEnded else { return nil }
            sends += 1
        }
    }
    
    private func end(after answer: PhoneLinkAnswer, isAsked: Bool) async -> PhoneLinkEnd? {
        switch answer {
        case .linked:
            // Added and not to be seen: sent again, the same code answers the same.
            return await number.refresh() ? nil : .notSent
        case .unknown:
            await number.refresh()
            return nil
        case .taken: return .taken
        case .otherAccount: return .otherAccount
        // A page loaded again at its last step has a new code, and the one before is dead: its button is in front of the person.
        case .expired: return isAsked && isPageOpen ? nil : .expired
        case .unauthorized: return .expired
        case .tooManyTries: return .tooManyTries
        case .notNow, .noAnswer: return .notSent
        case .unavailable:
            await number.refresh()
            return .failed
        case .refused: return .failed
        }
    }
}
