//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 multi-account iOS-1, item 4; DESIGNS/multi-account-ios.md § 2 rows 3–4, § 3.1 option B):
// the extension tells which account a Spiral push is for by its `cs`, the account's push secret echoed back by the
// platform. It drops a push whose `cs` no account on this phone holds, and one without `cs`: 1.0.4 always sends it,
// and there is no older build to guess for. The matched account is the push's receiver, and the feed words are read
// with its token, however many accounts are signed in.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing
import UserNotifications

struct SpiralPushReceiverTests {
    private static let alice = "@alice:example.com"
    private static let bob = "@bob:example.com"
    private static let alicesSecret = "alice-push-secret-aaaaaaaaaaaaaaaaaaaaaaaaa"
    private static let bobsSecret = "bob-push-secret-bbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    // MARK: - Matching by `cs`

    @Test
    func aPushIsForTheAccountWhoseSecretItCarries() {
        let receiverID = SpiralPushContentBuilder.receiverID(forPushWith: Self.payload(cs: Self.bobsSecret),
                                                             signedInUserIDs: [Self.alice, Self.bob],
                                                             accountForSecret: Self.keychainLookup)

        #expect(receiverID == Self.bob)
    }

    /// With one account nothing visible changes: its own pushes still name it.
    @Test
    func theOnlyAccountsPushIsStillForIt() {
        let receiverID = SpiralPushContentBuilder.receiverID(forPushWith: Self.payload(cs: Self.alicesSecret),
                                                             signedInUserIDs: [Self.alice],
                                                             accountForSecret: Self.keychainLookup)

        #expect(receiverID == Self.alice)
    }

    /// A stranger who registered this phone's push key with `append` sends pushes with their own `cs`.
    @Test
    func aPushWhoseSecretNoAccountHoldsIsDropped() {
        let receiverID = SpiralPushContentBuilder.receiverID(forPushWith: Self.payload(cs: "a-stranger's-secret-of-forty-two-characters"),
                                                             signedInUserIDs: [Self.alice],
                                                             accountForSecret: Self.keychainLookup)

        #expect(receiverID == nil, "a push no account on this phone registered for is never shown, not even to the only one")
    }

    /// No guess for a push without `cs`, not even with one account signed in (AGENTS.md § No legacy support).
    @Test
    func aPushWithoutASecretIsDropped() {
        for signedInUserIDs in [[Self.alice], [Self.alice, Self.bob]] {
            let receiverID = SpiralPushContentBuilder.receiverID(forPushWith: Self.payload(cs: nil),
                                                                 signedInUserIDs: signedInUserIDs,
                                                                 accountForSecret: Self.keychainLookup)

            #expect(receiverID == nil, "signed in: \(signedInUserIDs)")
        }
    }

    @Test
    func aPushWithAnEmptySecretIsDropped() {
        let receiverID = SpiralPushContentBuilder.receiverID(forPushWith: Self.payload(cs: ""),
                                                             signedInUserIDs: [Self.alice]) { _ in Self.alice }

        #expect(receiverID == nil)
    }

    /// A secret still in the keychain for an account whose session is gone (its sign-out stopped half-way) names
    /// nobody signed in: dropped rather than shown as someone else's.
    @Test
    func aPushForAnAccountNoLongerSignedInIsDropped() {
        let receiverID = SpiralPushContentBuilder.receiverID(forPushWith: Self.payload(cs: Self.bobsSecret),
                                                             signedInUserIDs: [Self.alice],
                                                             accountForSecret: Self.keychainLookup)

        #expect(receiverID == nil)
    }

    /// The matched account rides on the notification as its receiver, so a later lane can route its tap and its
    /// lock-screen actions to that account.
    @Test
    func aMatchedPushCarriesItsAccountAsTheReceiver() throws {
        let userInfo = Self.payload(cs: Self.bobsSecret)
        let receiverID = SpiralPushContentBuilder.receiverID(forPushWith: userInfo,
                                                             signedInUserIDs: [Self.alice, Self.bob],
                                                             accountForSecret: Self.keychainLookup)
        let base = UNMutableNotificationContent()
        base.userInfo = userInfo

        let content = try #require(SpiralPushContentBuilder.build(kind: "verification", subjectID: "v1", baseContent: base, receiverID: receiverID))

        #expect(content.receiverID == Self.bob)
    }

    // MARK: - Feed words

    /// A like, comment or reply push names who and what with the matched account's token, also with two signed in.
    @Test
    func theFeedWordsAreReadWithTheMatchedAccountsSession() throws {
        let sessions = [Self.credentials(Self.alice), Self.credentials(Self.bob)]

        let credentials = try #require(FeedPushActivityReader.credentials(forReceiver: Self.bob, among: sessions),
                                       "two sessions gave up on the words")

        #expect(credentials.userID == Self.bob)
        #expect(credentials.restorationToken.session.accessToken == "token-\(Self.bob)")
    }

    @Test
    func theFeedWordsUseTheOnlySessionWhenItIsTheReceiver() throws {
        let credentials = try #require(FeedPushActivityReader.credentials(forReceiver: Self.alice, among: [Self.credentials(Self.alice)]))

        #expect(credentials.userID == Self.alice)
    }

    /// The receiver's session is gone: the generic words stay, never another account's reading.
    @Test
    func theFeedWordsAreNeverReadWithAnotherAccountsSession() {
        #expect(FeedPushActivityReader.credentials(forReceiver: Self.bob, among: [Self.credentials(Self.alice)]) == nil)
    }

    // MARK: - Matrix pushes (1.0.4, multi-account iOS-6)

    @Test("A Matrix push is for the signed-in account whose pusher it came from")
    func aMatrixPushIsForItsPushersAccount() throws {
        let session = SpiralPushContentBuilder.matrixPushSession(clientID: "bob-client",
                                                                 credentials: [Self.credentials(Self.alice, clientID: "alice-client"),
                                                                               Self.credentials(Self.bob, clientID: "bob-client")],
                                                                 storedSessionCount: 2)

        guard case .signedIn(let credentials) = session else {
            Issue.record("Expected Bob's session, got \(session)")
            return
        }
        #expect(credentials.userID == Self.bob)
    }

    /// A pusher outlives an account removed without a server sign-out (a failed restore); with `append` no other
    /// account replaces it, so its pushes keep coming.
    @Test("A Matrix push from the pusher of an account no longer on the device is dropped, not shown bare")
    func aMatrixPushForAnAccountNotSignedInIsDropped() {
        for credentials in [[Self.credentials(Self.alice, clientID: "alice-client")], []] {
            let session = SpiralPushContentBuilder.matrixPushSession(clientID: "gone-client",
                                                                     credentials: credentials,
                                                                     storedSessionCount: credentials.count)

            guard case .notSignedIn = session else {
                Issue.record("Expected the push dropped with \(credentials.count) accounts, got \(session)")
                continue
            }
        }
    }

    @Test("A Matrix push matching none of the sessions read keeps its generic alert when others couldn't be read")
    func aMatrixPushWithUnreadSessionsKeepsItsAlert() {
        for storedSessionCount in [2, nil] {
            let session = SpiralPushContentBuilder.matrixPushSession(clientID: "bob-client",
                                                                     credentials: [Self.credentials(Self.alice, clientID: "alice-client")],
                                                                     storedSessionCount: storedSessionCount)

            guard case .unreadable = session else {
                Issue.record("Expected the push kept with \(String(describing: storedSessionCount)) stored, got \(session)")
                continue
            }
        }
    }

    // MARK: - Helpers

    /// The shape sygnal delivers: the `spiral` object, and the account's `cs` at the top level (backend
    /// `adapters/spiral_push.rs`, `notify_body`).
    private static func payload(cs: String?) -> [AnyHashable: Any] {
        var userInfo: [AnyHashable: Any] = ["spiral": ["kind": "verification", "id": "v1"],
                                            "aps": ["mutable-content": 1]]
        if let cs {
            userInfo["cs"] = cs
        }
        return userInfo
    }

    /// The keychain's lookup of the accounts' secrets on this phone.
    private static func keychainLookup(_ secret: String) -> String? {
        [alicesSecret: alice, bobsSecret: bob][secret]
    }

    private static func credentials(_ userID: String, clientID: String? = nil) -> KeychainCredentials {
        let session = Session(accessToken: "token-\(userID)",
                              refreshToken: nil,
                              userId: userID,
                              deviceId: "deviceID",
                              homeserverUrl: "https://example.com",
                              oauthData: nil,
                              slidingSyncVersion: .native)
        return KeychainCredentials(userID: userID,
                                   restorationToken: RestorationToken(session: session,
                                                                      sessionDirectories: .init(),
                                                                      passphrase: RestorationTokenFixtures.passphrase,
                                                                      pusherNotificationClientIdentifier: clientID))
    }
}
