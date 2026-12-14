//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 R1, review A1/A2): the SDK keeps a session's tokens after a sign-out's request, so its
// platform sync (`spiral-platform`) stops before the request, and nothing behind `PlatformSync` starts it again.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct ClientProxySignOutTests {
    let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
    let sync = SpiralPlatformSyncSDKMock()
    private let calls = SignOutCallLog()

    init() {
        client.spiralPlatformSyncConfigMeEffectsThrowableError = nil
        client.spiralPlatformSyncConfigMeEffectsReturnValue = sync
        sync.stopClosure = { [calls] in calls.append("stop") }
        sync.startInBackgroundClosure = { [calls] _ in calls.append("start") }
    }

    @Test
    func logoutStopsThePlatformSyncBeforeItsRequest() async throws {
        client.logoutClosure = { [calls] in calls.append("logout") }
        let clientProxy = try await makeClientProxy()

        await clientProxy.logout()

        #expect(calls.entries == ["stop", "logout"])
        #expect(clientProxy.isSigningOut)
    }

    @Test
    func deactivationStopsThePlatformSyncAndARefusalDoesNotStartItBehindPlatformSync() async throws {
        client.deactivateAccountPasswordEraseDataClosure = { [calls] _, _ in
            calls.append("deactivate")
            throw ClientSDKMock.MockError.generic
        }
        let clientProxy = try await makeClientProxy()

        _ = await clientProxy.deactivateAccount(password: "wrong", eraseData: false)

        #expect(calls.entries == ["stop", "deactivate"])
        #expect(!clientProxy.isSigningOut)
    }

    private func makeClientProxy() async throws -> ClientProxy {
        let clientProxy = try await ClientProxy(client: client,
                                                networkMonitor: NetworkMonitorMock(.init()),
                                                userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                                                analyticsService: AnalyticsServiceMock(.init()))
        _ = try #require(clientProxy.makeSpiralPlatformSync(baseURL: URL(string: "https://platform.spiral.md")!,
                                                            language: "en",
                                                            effects: PlatformSyncEffects()))
        return clientProxy
    }
}

/// The order of the SDK's calls, written from the mocks' closures off the main actor.
private nonisolated final class SignOutCallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var entries: [String] {
        lock.withLock { storage }
    }

    func append(_ entry: String) {
        lock.withLock { storage.append(entry) }
    }
}

// AGENT-PLATFORM (operator 2026-12-12): «Connecting…» replaces Element's offline toast, so «unreachable» must be true
// with no network: opened offline, and when the network drops while running. (Here beside the other lifecycle suite:
// a new file would regenerate the project.)
@MainActor
struct ClientProxyReachabilityTests {
    let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
    let network = CurrentValueSubject<NetworkMonitorReachability, Never>(.reachable)

    @Test("Opened with no network, the homeserver is unreachable")
    func resumedOfflineIsUnreachable() async throws {
        network.send(.unreachable)
        let clientProxy = try await makeClientProxy()

        await clientProxy.resumeServices()

        #expect(clientProxy.homeserverReachabilityPublisher.value == .unreachable)
    }

    @Test("A network loss while running is unreachable at once, and a pause says nothing")
    func networkLossWhileRunningIsUnreachable() async throws {
        let clientProxy = try await makeClientProxy()
        await clientProxy.resumeServices()
        // The proxy resumes once more on its own, from the network's first value; let that land first, so it can't
        // overwrite what this test asserts (seen under a full suite's load).
        try await Task.sleep(for: .milliseconds(300))
        #expect(clientProxy.homeserverReachabilityPublisher.value == .reachable)

        network.send(.unreachable)
        for _ in 0..<300 where clientProxy.homeserverReachabilityPublisher.value != .unreachable {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(clientProxy.homeserverReachabilityPublisher.value == .unreachable)

        // The network coming back resumes the services; then an intentional pause, and a loss while paused.
        network.send(.reachable)
        for _ in 0..<300 where clientProxy.homeserverReachabilityPublisher.value != .reachable {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(clientProxy.homeserverReachabilityPublisher.value == .reachable)
        await clientProxy.pauseServices()
        network.send(.unreachable)
        try await Task.sleep(for: .milliseconds(100))
        #expect(clientProxy.homeserverReachabilityPublisher.value == .suspended)
    }

    private func makeClientProxy() async throws -> ClientProxy {
        try await ClientProxy(client: client,
                              networkMonitor: NetworkMonitorMock(.init(reachabilityPublisher: network.asCurrentValuePublisher())),
                              userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                              analyticsService: AnalyticsServiceMock(.init()))
    }
}
