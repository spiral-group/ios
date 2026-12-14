//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, the spiral.19 swap): a post's artifact is read with Rust's bounded download
// (`Client.spiralPostArtifactFetch`). Its typed answers pass through as they are; anything else the SDK
// throws is an artifact that couldn't be fetched, never one refused.
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct ClientProxySpiralPostArtifactTests {
    let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))

    @Test
    func theBytesPassThrough() async throws {
        client.spiralPostArtifactFetchSourceReturnValue = Data("zip".utf8)
        let proxy = try await makeClientProxy()

        let result = await proxy.spiralPostArtifact(source: try Self.source())

        #expect(try result.get() == Data("zip".utf8))
    }

    @Test
    func aTypedAnswerPassesThrough() async throws {
        client.spiralPostArtifactFetchSourceThrowableError = SpiralArtifactFetchError.Undecryptable(msg: "bad key")
        let proxy = try await makeClientProxy()

        let result = await proxy.spiralPostArtifact(source: try Self.source())

        guard case .failure(.Undecryptable) = result else {
            Issue.record("not passed through: \(result)")
            return
        }
    }

    /// An error the SDK didn't type is the network's or the store's: the post may be fine, and is asked again.
    @Test
    func anUntypedErrorIsUnavailable() async throws {
        client.spiralPostArtifactFetchSourceThrowableError = ClientSDKMock.MockError.generic
        let proxy = try await makeClientProxy()

        let result = await proxy.spiralPostArtifact(source: try Self.source())

        guard case .failure(.Unavailable) = result else {
            Issue.record("not unavailable: \(result)")
            return
        }
    }

    private static func source() throws -> MediaSource {
        try MediaSourceProxy(url: URL(string: "mxc://spiral.md/artifact")!, mimeType: "application/zip").underlyingSource
    }

    private func makeClientProxy() async throws -> ClientProxy {
        try await ClientProxy(client: client,
                              networkMonitor: NetworkMonitorMock(.init()),
                              userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                              analyticsService: AnalyticsServiceMock(.init()))
    }
}
