//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0082 E2E, FD5): a MAS access token lives five
// minutes, and the platform refused an expired one while the SDK had no
// reason yet to refresh it; every feed read failed until the next sync's
// own 401. After a platform 401 the bridge asks the SDK for a newer token
// (1.0.4 R1: `spiral_newer_access_token`, one refresh per session, shared with
// the platform sync's stream).
//

import MatrixRustSDK
@testable import Spiral
import Testing

struct MatrixSDKAuthBridgeTests {
    private let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
    private let keychain = KeychainControllerMock()
    private let stored = StoredToken("mat_stale")

    init() {
        keychain.restorationTokensClosure = { [stored] in [Self.credentials(accessToken: stored.value)] }
    }

    @Test
    func aRefusedTokenIsRefreshedThroughTheSDK() async {
        clientProxy.spiralNewerAccessTokenRejectedClosure = { [stored] _ in
            stored.value = "mat_fresh"
            return "mat_fresh"
        }
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == "mat_fresh")
        #expect(clientProxy.spiralNewerAccessTokenRejectedCallsCount == 1)
        #expect(clientProxy.spiralNewerAccessTokenRejectedReceivedRejected == "mat_stale")
        #expect(await bridge.currentAccessToken() == "mat_fresh")
    }

    @Test
    func aNewerTokenInTheKeychainNeedsNoRefresh() async {
        stored.value = "mat_fresh"
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == "mat_fresh")
        #expect(clientProxy.spiralNewerAccessTokenRejectedCallsCount == 0)
    }

    @Test
    func noNewerTokenIsNone() async {
        clientProxy.spiralNewerAccessTokenRejectedReturnValue = nil
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == nil)
        #expect(clientProxy.spiralNewerAccessTokenRejectedCallsCount == 1)
    }

    @Test
    func theRejectedTokenBackFromTheSDKIsNone() async {
        clientProxy.spiralNewerAccessTokenRejectedReturnValue = "mat_stale"
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == nil)
    }

    /// Review A3: the SDK keeps its tokens in memory after the account's keychain entry is gone; the bridge gives none.
    @Test
    func noTokenOnceTheKeychainEntryIsGone() async {
        keychain.restorationTokensClosure = { [] }
        clientProxy.spiralNewerAccessTokenRejectedReturnValue = "mat_fresh"
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.currentAccessToken() == nil)
        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == nil)
        #expect(clientProxy.spiralNewerAccessTokenRejectedCallsCount == 0, "Not asked once the entry is gone")
    }

    /// Review N4: once a sign-out has begun on this device, its token is about to be revoked; no refresh is asked for.
    @Test
    func noRefreshOnceASignOutHasBegun() async {
        clientProxy.isSigningOut = true
        clientProxy.spiralNewerAccessTokenRejectedReturnValue = "mat_fresh"
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == nil)
        #expect(clientProxy.spiralNewerAccessTokenRejectedCallsCount == 0, "Not asked once the sign-out began")
    }

    /// Review L4: a sign-out that begins while the SDK refreshes: its token isn't given.
    @Test
    func noTokenWhenASignOutBeginsDuringTheRefresh() async {
        let clientProxy = clientProxy
        clientProxy.spiralNewerAccessTokenRejectedClosure = { _ in
            clientProxy.isSigningOut = true
            return "mat_fresh"
        }
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == nil)
        #expect(clientProxy.spiralNewerAccessTokenRejectedCallsCount == 1)
    }

    /// The entry goes while the SDK refreshes (a sign-out meanwhile): its token isn't given.
    @Test
    func noTokenWhenTheKeychainEntryGoesDuringTheRefresh() async {
        let keychain = keychain
        clientProxy.spiralNewerAccessTokenRejectedClosure = { _ in
            keychain.restorationTokensClosure = { [] }
            return "mat_fresh"
        }
        let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy, keychainController: keychain)

        #expect(await bridge.refreshedAccessToken(replacing: "mat_stale") == nil)
        #expect(clientProxy.spiralNewerAccessTokenRejectedCallsCount == 1)
    }

    // MARK: - Helpers

    private static func credentials(accessToken: String) -> KeychainCredentials {
        KeychainCredentials(userID: "@me:spiral.md",
                            restorationToken: RestorationToken(session: Session(accessToken: accessToken,
                                                                                refreshToken: "refresh",
                                                                                userId: "@me:spiral.md",
                                                                                deviceId: "DEVICE",
                                                                                homeserverUrl: "https://matrix.spiral.md",
                                                                                oauthData: nil,
                                                                                slidingSyncVersion: .unstable),
                                                               sessionDirectories: .init(),
                                                               passphrase: RestorationTokenFixtures.passphrase,
                                                               pusherNotificationClientIdentifier: "pusher"))
    }
}

/// The keychain's access token, as the SDK's refresh would leave it.
private final class StoredToken {
    var value: String

    init(_ value: String) {
        self.value = value
    }
}
