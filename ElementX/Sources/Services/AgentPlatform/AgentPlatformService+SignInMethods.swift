//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.3, operator 2026-11-20): how the account signs in, and
// adding Sign in with Apple to it; 1.0.4 (G7) adds Sign in with Google.
//

import AgentPlatformClient
import Foundation

extension AgentPlatformService {
    func fetchSignInMethods() async -> Result<SignInMethods, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            switch try await client.underlying.getSignInMethods() {
            case .ok(let ok):
                return try .success(SignInMethods(ok.body.json))
            case .unauthorized:
                return .failure(.unauthorized)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .serviceUnavailable:
                return .failure(.serverError(status: 503))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    func createAppleLink() async -> Result<IdentityPageLink, AgentPlatformError> {
        await withUnauthorizedRetry { [client, identityHost] in
            switch try await client.underlying.createAppleLink() {
            case .ok(let ok):
                let body = try ok.body.json
                return Self.identityPageLink(body.url, returnNonce: body.returnNonce, identityHost: identityHost)
            case .unauthorized:
                return .failure(.unauthorized)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    // AGENT-PLATFORM (1.0.4, G7): the same shape as the Apple link.
    func createGoogleLink() async -> Result<IdentityPageLink, AgentPlatformError> {
        await withUnauthorizedRetry { [client, identityHost] in
            switch try await client.underlying.createGoogleLink() {
            case .ok(let ok):
                let body = try ok.body.json
                return Self.identityPageLink(body.url, returnNonce: body.returnNonce, identityHost: identityHost)
            case .unauthorized:
                return .failure(.unauthorized)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    // AGENT-PLATFORM (1.0.4, lane AR): an empty nonce would match a return's empty `&nonce=`, so it is refused too.
    /// The identity page and its return nonce, when the page may open (`identityPageURL`) and the nonce isn't empty.
    nonisolated static func identityPageLink(_ string: String, returnNonce: String, identityHost: String?) -> Result<IdentityPageLink, AgentPlatformError> {
        guard !returnNonce.isEmpty else {
            return .failure(.validation(detail: "identity page return nonce"))
        }
        return identityPageURL(string, identityHost: identityHost).map { IdentityPageLink(url: $0, returnNonce: returnNonce) }
    }
    
    /// A one-time identity page opens only if it is `https` on the identity host this
    /// environment's server sends (`id.<server>`), or on any host when that is not known.
    /// `ASWebAuthenticationSession` raises an exception on anything but http(s).
    nonisolated static func identityPageURL(_ string: String, identityHost: String?) -> Result<URL, AgentPlatformError> {
        guard let url = URL(string: string),
              url.scheme?.lowercased() == "https",
              let host = url.host(), !host.isEmpty,
              identityHost.map({ host.lowercased() == $0.lowercased() }) ?? true else {
            return .failure(.validation(detail: "identity page url"))
        }
        return .success(url)
    }
}

extension SignInMethods {
    nonisolated init(_ response: Components.Schemas.SignInMethodsResponse) {
        self.init(phrase: response.phrase,
                  apple: response.apple,
                  appleAvailable: response.appleAvailable,
                  google: response.google,
                  googleAvailable: response.googleAvailable)
    }
}
