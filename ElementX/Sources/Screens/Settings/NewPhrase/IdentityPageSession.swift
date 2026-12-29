//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: the one-time identity page in the in-app web session,
// shared by New phrase (Brief 0075), Add Sign in with Apple (1.0.3) and Add Sign in with Google (1.0.4, G7).
//
// The page returns to `spiral://<host>?result=…&nonce=…`; each presenter reads
// its own host and results from the callback this hands back, through the
// flow's `IdentityPageReturnGate` (1.0.4, lane AR).
// The page that confirms a phone number (1.0.5) returns to an `https` address of ours instead (`PhoneLinkReturn`).
//

import AuthenticationServices

// AGENT-PLATFORM (1.0.4, lane BU round 5): the presenters open their page through this, so a test can see whether it
// opened at all.
/// What a sign-in flow opens its identity page with: `IdentityPageSession`, or a stub in tests.
protocol IdentityPageOpening: AnyObject {
    func watchForBackground()
    func stopWatchingForBackground()
    func open(_ url: URL) async -> IdentityPageSession.Outcome
}

/// The web session an identity page runs in: `ASWebAuthenticationSession`, or a stub in tests.
protocol IdentityWebSession: AnyObject {
    var canStart: Bool { get }
    func start() -> Bool
    func cancel()
}

extension ASWebAuthenticationSession: IdentityWebSession { }

final class IdentityPageSession: NSObject, IdentityPageOpening {
    /// Makes the web session for a page and the completion it reports to.
    typealias WebSessionFactory = (_ url: URL, _ completion: @escaping (URL?, Error?) -> Void) -> IdentityWebSession
    
    enum Outcome: Equatable {
        /// The page returned to the callback scheme (or the session ended without a URL).
        case returned(URL?)
        /// The person closed the sheet.
        case cancelled
        /// The page never opened.
        case failed
        // AGENT-PLATFORM (1.0.4 hardening, G7): «Couldn't start…» is untrue once the page was up.
        /// The session accepted the page (`start()` returned true), then failed; whether the account changed is
        /// unknown, and the page may not have shown.
        case interrupted
    }

    static let callbackScheme = "spiral"

    private let presentationAnchor: UIWindow
    private let logName: String
    let prefersEphemeralSession: Bool
    // AGENT-PLATFORM (1.0.4, multi-account): Add Apple / Google sends `X-Spiral-Link-Client`, which a hyperlink can't.
    /// Headers on the page's first load; `nil` sends none.
    let additionalHeaderFields: [String: String]?
    private let callback: ASWebAuthenticationSession.Callback
    private var session: IdentityWebSession?
    private let makeWebSession: WebSessionFactory?
    private var backgroundObserver: NSObjectProtocol?
    private var didEnterBackground = false

    /// - Parameters:
    ///   - logName: names the flow in the log, e.g. "New phrase".
    ///   - prefersEphemeralSession: share nothing with Safari's session.
    ///   - additionalHeaderFields: headers on the page's first load.
    ///   - callback: the address the page returns to; `spiral://` by default.
    ///   - makeWebSession: the web session, for tests; `ASWebAuthenticationSession` by default.
    init(presentationAnchor: UIWindow,
         logName: String,
         prefersEphemeralSession: Bool,
         additionalHeaderFields: [String: String]? = nil,
         callback: ASWebAuthenticationSession.Callback = .customScheme(IdentityPageSession.callbackScheme),
         makeWebSession: WebSessionFactory? = nil) {
        self.presentationAnchor = presentationAnchor
        self.logName = logName
        self.prefersEphemeralSession = prefersEphemeralSession
        self.additionalHeaderFields = additionalHeaderFields
        self.callback = callback
        self.makeWebSession = makeWebSession
        super.init()
    }

    /// Starts noting a trip to the background, so one during Face ID or the ticket request still cancels `open(_:)`.
    /// Call it before anything slow that comes first; `open(_:)` and `stopWatchingForBackground()` end it.
    func watchForBackground() {
        guard backgroundObserver == nil else { return }
        didEnterBackground = false
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIScene.didEnterBackgroundNotification,
                                                                    object: presentationAnchor.windowScene,
                                                                    queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnterBackground = true }
        }
    }
    
    func stopWatchingForBackground() {
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
        backgroundObserver = nil
    }
    
    func open(_ url: URL) async -> Outcome {
        watchForBackground()
        defer { stopWatchingForBackground() }
        // `ASWebAuthenticationSession` raises an Objective-C exception on a non-http(s) URL.
        guard Self.canOpen(url) else {
            MXLog.error("\(logName): refused a page that is not https")
            return .failed
        }
        switch await waitUntilWindowIsActive() {
        case .active:
            return await runWebSession(url: url)
        case .wentToBackground:
            // Swiped home during Face ID: the page must not open by itself once the app comes back.
            MXLog.info("\(logName): the app went to the background before the page opened")
            return .cancelled
        case .timedOut:
            MXLog.error("\(logName): the scene never became active, the page isn't opened")
            return .failed
        case .cancelled:
            MXLog.info("\(logName): the flow stopped before the page opened")
            return .cancelled
        }
    }
    
    /// What waiting for the window's scene to become active ended with.
    enum SceneWait: Equatable {
        case active
        case wentToBackground
        case timedOut
        /// AGENT-PLATFORM (1.0.4, lane BU round 6): the flow's task was cancelled while it waited.
        case cancelled
    }
    
    /// Polls `activationState` until the scene is active, at most `attempts` times. A trip to the background ends the
    /// wait, even one already over when the app is woken again (`hasEnteredBackground`); so does a cancelled task.
    static func waitForActiveScene(activationState: () -> UIScene.ActivationState?,
                                   hasEnteredBackground: () -> Bool,
                                   attempts: Int = 100,
                                   interval: Duration = .milliseconds(100)) async -> SceneWait {
        for attempt in 0...attempts {
            guard !Task.isCancelled else { return .cancelled }
            let state = activationState()
            if hasEnteredBackground() || state == .background {
                return .wentToBackground
            }
            if state == .foregroundActive {
                return .active
            }
            if attempt < attempts {
                try? await Task.sleep(for: interval)
            }
        }
        return .timedOut
    }

    /// What a web session that ended with `error` means: the person's cancel, or a failure before or after the page
    /// opened (`start()` returned true). A refused `start()` can report its error before it returns, so that is «before».
    /// iOS's own refusal has the cancel's code too, with a reason: a phone that couldn't check yet that the app belongs to the
    /// callback's domain, say.
    static func outcome(forSessionError error: Error, pageOpened: Bool) -> Outcome {
        if error.isOAuthUserCancellation {
            return .cancelled
        }
        return pageOpened ? .interrupted : .failed
    }

    /// Only an `https` page with a host; the service has already matched the host itself.
    static func canOpen(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host() ?? "").isEmpty
    }

    // MARK: - Private

    /// Right after the passcode sheet the window's scene is still
    /// `foregroundInactive`, and `ASWebAuthenticationSession` refuses to
    /// start on it (error 3). Wait for the scene to come back. Face ID can
    /// keep it inactive for about 3 s after it returns (iPhone 15 Pro,
    /// 2026-11-20: active again 2.9 s later, past the old 2 s wait), so the
    /// bound is generous; the loop ends as soon as the scene is active, or
    /// gone to the background (the app can be suspended mid-loop, so the
    /// scene's notification is watched as well as its state, from `watchForBackground()`).
    private func waitUntilWindowIsActive() async -> SceneWait {
        let scene = presentationAnchor.windowScene
        return await Self.waitForActiveScene(activationState: { scene?.activationState },
                                             hasEnteredBackground: { [weak self] in self?.didEnterBackground ?? true })
    }
    
    // AGENT-PLATFORM (1.0.4, lane BU round 5): the flow's task cancelled — a switch with no tap, such as a call answered
    // for another account or a forced sign-out — takes the page down with it, so it never stays over what follows.
    /// Runs the page in the web session until it returns, fails or is closed; cancelling the calling task closes it.
    func runWebSession(url: URL) async -> Outcome {
        let run = WebSessionRun()
        let logName = logName
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // A refused `start()` normally fires the completion handler too,
                // but that is not promised for every reason, and a checked
                // continuation may resume exactly once: whichever comes first.
                let resumeOnce = ResumeOnce(continuation)
                run.resumeOnce = resumeOnce
                guard !Task.isCancelled else {
                    resumeOnce.resume(.cancelled)
                    return
                }
                let completion: (URL?, Error?) -> Void = { callbackURL, error in
                    if let error {
                        let outcome = Self.outcome(forSessionError: error, pageOpened: resumeOnce.pageOpened)
                        if outcome != .cancelled {
                            MXLog.error("\(logName): web session failed (started: \(resumeOnce.pageOpened)): \(error)")
                        }
                        resumeOnce.resume(outcome)
                        return
                    }
                    resumeOnce.resume(.returned(callbackURL))
                }
                let session = makeWebSession?(url, completion) ?? makeAuthenticationSession(url: url, completion: completion)
                self.session = session
                run.session = session
                if session.start() {
                    resumeOnce.pageOpened = true
                } else {
                    MXLog.error("\(logName): web session did not start (canStart: \(session.canStart))")
                    resumeOnce.resume(.failed)
                }
            }
        } onCancel: {
            Task { @MainActor in run.cancel(logName: logName) }
        }
    }
    
    /// The `ASWebAuthenticationSession` a page runs in when no `makeWebSession` was given.
    func makeAuthenticationSession(url: URL, completion: @escaping (URL?, Error?) -> Void) -> IdentityWebSession {
        let session = ASWebAuthenticationSession(url: url, callback: callback, completionHandler: completion)
        session.prefersEphemeralWebBrowserSession = prefersEphemeralSession
        session.additionalHeaderFields = additionalHeaderFields
        session.presentationContextProvider = self
        return session
    }
    
    /// One page's web session and its answer, which a cancelled flow closes and ends.
    private final class WebSessionRun {
        var session: IdentityWebSession?
        var resumeOnce: ResumeOnce?
        
        func cancel(logName: String) {
            // The page already answered (or never started): its answer stands, and nothing is closed.
            guard let resumeOnce, resumeOnce.isPending else { return }
            if resumeOnce.pageOpened {
                MXLog.info("\(logName): the flow stopped, the page is closed")
            }
            session?.cancel()
            resumeOnce.resume(.cancelled)
        }
    }

    /// The session's completion handler runs on the main thread, as does
    /// `start()`; this is only «exactly once», not thread safety.
    private final class ResumeOnce {
        private var continuation: CheckedContinuation<Outcome, Never>?
        /// `start()` returned true: a failure from here on came after the session accepted the page.
        var pageOpened = false

        /// No answer yet.
        var isPending: Bool {
            continuation != nil
        }

        init(_ continuation: CheckedContinuation<Outcome, Never>) {
            self.continuation = continuation
        }

        func resume(_ outcome: Outcome) {
            continuation?.resume(returning: outcome)
            continuation = nil
        }
    }
}

extension IdentityPageSession: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        presentationAnchor
    }
}

// AGENT-PLATFORM (1.0.4, lane AR): any page in the web session, or any app, can produce a `spiral://` link, so the
// flow keeps the `return_nonce` its ticket came with and acts only on a return that carries it.
/// The return of one open identity-page flow: only a `spiral://<host>?result=…&nonce=…` link that carries the flow's
/// nonce counts, and only once.
final class IdentityPageReturnGate {
    private let host: String
    private let logName: String
    private var nonce: String?
    
    /// Whether the flow's nonce is still unused.
    var isOpen: Bool {
        nonce != nil
    }
    
    /// - Parameters:
    ///   - host: the return link's host, e.g. `phrase-changed`.
    ///   - nonce: the `return_nonce` that came with the flow's page.
    ///   - logName: names the flow in the log, e.g. "New phrase".
    init(host: String, nonce: String, logName: String) {
        self.host = host
        self.nonce = nonce
        self.logName = logName
    }
    
    /// The `result` of a return that carries the flow's nonce, which is then used up; `nil` for any other link, which
    /// changes nothing.
    func result(of callbackURL: URL?) -> String? {
        guard let nonce,
              let callbackURL,
              callbackURL.scheme == IdentityPageSession.callbackScheme,
              callbackURL.host() == host else {
            MXLog.info("\(logName): ignored a return that isn't this flow's (open: \(isOpen))")
            return nil
        }
        let queryItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard queryItems.first(where: { $0.name == "nonce" })?.value == nonce else {
            // Never the nonce itself: it is what makes a return this flow's.
            MXLog.info("\(logName): ignored a return without this flow's nonce")
            return nil
        }
        self.nonce = nil
        return queryItems.first { $0.name == "result" }?.value
    }
}
