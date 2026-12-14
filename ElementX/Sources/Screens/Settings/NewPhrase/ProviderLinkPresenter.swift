//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM (1.0.3, operator 2026-11-20): add Sign in with Apple to an
// account made with a sign-in phrase, so it has two ways in. 1.0.4 (G7): the
// same flow adds Sign in with Google.
//
// The same gate as New phrase (Brief 0075): Face ID / the passcode, then a
// one-time link from the platform (`POST /me/apple-link`, `/me/google-link`),
// then the identity page in the in-app web session — never a WebView, which
// Google refuses. The page returns to
// `spiral://apple-linked|google-linked?result=linked|cancelled|taken` with the
// flow's nonce (1.0.4, lane AR), which says where it came from but is still only
// a claim: 1.0.4 says «linked» or «taken» once a re-read of the sign-in methods agrees.
//

import UIKit

final class ProviderLinkPresenter {
    enum Outcome: Equatable {
        case linked
        case cancelled
        /// This Apple ID or Google account already signs in to another Spiral account.
        case taken
        // AGENT-PLATFORM (1.0.4, lane AN): nothing is said; the Security rows reload anyway.
        /// The page claimed linked or taken, but the re-read of the sign-in methods didn't show it, or failed.
        case unconfirmed
        /// The device has no passcode, so nothing guards the change.
        case passcodeRequired
        /// The flow failed before the page opened.
        case failed
        // AGENT-PLATFORM (1.0.4 hardening, G7): not «Couldn't start…», which would be untrue by then.
        /// The web session failed after it accepted the page; the re-read says «added» if the provider is linked.
        case interrupted
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account): the shared web session may be signed in as another account; identity-login
    // links to the ticket's account anyway when the page was opened by the app, which a hyperlink can't claim.
    /// The headers on the link page's first load: it was opened by the app.
    static let linkPageHeaderFields = ["X-Spiral-Link-Client": "app"]
    
    private let provider: SignInProvider
    private let agentPlatformService: AgentPlatformServiceProtocol
    private let authenticator: DeviceOwnerAuthenticatorProtocol
    /// The page the flow opens; readable for tests.
    let pageSession: IdentityPageOpening
    
    /// - Parameter pageSession: the page, for tests; the in-app web session by default.
    init(provider: SignInProvider,
         agentPlatformService: AgentPlatformServiceProtocol,
         presentationAnchor: UIWindow,
         authenticator: DeviceOwnerAuthenticatorProtocol = DeviceOwnerAuthenticator(),
         pageSession: IdentityPageOpening? = nil) {
        self.provider = provider
        self.agentPlatformService = agentPlatformService
        self.authenticator = authenticator
        // Not ephemeral, unlike New phrase: Apple's sign-in page then sees the Apple ID this
        // device is signed in with and offers its own Face ID sheet. In an ephemeral session it
        // can't, and asks for the Apple ID password and a two-factor code instead. Google's page
        // likewise offers the accounts already signed in to Safari. The app's main sign-in
        // (`OAuthAuthenticationPresenter`) shares Safari's session the same way.
        self.pageSession = pageSession ?? IdentityPageSession(presentationAnchor: presentationAnchor,
                                                              logName: provider.logName,
                                                              prefersEphemeralSession: false,
                                                              additionalHeaderFields: Self.linkPageHeaderFields)
    }
    
    func start() async -> Outcome {
        // AGENT-PLATFORM (1.0.3): from the start, so a swipe home during Face ID or the ticket request cancels too.
        pageSession.watchForBackground()
        defer { pageSession.stopWatchingForBackground() }
        switch await authenticator.authenticate(reason: provider.authReason) {
        case .passcodeRequired:
            return .passcodeRequired
        case .cancelled:
            return .cancelled
        case .authenticated:
            break
        }
        // AGENT-PLATFORM (1.0.4, lane BU round 6): stopped during Face ID: nothing is requested for this account.
        guard !Task.isCancelled else { return .cancelled }
        
        switch await createLink() {
        case .success(let link):
            // AGENT-PLATFORM (1.0.4, lane BU round 5): the flow was stopped (a switch, Add account) while the link was
            // requested: this account's page never opens over what follows.
            guard !Task.isCancelled else { return .cancelled }
            // AGENT-PLATFORM (1.0.4, lane AR): only a return carrying this flow's nonce counts.
            let returnGate = Self.returnGate(for: link, provider: provider)
            return await Self.outcome(after: pageSession.open(link.url), returnGate: returnGate)
        case .failure(let error):
            MXLog.error("\(provider.logName): could not get a link: \(error)")
            return .failed
        }
    }
    
    /// The gate this flow's return goes through: `spiral://<provider>-linked` with the page's `return_nonce`.
    static func returnGate(for link: IdentityPageLink, provider: SignInProvider) -> IdentityPageReturnGate {
        IdentityPageReturnGate(host: provider.returnHost, nonce: link.returnNonce, logName: provider.logName)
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
    
    /// `spiral://<provider>-linked?result=linked|cancelled|taken&nonce=…`; anything else, or a return without the
    /// flow's nonce, is a cancel.
    static func outcome(for callbackURL: URL?, returnGate: IdentityPageReturnGate) -> Outcome {
        switch returnGate.result(of: callbackURL) {
        case "linked": .linked
        case "taken": .taken
        default: .cancelled
        }
    }
    
    // MARK: - Private
    
    private func createLink() async -> Result<IdentityPageLink, AgentPlatformError> {
        switch provider {
        case .apple: await agentPlatformService.createAppleLink()
        case .google: await agentPlatformService.createGoogleLink()
        }
    }
}

extension ProviderLinkPresenter.Outcome {
    // AGENT-PLATFORM (1.0.4, lane AN): the return URL is only a claim, so «added» and «taken» wait for the re-read of
    // `GET /me/sign-in-methods` that ends every flow, as Android does; a forged or mistaken return never says either.
    /// This outcome once the sign-in methods were read again (`nil` when the read failed): a claimed `linked` stands
    /// only when the read shows `provider` linked, `taken` only when it shows `provider` not linked.
    func confirmed(by methods: SignInMethods?, for provider: SignInProvider) -> Self {
        switch self {
        case .linked: methods?.isLinked(provider) == true ? .linked : .unconfirmed
        case .taken: methods?.isLinked(provider) == false ? .taken : .unconfirmed
        // AGENT-PLATFORM (1.0.4 hardening): the page may have linked it before the session failed.
        case .interrupted: methods?.isLinked(provider) == true ? .linked : .interrupted
        default: self
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5, row 16): what Settings says once adding `provider` ends; nothing
    /// after a cancel. An Apple ID or Google account of another Spiral account is said as such, never as a failure.
    func indicator(for provider: SignInProvider) -> UserIndicator? {
        switch self {
        case .linked:
            UserIndicator(title: provider.linkedTitle, icon: \.checkCircle)
        case .taken:
            UserIndicator(title: provider.takenTitle)
        case .cancelled, .unconfirmed:
            nil
        case .passcodeRequired:
            UserIndicator(title: UntranslatedL10n.screenSettingsSignInPasscodeRequired)
        case .failed:
            UserIndicator(title: provider.failedTitle)
        case .interrupted:
            UserIndicator(title: L10n.commonSomethingWentWrong)
        }
    }
}

// AGENT-PLATFORM (1.0.4, G7): what differs between adding Apple and adding Google.
extension SignInProvider {
    /// The return link's host, `spiral://<host>?result=…`.
    var returnHost: String {
        switch self {
        case .apple: "apple-linked"
        case .google: "google-linked"
        }
    }
    
    /// Names the flow in the log.
    var logName: String {
        "\(self) link"
    }
    
    /// Face ID's / the passcode's reason.
    var authReason: String {
        switch self {
        case .apple: UntranslatedL10n.screenSettingsAppleAuthReason
        case .google: UntranslatedL10n.screenSettingsGoogleAuthReason
        }
    }
    
    var linkedTitle: String {
        switch self {
        case .apple: UntranslatedL10n.screenSettingsAppleLinked
        case .google: UntranslatedL10n.screenSettingsGoogleLinked
        }
    }
    
    var takenTitle: String {
        switch self {
        case .apple: UntranslatedL10n.screenSettingsAppleTaken
        case .google: UntranslatedL10n.screenSettingsGoogleTaken
        }
    }
    
    var failedTitle: String {
        switch self {
        case .apple: UntranslatedL10n.screenSettingsAppleFailed
        case .google: UntranslatedL10n.screenSettingsGoogleFailed
        }
    }
}
