//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.3, operator 2026-11-20): how the account signs in —
// a sign-in phrase, Sign in with Apple, Sign in with Google (1.0.4, G7), or several
// (`GET /me/sign-in-methods`). It lives with the settings because `AccountSettings` keeps
// the last answer and the extensions compile it; the wire mapping is in
// `AgentPlatformService+SignInMethods`.
//

import Foundation

/// The account's sign-in methods. A field the server did not send is
/// unknown (`nil`), and the screens keep their usual wording for it: an older
/// server without the route reads the same as one that failed to answer.
nonisolated struct SignInMethods: Equatable, Codable {
    /// The account has a sign-in phrase; `nil` when unknown.
    let phrase: Bool?
    /// Sign in with Apple is linked; `nil` when unknown.
    let apple: Bool?
    /// The server offers Sign in with Apple. Missing means it does not.
    let appleAvailable: Bool
    /// Sign in with Google is linked; `nil` when unknown.
    let google: Bool?
    /// The server offers Sign in with Google. Missing means it does not.
    let googleAvailable: Bool

    /// Nothing is known: the read failed or the server has no such route.
    static let unknown = SignInMethods(phrase: nil, apple: nil, appleAvailable: false)

    init(phrase: Bool?, apple: Bool?, appleAvailable: Bool, google: Bool? = nil, googleAvailable: Bool = false) {
        self.phrase = phrase
        self.apple = apple
        self.appleAvailable = appleAvailable
        self.google = google
        self.googleAvailable = googleAvailable
    }

    // AGENT-PLATFORM (1.0.4, G7): the answer 1.0.3 cached has no Google keys; it reads as Google unknown, so Security
    // still draws its other rows on the first frame.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(phrase: container.decodeIfPresent(Bool.self, forKey: .phrase),
                      apple: container.decodeIfPresent(Bool.self, forKey: .apple),
                      appleAvailable: container.decode(Bool.self, forKey: .appleAvailable),
                      google: container.decodeIfPresent(Bool.self, forKey: .google),
                      googleAvailable: container.decodeIfPresent(Bool.self, forKey: .googleAvailable) ?? false)
    }

    /// This answer, with any field it left unknown taken from `known`: a partial answer
    /// never erases a good one. The `…Available` flags can't say they are unknown, so a
    /// partial answer keeps the known values of them too.
    func filling(from known: SignInMethods) -> SignInMethods {
        guard phrase == nil || apple == nil || google == nil else { return self }
        return SignInMethods(phrase: phrase ?? known.phrase,
                             apple: apple ?? known.apple,
                             appleAvailable: known.appleAvailable,
                             google: google ?? known.google,
                             googleAvailable: known.googleAvailable)
    }

    /// Only an account known to have no phrase gets «Add sign-in phrase».
    var addsFirstPhrase: Bool {
        phrase == false
    }

    /// The Apple row: hidden unless the server answered about it.
    var appleRow: ProviderRow? {
        switch apple {
        case .some(true): .linked
        case .some(false) where appleAvailable: .add
        default: nil
        }
    }

    // AGENT-PLATFORM (1.0.4, G7): the contract shows Google only while the server offers it, linked or not.
    /// The Google row: hidden unless the server offers Sign in with Google and answered about it.
    var googleRow: ProviderRow? {
        guard googleAvailable else { return nil }
        switch google {
        case .some(true): return .linked
        case .some(false): return .add
        case nil: return nil
        }
    }

    /// The row of `provider`.
    func row(for provider: SignInProvider) -> ProviderRow? {
        switch provider {
        case .apple: appleRow
        case .google: googleRow
        }
    }

    /// Whether `provider` is linked; `nil` when unknown.
    func isLinked(_ provider: SignInProvider) -> Bool? {
        switch provider {
        case .apple: apple
        case .google: google
        }
    }

    /// A sign-in provider's row in Security.
    enum ProviderRow: Equatable, Codable {
        /// «Sign in with Apple · Connected» (or Google), not tappable.
        case linked
        /// «Add Sign in with Apple» (or Google).
        case add
    }
}

/// AGENT-PLATFORM (1.0.4, G7): a provider whose sign-in can be added to the account from Security.
nonisolated enum SignInProvider: Equatable, CustomStringConvertible {
    case apple
    case google

    var description: String {
        switch self {
        case .apple: "Apple"
        case .google: "Google"
        }
    }
}
