//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK

struct KeychainCredentials {
    let userID: String
    let restorationToken: RestorationToken
}

// sourcery: AutoMockable
nonisolated protocol KeychainControllerProtocol: ClientSessionDelegate {
    // MARK: Restoration Tokens
    
    func setRestorationToken(_ restorationToken: RestorationToken, forUsername: String)
    func restorationTokens() -> [KeychainCredentials]
    func removeRestorationTokenForUsername(_ username: String)
    func removeAllRestorationTokens()
    
    /// Collects the homeservers of the sessions stored in the restoration tokens, skipping any tokens that can't be read.
    ///
    /// Unlike ``restorationTokens()`` this is non-destructive and doesn't log, so is safe to call before logging is configured.
    func collectSessionHomeservers() -> Set<String>
    
    // MARK: Spiral push secrets
    
    // AGENT-PLATFORM (1.0.4 multi-account): one random secret per account, the `client_secret` of its Spiral push
    // registration and the `cs` its pushes carry back, kept in the app group's keychain for the extension.
    
    /// The account's Spiral push secret, made at random the first time it is asked for. Nil when the keychain refuses.
    func spiralPushSecret(forUserID userID: String) -> String?
    /// AGENT-PLATFORM (1.0.5): the Spiral push secret of an account signed in on this phone (it has a restoration
    /// token), never making one. Nil when the account has no token or no secret, or the keychain refuses: a secret can
    /// outlive its account (a crash between the two removals at sign-out, or a removal that failed).
    func storedSpiralPushSecret(ofSignedInUserID userID: String) -> String?
    /// Forgets the account's secret, at its sign-out or deletion.
    func removeSpiralPushSecret(forUserID userID: String)
    /// Forgets every account's secret, as the store is reset.
    func removeAllSpiralPushSecrets()
    /// The account on this device whose secret `secret` is, without making one. The extension matches `cs` by it.
    /// Throws when the keychain can't be read, which is no proof that nobody holds the secret.
    func userID(forSpiralPushSecret secret: String) throws -> String?
    
    // MARK: App Secrets
    
    /// Whether or not an App Lock PIN code has been set.
    func containsPINCode() throws -> Bool
    /// Sets a new PIN code for App Lock.
    func setPINCode(_ pinCode: String) throws
    /// The PIN code required to unlock the app.
    func pinCode() -> String?
    /// Removes the App Lock PIN code.
    func removePINCode()
    /// Whether or not PIN code biometric state has been set.
    func containsPINCodeBiometricState() -> Bool
    /// Sets the PIN code biometric state for App Lock.
    func setPINCodeBiometricState(_ state: Data) throws
    /// The PIN code biometric state required to use Touch/Face ID to unlock the app.
    func pinCodeBiometricState() -> Data?
    /// Removes the App Lock PIN code biometric state.
    func removePINCodeBiometricState()
}
