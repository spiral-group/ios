//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (DECISIONS 2026-11-30, «User status on in 1.0.4, without the automatic «in a call»»):
// User Status follows the homeserver again, and the automatic call status (MSC4426) is never enabled.
//

import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct ClientProxyUserStatusTests {
    let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))

    @Test("User status support is the SDK's answer", arguments: [true, false])
    func supportFollowsTheSDK(isSupported: Bool) async throws {
        client.isUserStatusSupportedReturnValue = isSupported
        let clientProxy = try await makeClientProxy()

        let result = await clientProxy.isUserStatusSupported()

        #expect(try result.get() == isSupported)
        #expect(client.isUserStatusSupportedCallsCount == 1)
    }

    @Test("A failed support check is reported as a failure")
    func failedCheck() async throws {
        client.isUserStatusSupportedThrowableError = ClientSDKMock.MockError.generic
        let clientProxy = try await makeClientProxy()

        let result = await clientProxy.isUserStatusSupported()

        #expect(throws: ClientProxyError.self) { try result.get() }
    }

    @Test("The automatic call status is never enabled, even when the homeserver supports user status")
    func automaticCallStatusStaysOff() async throws {
        client.isUserStatusSupportedReturnValue = true
        let clientProxy = try await makeClientProxy()
        _ = await clientProxy.isUserStatusSupported()

        // Upstream enabled it from a start-up task right after the support check; give such a task time to run.
        try await Task.sleep(for: .milliseconds(500))

        #expect(!client.enableAutomaticCallStatusEnabledCalled)
    }

    private func makeClientProxy() async throws -> ClientProxy {
        try await ClientProxy(client: client,
                              networkMonitor: NetworkMonitorMock(.init()),
                              userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                              analyticsService: AnalyticsServiceMock(.init()))
    }
}

// AGENT-PLATFORM (1.0.5, Q11, a scoped check): the saved account name follows only a profile the server gave. The
// own-profile subscription's first value is the store's, an empty default before the first sync.
@MainActor
struct ClientProxyLoadedProfileTests {
    let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))

    @Test("The store's empty default before the first sync isn't a loaded profile")
    func emptyStoredProfileIsNotLoaded() async throws {
        let (clientProxy, listener) = try await makeSubscribedClientProxy()

        listener.onUpdate(profile: profile())
        try await Task.sleep(for: .milliseconds(200))

        #expect(!clientProxy.hasLoadedUserProfile)
    }

    @Test("A stored profile with a name is loaded")
    func storedProfileWithANameIsLoaded() async throws {
        let (clientProxy, listener) = try await makeSubscribedClientProxy()

        listener.onUpdate(profile: profile(displayName: "Olena"))
        try await waitFor { clientProxy.userProfilePublisher.value.displayName == "Olena" }

        #expect(clientProxy.hasLoadedUserProfile)
    }

    @Test("A sync's profile is loaded, even with no name")
    func syncedProfileIsLoaded() async throws {
        let (clientProxy, listener) = try await makeSubscribedClientProxy()

        listener.onUpdate(profile: profile())
        listener.onUpdate(profile: profile())
        try await Task.sleep(for: .milliseconds(200))

        #expect(clientProxy.hasLoadedUserProfile)
        #expect(clientProxy.userProfilePublisher.value.displayName == nil)
    }

    private func profile(displayName: String? = nil) -> MatrixRustSDK.UserProfile {
        MatrixRustSDK.UserProfile(userId: "@alice:matrix.org", displayName: displayName, avatarUrl: nil, status: nil, call: nil)
    }

    private func makeSubscribedClientProxy() async throws -> (ClientProxy, ProfileListener) {
        client.isProfilesSlidingSyncExtensionSupportedReturnValue = true
        client.subscribeToOwnProfileListenerReturnValue = TaskHandleSDKMock()
        let clientProxy = try await ClientProxy(client: client,
                                                networkMonitor: NetworkMonitorMock(.init()),
                                                userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                                                analyticsService: AnalyticsServiceMock(.init()))
        try await waitFor { client.subscribeToOwnProfileListenerReceivedListener != nil }
        return try (clientProxy, #require(client.subscribeToOwnProfileListenerReceivedListener))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
