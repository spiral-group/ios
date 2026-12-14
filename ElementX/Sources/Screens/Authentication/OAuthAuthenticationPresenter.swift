//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AuthenticationServices

/// Presents a web authentication session for an OAuth request.
///
/// In certain instances the URL may require opening an external app instead of using a WAS. Because of this
/// it is recommended to not encode the OAuth authentication within any state machines, as there is no guarantee
/// that any cancellations/failures will be communicated upwards.
class OAuthAuthenticationPresenter: NSObject {
    private let authenticationService: AuthenticationServiceProtocol
    private let redirectURL: URL
    private let presentationAnchor: UIWindow
    private let appMediator: AppMediatorProtocol
    private let presenterHook: OAuthAuthenticationPresenterHookProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    /// The data required to complete a request.
    struct Request {
        let session: ASWebAuthenticationSession
        let continuation: ResponseContinuation // AGENT-PLATFORM (1.0.4, lane U): resumed once, by `cancel()` too.
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): a request's continuation, resumed by whichever of the session, a universal link
    /// or `cancel()` answers first; the others do nothing.
    final class ResponseContinuation: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Response, Never>?
        
        init(_ continuation: CheckedContinuation<Response, Never>) {
            self.continuation = continuation
        }
        
        func resume(returning response: Response) {
            let continuation = lock.withLock {
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(returning: response)
        }
    }
    
    struct Response {
        let url: URL?
        let isExternal: Bool
        let error: Error?
    }
    
    private var activeRequest: Request?
    /// AGENT-PLATFORM (1.0.4, lane U): set by `cancel()`: a sign-in not exchanged yet ends as a cancellation.
    private var isCancelled = false
    /// AGENT-PLATFORM (1.0.4, lane U): set by `cancel(silently: true)`, when the flow that started this was left for a
    /// route: a failure it meets afterwards shows nothing over what replaced it. The flow still shown says its failures.
    private var isSilenced = false
    
    init(authenticationService: AuthenticationServiceProtocol,
         redirectURL: URL,
         presentationAnchor: UIWindow,
         appMediator: AppMediatorProtocol,
         presenterHook: OAuthAuthenticationPresenterHookProtocol,
         userIndicatorController: UserIndicatorControllerProtocol) {
        self.authenticationService = authenticationService
        self.redirectURL = redirectURL
        self.presentationAnchor = presentationAnchor
        self.appMediator = appMediator
        self.presenterHook = presenterHook
        self.userIndicatorController = userIndicatorController
        super.init()
    }
    
    /// Presents a web authentication session for the supplied data.
    ///
    /// **Note:** The failure case cannot be relied upon as a signal that the authentication has ended.
    /// In particular if the authentication URL requires opening an external app, then the user may return
    /// to the app without completing (or cancelling) the authentication.
    /// AGENT-PLATFORM (1.0.3): `exchangingCallback` runs once the web session has returned a callback, before it is exchanged.
    /// A caller that passes it shows its own wait, so no «Loading…» is drawn over it.
    func authenticate(using oAuthData: OAuthAuthorizationDataProxy,
                      exchangingCallback: (() -> Void)? = nil) async -> Result<UserSessionProtocol, AuthenticationServiceError> {
        // AGENT-PLATFORM (1.0.4, lane U): cancelled before it started, it doesn't start.
        guard !isCancelled else {
            await authenticationService.abortOAuthLogin(data: oAuthData)
            return .failure(.oAuthError(.userCancellation))
        }
        
        let authenticationURL = presenterHook.update(oAuthData.url, homeserver: oAuthData.homeserver)
        
        let response = await withCheckedContinuation { checkedContinuation in
            let continuation = ResponseContinuation(checkedContinuation) // AGENT-PLATFORM (1.0.4, lane U)
            let session = ASWebAuthenticationSession(url: authenticationURL, callback: .oAuthRedirectURL(redirectURL)) { url, error in
                MXLog.info("Handling callback from the session.")
                continuation.resume(returning: Response(url: url, isExternal: false, error: error))
            }
            
            session.prefersEphemeralWebBrowserSession = false
            session.presentationContextProvider = self
            session.additionalHeaderFields = [
                "X-Spiral-User-Agent": UserAgentBuilder.makeASCIIUserAgent() // AGENT-PLATFORM (Brief 0083 L1b): nothing reads the name
            ]
            
            activeRequest = Request(session: session, continuation: continuation)
            
            if authenticationURL.scheme == "https" || authenticationURL.scheme == "http" {
                session.start()
            } else {
                appMediator.open(authenticationURL)
            }
        }
        
        if response.isExternal {
            // Manually dismiss the web authentication session if the login was completed outside of the app.
            // Note: This doesn't trigger a callback so no need to worry about the continuation being called twice.
            activeRequest?.session.cancel()
        }
        activeRequest = nil
        
        // AGENT-PLATFORM (1.0.4, lane U): cancelled before a callback came, the login is aborted and nothing is shown.
        if isCancelled {
            await authenticationService.abortOAuthLogin(data: oAuthData)
            return .failure(.oAuthError(.userCancellation))
        }
        
        guard let url = response.url else {
            // Check for user cancellation (on the WAS sheet) to avoid showing an alert in that instance.
            if response.error?.isOAuthUserCancellation == true {
                // No need to show an error here, just abort and return a failure.
                await authenticationService.abortOAuthLogin(data: oAuthData)
                return .failure(.oAuthError(.userCancellation))
            }
            
            let errorDescription = response.error.map(String.init(describing:)) ?? "Unknown error"
            MXLog.error("Missing callback URL from the web authentication session: \(errorDescription)")
            
            showFailureIndicator()
            await authenticationService.abortOAuthLogin(data: oAuthData)
            return .failure(.oAuthError(.unknown))
        }
        
        // AGENT-PLATFORM (1.0.3): a caller's own wait replaces the indicator, only for a callback that can sign in. An
        // error response (the person cancelled on the web page) ends at once, so its wait would only flash.
        if let exchangingCallback, !Self.isErrorResponse(url) {
            exchangingCallback()
        } else {
            // Exchanging the callback with the homeserver can be slow, so show the loading indicator while we wait (the modal has already been dismissed).
            startLoading(delay: .milliseconds(50)) // Small delay to handle a cancellation callback without the indicator showing.
        }
        defer { stopLoading() }
        
        switch await authenticationService.loginWithOAuthCallback(url) {
        case .success(let userSession):
            return .success(userSession)
        case .failure(.oAuthError(.userCancellation)): // Check for user cancellation (on the MAS web page)
            // No need to show an error here, just return the failure.
            return .failure(.oAuthError(.userCancellation))
        case .failure(.accountAlreadyLoggedIn(let userID)): // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
            // The flow says so in its own words, not «Unknown error».
            MXLog.info("Adding an account ended at \(userID), already signed in.")
            return .failure(.accountAlreadyLoggedIn(userID: userID))
        case .failure(let error):
            MXLog.error("Error occurred: \(error)")
            // AGENT-PLATFORM (1.0.4, lane U): a flow left while it exchanged the callback says nothing over what replaced it.
            if !isSilenced {
                showFailureIndicator()
            }
            return .failure(error)
        }
    }
    
    /// This method will be used when the web authentication session redirects the user to an external
    /// authentication app. During normal use the redirect is handled automatically by the session's closure.
    func handleUniversalLinkCallback(_ url: URL) {
        guard let activeRequest else {
            MXLog.error("Failed to handle universal link callback. Missing request.")
            return
        }
        MXLog.info("Handling callback from a universal link.")
        activeRequest.continuation.resume(returning: Response(url: url, isExternal: true, error: nil))
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): `silently` when the flow is left for a route (`AuthenticationFlowCoordinator.abandon`).
    func cancel(silently: Bool = false) {
        isCancelled = true // AGENT-PLATFORM (1.0.4, lane U)
        isSilenced = isSilenced || silently
        let request = activeRequest
        request?.session.cancel()
        activeRequest = nil // Programatically cancelling the session doesn't trigger a callback.
        // AGENT-PLATFORM (1.0.4, lane U): so it is resumed here, and `authenticate` ends: the login is aborted, and the
        // flow and this presenter are released instead of waiting forever.
        request?.continuation.resume(returning: Response(url: nil, isExternal: false, error: nil))
    }
    
    /// AGENT-PLATFORM (1.0.3): an OAuth 2.0 error response (RFC 6749 § 4.1.2.1), in the query or, for the fragment
    /// response mode, the fragment.
    static func isErrorResponse(_ callbackURL: URL) -> Bool {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else { return false }
        var fragment = URLComponents()
        fragment.percentEncodedQuery = components.percentEncodedFragment
        return [components.queryItems, fragment.queryItems].contains { $0?.contains { $0.name == "error" } == true }
    }
    
    private var loadingIndicatorID: String {
        "\(Self.self)-Loading"
    }
    
    private var failureIndicatorID: String {
        "\(Self.self)-Failure"
    }
    
    private func startLoading(delay: Duration? = nil) {
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorID,
                                                              type: .modal,
                                                              title: L10n.commonLoading,
                                                              persistent: true),
                                                delay: delay)
    }
    
    private func stopLoading() {
        userIndicatorController.retractIndicatorWithId(loadingIndicatorID)
    }
    
    private func showFailureIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: failureIndicatorID,
                                                              type: .toast,
                                                              title: L10n.errorUnknown,
                                                              icon: \.close))
    }
}

// MARK: ASWebAuthenticationPresentationContextProviding

extension OAuthAuthenticationPresenter: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        presentationAnchor
    }
}

extension ASWebAuthenticationSession.Callback {
    static func oAuthRedirectURL(_ url: URL) -> Self {
        if url.scheme == "https", let host = url.host() {
            .https(host: host, path: url.path())
        } else if let scheme = url.scheme {
            .customScheme(scheme)
        } else {
            fatalError("Invalid OAuth redirect URL: \(url)")
        }
    }
}

// MARK: - Helpers

extension Error {
    var isOAuthUserCancellation: Bool {
        let nsError = self as NSError
        
        if nsError.domain == ASWebAuthenticationSessionErrorDomain,
           nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue,
           // If there's a failure reason then the cancellation wasn't made by the user.
           nsError.localizedFailureReason == nil {
            return true
        }
        
        return false
    }
}
