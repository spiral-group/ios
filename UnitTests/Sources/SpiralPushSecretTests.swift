//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 multi-account iOS-1, item 1; DESIGNS/multi-account-ios.md § 3.1, option B): every signed-in
// account has its own random Spiral push secret, the `client_secret` it registers with and the `cs` its pushes carry
// back. It lives in the app group's keychain, so the extension can match a push by it. It is never derived from the
// user id: a stranger could compute that, make their pushes look like the owner's, and use the 409 as an oracle for
// which account is on a phone.
//

import CryptoKit
import Foundation
import KeychainAccess
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralPushSecretTests {
    private let keychain = KeychainController(service: .tests, accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier)
    /// Unique per test, as the tests share the keychain and run in parallel.
    private let alice = "@alice-\(UUID().uuidString):example.com"
    private let bob = "@bob-\(UUID().uuidString):example.com"

    @Test
    func anAccountsSecretIsLongEnoughToAppend() throws {
        defer { forget(alice) }

        let secret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")

        // The backend refuses an `append` with a shorter secret, and any secret longer than 255 characters.
        #expect(secret.count >= 32)
        #expect(secret.count <= 255)
    }

    @Test
    func anAccountKeepsTheSameSecret() throws {
        defer { forget(alice) }

        let first = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")

        #expect(keychain.spiralPushSecret(forUserID: alice) == first, "made once, not on every ask")
    }

    /// AGENT-PLATFORM (1.0.5): the push round reads the secret of a taker not restored yet without making one, so an
    /// account with none stays without one.
    @Test
    func aStoredSecretIsReadWithoutMakingOne() throws {
        keychain.setRestorationToken(Self.restorationToken(for: alice), forUsername: alice)
        defer {
            keychain.removeRestorationTokenForUsername(alice)
            forget(alice)
        }

        #expect(keychain.storedSpiralPushSecret(ofSignedInUserID: alice) == nil)
        #expect(keychain.storedSpiralPushSecret(ofSignedInUserID: alice) == nil, "reading made a secret")

        let secret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")
        #expect(keychain.storedSpiralPushSecret(ofSignedInUserID: alice) == secret)

        keychain.removeSpiralPushSecret(forUserID: alice)
        #expect(keychain.storedSpiralPushSecret(ofSignedInUserID: alice) == nil)
    }

    /// AGENT-PLATFORM (1.0.5): a secret can outlive its account (a crash between the two removals at sign-out, or one
    /// that failed). Without a restoration token the account isn't signed in, so the round doesn't append beside it.
    @Test
    func aSecretWithoutARestorationTokenIsNotASignedInAccounts() throws {
        defer { forget(alice) }
        let secret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")

        #expect(keychain.storedSpiralPushSecret(ofSignedInUserID: alice) == nil, "a secret without a session counts as signed in")

        keychain.setRestorationToken(Self.restorationToken(for: alice), forUsername: alice)
        defer { keychain.removeRestorationTokenForUsername(alice) }
        #expect(keychain.storedSpiralPushSecret(ofSignedInUserID: alice) == secret)
    }

    /// The extension runs in its own process with its own controller: it reads the secret the app made.
    @Test
    func theSecretIsKeptInTheSharedKeychain() throws {
        defer { forget(alice) }
        let secret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")

        let extensionsKeychain = KeychainController(service: .tests, accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier)

        #expect(extensionsKeychain.spiralPushSecret(forUserID: alice) == secret)
        #expect(try extensionsKeychain.userID(forSpiralPushSecret: secret) == alice)
    }

    @Test
    func twoAccountsHaveDifferentSecrets() throws {
        defer {
            forget(alice)
            forget(bob)
        }

        let alicesSecret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")
        let bobsSecret = try #require(keychain.spiralPushSecret(forUserID: bob), "Bob has no push secret")

        #expect(alicesSecret != bobsSecret)
    }

    /// Signed out and in again, the same user id gets a new secret: it comes from chance, not from the id.
    @Test
    func theSecretIsNotDerivedFromTheUserID() throws {
        defer { forget(alice) }
        let first = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")

        keychain.removeSpiralPushSecret(forUserID: alice)
        let second = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no new push secret")

        #expect(first != second)
        for secret in [first, second] {
            #expect(!secret.contains(alice))
            // Upstream's `pusherNotificationClientIdentifier`, the Matrix pusher's `cs`, is the SHA-256 of the user id.
            let digest = SHA256.hash(data: Data(alice.utf8))
            #expect(secret != digest.map { String(format: "%02x", $0) }.joined())
            #expect(secret != Data(digest).base64EncodedString())
        }
    }

    @Test
    func secretsAreRandom() throws {
        let userIDs = (0..<20).map { "@user\($0)-\(UUID().uuidString):example.com" }
        defer { userIDs.forEach(forget) }

        let secrets = try userIDs.map { try #require(keychain.spiralPushSecret(forUserID: $0), "\($0) has no push secret") }

        #expect(Set(secrets).count == secrets.count)
    }

    /// A keychain that refuses the read (locked, say) is no proof the account has no secret: none is made over it.
    @Test
    func aReadErrorMakesNoSecret() throws {
        defer { forget(alice) }
        let refusing = KeychainController(service: .tests,
                                          accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier,
                                          readSpiralPushSecret: { _, _ in throw KeychainTestError.locked })

        #expect(refusing.spiralPushSecret(forUserID: alice) == nil)

        let stored = Keychain(service: KeychainControllerService.tests.spiralPushSecretsID,
                              accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier)
        #expect(try stored.getString(alice) == nil, "a secret was made over a failed read")
    }

    /// Two registrations asking at once for an account without a secret yet get one secret, not one each.
    @Test
    func concurrentCallersGetTheSameNewSecret() async {
        defer { forget(alice) }
        // A slow read, so the callers overlap.
        let slow = KeychainController(service: .tests,
                                      accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier,
                                      readSpiralPushSecret: { keychain, userID in
                                          Thread.sleep(forTimeInterval: 0.05)
                                          return try keychain.getString(userID)
                                      })
        let userID = alice

        let secrets = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<6 {
                group.addTask { slow.spiralPushSecret(forUserID: userID) }
            }
            var secrets: [String?] = []
            for await secret in group {
                secrets.append(secret)
            }
            return secrets
        }

        #expect(secrets.count == 6)
        #expect(Set(secrets.compactMap(\.self)).count == 1, "the callers got \(Set(secrets.compactMap(\.self)).count) secrets")
        #expect(secrets.allSatisfy { $0 != nil })
    }

    // MARK: - The extension's lookup

    /// A keychain that refuses the read is reported, not taken for "nobody holds it", so the extension logs it as a
    /// fault (review, round 2).
    @Test
    func aLookupTheKeychainRefusesThrows() throws {
        defer { forget(alice) }
        let secret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")
        let refusing = KeychainController(service: .tests,
                                          accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier,
                                          readSpiralPushSecret: { _, _ in throw KeychainTestError.locked })

        #expect(throws: (any Error).self) { try refusing.userID(forSpiralPushSecret: secret) }
    }

    /// One secret the keychain won't read doesn't hide another that matches (review, round 3).
    @Test
    func anUnreadableSecretDoesNotHideAMatch() throws {
        defer {
            forget(alice)
            forget(bob)
        }
        _ = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")
        let bobsSecret = try #require(keychain.spiralPushSecret(forUserID: bob), "Bob has no push secret")
        let bob = bob
        let partlyRefusing = KeychainController(service: .tests,
                                                accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier,
                                                readSpiralPushSecret: { keychain, userID in
                                                    guard userID == bob else { throw KeychainTestError.locked }
                                                    return try keychain.getString(userID)
                                                })

        #expect(try partlyRefusing.userID(forSpiralPushSecret: bobsSecret) == bob)
        #expect(throws: (any Error).self, "no match, and a read failed") {
            try partlyRefusing.userID(forSpiralPushSecret: "a-stranger's-secret-of-forty-two-characters")
        }
    }

    /// With no secret stored at all the lookup finds nobody, without an error.
    @Test
    func aLookupWithNoSecretsStoredFindsNobody() throws {
        // Its own store, which it empties, apart from the `.tests` one other tests fill at the same time.
        let isolated = KeychainController(service: .isolatedTests, accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier)
        isolated.removeAllSpiralPushSecrets()

        #expect(try isolated.userID(forSpiralPushSecret: "a-stranger's-secret-of-forty-two-characters") == nil)
    }

    @Test
    func aSecretNamesItsAccount() throws {
        defer {
            forget(alice)
            forget(bob)
        }
        let alicesSecret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")
        let bobsSecret = try #require(keychain.spiralPushSecret(forUserID: bob), "Bob has no push secret")

        #expect(try keychain.userID(forSpiralPushSecret: alicesSecret) == alice)
        #expect(try keychain.userID(forSpiralPushSecret: bobsSecret) == bob)
    }

    /// A stranger's `cs` names nobody, not even the one account on the phone.
    @Test
    func aSecretNoAccountHoldsNamesNobody() throws {
        defer { forget(alice) }
        _ = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")

        #expect(try keychain.userID(forSpiralPushSecret: "a-stranger's-secret-of-forty-two-characters") == nil)
    }

    // MARK: - Sign-out

    @Test
    func removingAnAccountsSecretForgetsItAndKeepsTheOthers() throws {
        defer {
            forget(alice)
            forget(bob)
        }
        let alicesSecret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")
        let bobsSecret = try #require(keychain.spiralPushSecret(forUserID: bob), "Bob has no push secret")

        keychain.removeSpiralPushSecret(forUserID: alice)

        #expect(try keychain.userID(forSpiralPushSecret: alicesSecret) == nil)
        #expect(try keychain.userID(forSpiralPushSecret: bobsSecret) == bob)
        #expect(keychain.spiralPushSecret(forUserID: bob) == bobsSecret)
    }

    /// Signing one account out (and deleting it, which signs it out) takes its secret with it, and only its own: its
    /// pushes still in flight are then dropped by the extension, the other account's still match.
    @Test
    func signingOutRemovesThatAccountsSecretOnly() throws {
        defer {
            forget(alice)
            forget(bob)
            keychain.removeRestorationTokenForUsername(alice)
            keychain.removeRestorationTokenForUsername(bob)
        }
        keychain.setRestorationToken(Self.restorationToken(for: alice), forUsername: alice)
        keychain.setRestorationToken(Self.restorationToken(for: bob), forUsername: bob)
        let alicesSecret = try #require(keychain.spiralPushSecret(forUserID: alice), "Alice has no push secret")
        let bobsSecret = try #require(keychain.spiralPushSecret(forUserID: bob), "Bob has no push secret")
        let store = UserSessionStore(keychainController: keychain,
                                     clientFactory: ClientFactoryMock(.init()),
                                     appSettings: AppSettings.volatile(),
                                     analyticsService: AnalyticsServiceMock(.init()),
                                     appHooks: AppHooks(),
                                     networkMonitor: NetworkMonitorMock(.init()),
                                     targetContext: .mock)

        store.logout(userID: alice)

        #expect(try keychain.userID(forSpiralPushSecret: alicesSecret) == nil, "Alice's secret outlived her sign-out")
        #expect(try keychain.userID(forSpiralPushSecret: bobsSecret) == bob)
    }

    // MARK: - Helpers

    private enum KeychainTestError: Error {
        case locked
    }

    private func forget(_ userID: String) {
        keychain.removeSpiralPushSecret(forUserID: userID)
    }

    private static func restorationToken(for userID: String) -> RestorationToken {
        RestorationToken(session: Session(accessToken: "accessToken",
                                          refreshToken: nil,
                                          userId: userID,
                                          deviceId: "deviceID",
                                          homeserverUrl: "https://example.com",
                                          oauthData: nil,
                                          slidingSyncVersion: .unstable),
                         sessionDirectories: .init(),
                         passphrase: RestorationTokenFixtures.passphrase,
                         pusherNotificationClientIdentifier: nil)
    }
}
