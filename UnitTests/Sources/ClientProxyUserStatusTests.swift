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
