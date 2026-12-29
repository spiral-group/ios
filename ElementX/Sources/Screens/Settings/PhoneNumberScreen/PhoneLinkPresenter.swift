//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 1): the page that confirms a phone number, in the in-app web session as the
// other identity pages (`ProviderLinkPresenter`).
//

import AuthenticationServices

final class PhoneLinkPresenter {
    enum Outcome: Equatable {
        case returned(PhoneLinkReturn)
        /// The person closed the page, or the flow stopped.
        case cancelled
        /// There was no page to open, or it never opened.
        case failed
        case interrupted
        
        /// The page wasn't over: the person closed the browser over it, or its confirmed number has still to reach the account.
        fileprivate var canContinue: Bool {
            switch self {
            case .returned(.nothing), .failed: false
            case .returned(.confirmed), .cancelled, .interrupted: true
            }
        }
    }
    
    private let links: PhoneLinkServiceProtocol
    let pageSession: IdentityPageOpening
    
    /// - Parameter pageSession: the page, for tests; the in-app web session by default.
    init(links: PhoneLinkServiceProtocol, presentationAnchor: UIWindow, pageSession: IdentityPageOpening? = nil) {
        self.links = links
        // Not ephemeral, though iOS then asks first whether Spiral may use the site «to sign in»: the code comes in Telegram, and
        // a page loaded again takes up its step only in the browser that began, which its cookie tells.
        self.pageSession = pageSession ?? IdentityPageSession(presentationAnchor: presentationAnchor,
                                                              logName: "Phone number",
                                                              prefersEphemeralSession: false,
                                                              callback: Self.callback(in: .current))
    }
    
    /// iOS takes no `https` callback of a host without a dot, so on the local dev stack the page opens and can't come back by
    /// itself (`docs/project/DEV_STACK_SIMULATOR.md`).
    static func callback(in environment: SpiralEnvironment) -> ASWebAuthenticationSession.Callback {
        switch environment {
        case .production, .staging: .https(host: environment.serverName, path: PhoneLinkReturn.path)
        case .localDev: .customScheme(IdentityPageSession.callbackScheme)
        }
    }
    
    func start() async -> Outcome {
        pageSession.watchForBackground()
        defer { pageSession.stopWatchingForBackground() }
        guard let url = await links.start() else { return .failed }
        // Another account came on screen meanwhile: this one's page doesn't open over it.
        guard !Task.isCancelled else {
            links.pageClosed(canContinue: true)
            return .cancelled
        }
        let outcome: Outcome = switch await pageSession.open(url) {
        case .returned(let url): .returned(url.flatMap { PhoneLinkReturn($0) } ?? .nothing(nonce: nil))
        case .cancelled: .cancelled
        case .failed: .failed
        case .interrupted: .interrupted
        }
        links.pageClosed(canContinue: outcome.canContinue)
        return outcome
    }
}
