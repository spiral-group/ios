//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: a new account phrase from a signed-in device (Brief 0075).
//
// The server keeps only the public key of the 12-word phrase, so a person who
// lost the words cannot rotate it with the old one. This device is signed in:
// after Face ID / the passcode it asks the platform for a one-time link, and
// the identity page — in ticket mode, without the old phrase — lets the person
// choose new words. The page returns to `spiral://phrase-changed?result=…`,
// with the flow's nonce (1.0.4, lane AR).
// An account made with Sign in with Apple has no phrase yet; the same page
// adds its first one (1.0.3).
//

import UIKit

final class NewPhrasePresenter {
    enum Outcome: Equatable {
        case changed
        case cancelled
        /// The device has no passcode, so nothing guards the change.
        case passcodeRequired
        /// The flow failed before the page opened.
        case failed
        // AGENT-PLATFORM (1.0.4, lane BU; operator 2026-12-07 «Як в Apple і Google»): not «Couldn't start…», which
        // would be untrue by then.
        /// The web session failed after it accepted the page; the re-read says «added» if a first phrase is there.
        case interrupted
    }
    
    private let agentPlatformService: AgentPlatformServiceProtocol
    private let authenticator: DeviceOwnerAuthenticatorProtocol
    private let addsFirstPhrase: Bool
    /// The page the flow opens; readable for tests.
    let pageSession: IdentityPageOpening
    /// How long past the ticket the «before» read may hold the page (1.0.4, lane BU round 4).
    private let beforeReadBound: Duration
    // AGENT-PLATFORM (1.0.4, lane BU round 3): the Security screen's «no phrase yet» may be the cache's or hours old.
    /// Whether the account had a phrase as the add flow began, by a read beside the ticket; `nil` for a change, or when
    /// that read brought no answer. An interrupted add is said as added only over a `false` here.
    private(set) var phraseBefore: Bool?
    
    /// - Parameters:
    ///   - addsFirstPhrase: the account has no phrase yet, so Face ID asks to add one rather than change it.
    ///   - pageSession: the page, for tests; the in-app web session by default.
    init(agentPlatformService: AgentPlatformServiceProtocol,
         presentationAnchor: UIWindow,
         addsFirstPhrase: Bool = false,
         authenticator: DeviceOwnerAuthenticatorProtocol = DeviceOwnerAuthenticator(),
         beforeReadBound: Duration = .seconds(2),
         pageSession: IdentityPageOpening? = nil) {
        self.agentPlatformService = agentPlatformService
        self.beforeReadBound = beforeReadBound
        self.authenticator = authenticator
        self.addsFirstPhrase = addsFirstPhrase
        // Nothing to share with Safari; the page needs no cookies but its own.
        self.pageSession = pageSession ?? IdentityPageSession(presentationAnchor: presentationAnchor, logName: "New phrase", prefersEphemeralSession: true)
    }
    
    func start() async -> Outcome {
        // AGENT-PLATFORM (1.0.3): from the start, so a swipe home during Face ID or the ticket request cancels too.
        pageSession.watchForBackground()
        defer { pageSession.stopWatchingForBackground() }
        let reason = addsFirstPhrase ? UntranslatedL10n.screenSettingsAddPhraseAuthReason : UntranslatedL10n.screenSettingsNewPhraseAuthReason
        switch await authenticator.authenticate(reason: reason) {
        case .passcodeRequired:
            return .passcodeRequired
        case .cancelled:
            return .cancelled
        case .authenticated:
            break
        }
        // AGENT-PLATFORM (1.0.4, lane BU round 6): stopped during Face ID: nothing is requested for this account.
        guard !Task.isCancelled else { return .cancelled }
        
        // The «before» an interrupted add is judged against, read beside the ticket.
        // AGENT-PLATFORM (1.0.4, lane BU round 4, rule B): it never holds the page or the failure message: a ticket
        // failure cancels it and says so at once; after the ticket it may hold the page at most `beforeReadBound`, then
        // it is cancelled and unknown (an interrupted add then says something went wrong).
        let service = agentPlatformService
        let before = addsFirstPhrase ? Task { await service.fetchSignInMethods() } : nil
        switch await agentPlatformService.createPhraseReset() {
        case .success(let link):
            phraseBefore = await Self.phrase(of: before, waitingAtMost: beforeReadBound)
            // AGENT-PLATFORM (1.0.4, lane BU round 5): the flow was stopped (a switch, Add account) while the ticket or
            // the «before» was out: this account's page never opens over what follows.
            guard !Task.isCancelled else { return .cancelled }
            // AGENT-PLATFORM (1.0.4, lane AR): only a return carrying this flow's nonce counts.
            let returnGate = Self.returnGate(for: link)
            return await Self.outcome(after: pageSession.open(link.url), returnGate: returnGate)
        case .failure(let error):
            before?.cancel()
            MXLog.error("New phrase: could not get a reset link: \(error)")
            return .failed
        }
    }
    
    /// What `read` says of the phrase, waiting for it at most `bound`; past that the read is cancelled and the answer is
    /// unknown (`nil`), as it is when the read fails.
    static func phrase(of read: Task<Result<SignInMethods, AgentPlatformError>, Never>?, waitingAtMost bound: Duration) async -> Bool? {
        guard let read else { return nil }
        return await withCheckedContinuation { continuation in
            let answer = FirstAnswer(continuation)
            let timer = Task {
                try? await Task.sleep(for: bound)
                guard !Task.isCancelled else { return }
                read.cancel()
                answer.resume(nil)
            }
            Task {
                let phrase = try? await read.value.get().phrase
                timer.cancel()
                answer.resume(phrase)
            }
        }
    }
    
    /// Resumes its continuation with the first answer only; both racers run on the main actor.
    private final class FirstAnswer {
        private var continuation: CheckedContinuation<Bool?, Never>?
        
        init(_ continuation: CheckedContinuation<Bool?, Never>) {
            self.continuation = continuation
        }
        
        func resume(_ phrase: Bool?) {
            continuation?.resume(returning: phrase)
            continuation = nil
        }
    }
    
    /// The gate this flow's return goes through: `spiral://phrase-changed` with the page's `return_nonce`.
    static func returnGate(for link: IdentityPageLink) -> IdentityPageReturnGate {
        IdentityPageReturnGate(host: "phrase-changed", nonce: link.returnNonce, logName: "New phrase")
    }
    
    /// What the flow ends with once its page has closed: the return's claim, a cancel, or a failure.
    static func outcome(after page: IdentityPageSession.Outcome, returnGate: IdentityPageReturnGate) -> Outcome {
        switch page {
        case .returned(let callbackURL): outcome(for: callbackURL, returnGate: returnGate)
        case .cancelled: .cancelled
        case .failed: .failed
        case .interrupted: .interrupted
        }
    }
    
    /// `spiral://phrase-changed?result=changed|cancelled&nonce=…`; a return without the flow's nonce is a cancel.
    static func outcome(for callbackURL: URL?, returnGate: IdentityPageReturnGate) -> Outcome {
        returnGate.result(of: callbackURL) == "changed" ? .changed : .cancelled
    }
}

extension NewPhrasePresenter.Outcome {
    // AGENT-PLATFORM (1.0.4, lane BU): as Apple and Google's (lane AX), a failure after the page opened may still have
    // changed the account. Only a first phrase can be read back: a changed phrase looks the same before and after, so an
    // interrupted change says it couldn't be confirmed.
    /// This outcome once the sign-in methods were read again (`nil` when the read failed): an interrupted flow that
    /// adds the account's first phrase is said as added when the read shows a phrase.
    func confirmed(by methods: SignInMethods?, addsFirstPhrase: Bool) -> Self {
        switch self {
        case .interrupted: addsFirstPhrase && methods?.phrase == true ? .changed : .interrupted
        default: self
        }
    }
    
    /// What Settings says once the new-phrase or add-phrase flow ends; nothing after a cancel.
    func indicator(addsFirstPhrase: Bool) -> UserIndicator? {
        switch self {
        case .changed:
            UserIndicator(title: addsFirstPhrase ? UntranslatedL10n.screenSettingsAddPhraseDone : UntranslatedL10n.screenSettingsNewPhraseDone,
                          icon: \.checkCircle)
        case .cancelled:
            nil
        case .passcodeRequired:
            UserIndicator(title: addsFirstPhrase ? UntranslatedL10n.screenSettingsSignInPasscodeRequired : UntranslatedL10n.screenSettingsNewPhrasePasscodeRequired)
        case .failed:
            UserIndicator(title: addsFirstPhrase ? UntranslatedL10n.screenSettingsAddPhraseFailed : UntranslatedL10n.screenSettingsNewPhraseFailed)
        case .interrupted:
            // AGENT-PLATFORM (1.0.4, lane BU round 2; operator 2026-12-07 «Чесний текст»): a change can't be read back, so
            // it says what the person can do; an add the re-read didn't show says something went wrong.
            UserIndicator(title: addsFirstPhrase ? L10n.commonSomethingWentWrong : UntranslatedL10n.screenSettingsNewPhraseUnconfirmed)
        }
    }
}
