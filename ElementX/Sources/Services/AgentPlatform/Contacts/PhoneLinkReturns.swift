//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 1): which account a page that confirmed a phone number comes back to.
//

import Combine
import Foundation

/// Takes every way back from the page, the open web session's and a link's from outside, to the account it is for: the one that
/// asked for the page, else the one on screen, whose refusal is what kills a link somebody else made. Only the first comes on
/// screen for it: for a link anybody could have made nothing is opened, closed or left. A code is held, in memory only, while the app is locked, while its account is still being restored, and while nobody is signed in.
///
/// Not an `AppRoute`: those are logged and kept, and there is one place for one of them.
final class PhoneLinkReturns {
    private struct Waiting {
        let code: PhoneLinkCode
        /// The account that asked for the page; `nil` when none here did.
        let askedBy: String?
        let cameAt: Date
        let isPageShown: Bool
        var hasWaitedForSignIn = false
    }
    
    /// How long the server keeps a code.
    static let codeLifetime: TimeInterval = 10 * 60
    
    private let userSessionManager: UserSessionManagerProtocol
    private let isAppLockEnabled: () -> Bool
    private let isAppClosed: () -> Bool
    private let files: ContactMatchFiles
    private let now: () -> Date
    private let showNumber: (_ userID: String) -> Void
    private let sayRefusal: (PhoneLinkEnd) -> Void
    private var waiting: [Waiting] = []
    private var cancellables = Set<AnyCancellable>()
    
    /// What the app lock's flow last said. A process starts locked where there is a lock.
    private(set) var isAppLocked = true {
        didSet { sendWaiting() }
    }
    
    /// - Parameters:
    ///   - showNumber: brings an account on screen, on the page with its number.
    ///   - sayRefusal: why a number whose page nobody here asked for wasn't added, over whatever is on screen.
    init(userSessionManager: UserSessionManagerProtocol,
         isAppLockEnabled: @escaping () -> Bool,
         isAppClosed: @escaping () -> Bool,
         files: ContactMatchFiles = .shared,
         now: @escaping () -> Date = { .now },
         showNumber: @escaping (_ userID: String) -> Void,
         sayRefusal: @escaping (PhoneLinkEnd) -> Void) {
        self.userSessionManager = userSessionManager
        self.isAppLockEnabled = isAppLockEnabled
        self.isAppClosed = isAppClosed
        self.files = files
        self.now = now
        self.showNumber = showNumber
        self.sayRefusal = sayRefusal
        userSessionManager.sessionsPublisher
            .sink { [weak self] _ in self?.sendWaiting() }
            .store(in: &cancellables)
    }
    
    func follow(appLock actions: AnyPublisher<AppLockFlowCoordinatorAction, Never>) {
        actions
            .sink { [weak self] action in
                switch action {
                case .lockApp: self?.isAppLocked = true
                case .unlockApp: self?.isAppLocked = false
                case .forceLogout: break
                }
            }
            .store(in: &cancellables)
    }
    
    /// Whether `url` was taken; `nil` when it is another link altogether.
    /// - Parameter isExternalURL: it came from outside the app, as the page's own way back does. One tapped in a chat or a post was
    /// written by somebody, and would spend a try of the reader's: the browser gets it.
    func receive(_ url: URL, isExternalURL: Bool) -> Bool? {
        guard let phoneReturn = PhoneLinkReturn(url) else { return nil }
        guard isExternalURL else { return false }
        receive(phoneReturn)
        return true
    }
    
    /// - Parameter isPageShown: the page with the number of the account on screen is already in front of the person.
    func receive(_ phoneReturn: PhoneLinkReturn, isPageShown: Bool = false) {
        guard !isAppClosed() else { return }
        MXLog.info("Back from the page that confirms a phone number: \(phoneReturn)")
        switch phoneReturn {
        case .nothing(let nonce):
            guard let userID = nonce.flatMap(account(thatAskedForPageOf:)) ?? userSessionManager.userIDs.first,
                  let contacts = userSessionManager.session(for: userID)?.contacts else { return }
            Task { await contacts.number.refresh() }
        case .confirmed(let code, let nonce):
            waiting.append(Waiting(code: code, askedBy: nonce.flatMap(account(thatAskedForPageOf:)), cameAt: now(), isPageShown: isPageShown))
            sendWaiting()
        }
    }
    
    // MARK: - Private
    
    private func account(thatAskedForPageOf nonce: String) -> String? {
        userSessionManager.userIDs.first { userID in
            // One still being restored, or without a session, is known by what it kept.
            if let contacts = userSessionManager.session(for: userID)?.contacts {
                contacts.links.hasAsked(forPageOf: nonce)
            } else {
                (try? files.read(userID: userID))?.phoneLinkNonce == nonce
            }
        }
    }
    
    private func sendWaiting() {
        guard !waiting.isEmpty else { return }
        guard !isAppClosed() else {
            waiting.removeAll()
            return
        }
        guard let userIDOnScreen = userSessionManager.userIDs.first else {
            // An account that asked and was signed out meanwhile takes its code along.
            waiting.removeAll { $0.askedBy != nil }
            for index in waiting.indices {
                waiting[index].hasWaitedForSignIn = true
            }
            return
        }
        guard !(isAppLocked && isAppLockEnabled()) else { return }
        
        let codes = waiting
        waiting = []
        for code in codes where !isOver(code) {
            let userID = code.askedBy ?? userIDOnScreen
            guard let session = userSessionManager.session(for: userID) else {
                waiting.append(code)
                continue
            }
            guard let contacts = session.contacts else { continue }
            let isTaken = code.askedBy == nil ? contacts.links.finishUnasked(code.code, refused: sayRefusal) : contacts.links.finish(code.code)
            guard isTaken else {
                waiting.append(code) // The session is being replaced, or is over: the next one tells.
                continue
            }
            if code.askedBy != nil, !code.isPageShown || userID != userSessionManager.activeSession?.clientProxy.userID {
                showNumber(userID)
            }
        }
    }
    
    /// Whoever signs in once a code is dead never asked for it, and hears nothing of it. Nor does one hear of a code whose own
    /// account has been signed out.
    private func isOver(_ code: Waiting) -> Bool {
        if let askedBy = code.askedBy, !userSessionManager.userIDs.contains(askedBy) { return true }
        return code.hasWaitedForSignIn && now().timeIntervalSince(code.cameAt) >= Self.codeLifetime
    }
}
