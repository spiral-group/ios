//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, invites without a limit): `GET /me/invite` and its list against a stubbed transport, as the server
// answers now and as its release before does, without `unlimited`, `total` and pages.
//

import AgentPlatformClient
import Foundation
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct InviteLinkWireTests {
    private let testID = UUID().uuidString
    private let service: AgentPlatformService

    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InviteLinkURLProtocol.self]
        configuration.httpAdditionalHeaders = [InviteLinkURLProtocol.testIDHeader: testID]
        let client = try AgentPlatformClient(serverURL: "https://platform.test",
                                             authProvider: StaticAuthTokenProvider(token: "mat_test"),
                                             urlSession: URLSession(configuration: configuration))
        service = AgentPlatformService(client: client)
    }

    @Test
    func anUnlimitedLinkDecodes() async throws {
        stub(#"{"token":"Qz8Hf72Kd91","url":"https://spiral.md/join/Qz8Hf72Kd91","max_uses":33,"used":23,"unlimited":true}"#)

        let invite = try await service.fetchMyInvite().get()

        #expect(invite.isUnlimited)
        #expect(!invite.isExhausted)
    }

    @Test
    func aLinkWithoutUnlimitedHasTenSeats() async throws {
        stub(#"{"token":"Qz8Hf72Kd91","url":"https://spiral.md/join/Qz8Hf72Kd91","max_uses":10,"used":3}"#)

        let invite = try await service.fetchMyInvite().get()

        #expect(!invite.isUnlimited)
        #expect(invite.maxUses == 10)
        #expect(invite.seatsLeft == 7)
    }

    @Test
    func aPageCarriesTheTotalAndTheNextCursor() async throws {
        stub(#"{"joined":[\#(Self.alice)],"total":128,"next_cursor":"b+/=2"}"#)

        let page = try await service.fetchInviteJoinedPage(after: "a+/=1").get()

        #expect(page.joined.map(\.userID) == ["@alice:spiral.md"])
        #expect(page.total == 128)
        #expect(page.nextCursor == "b+/=2")
        let url = try #require(InviteLinkURLProtocol.requests.withLock { $0[testID]?.last?.url })
        #expect(url.path() == "/api/v1/me/invite/joined")
        // Read as a server reads it, where a bare «+» is a space.
        #expect(url.query(percentEncoded: true)?.replacing("+", with: " ").removingPercentEncoding == "cursor=a+/=1")
    }

    @Test
    func aListWithoutATotalIsAsLongAsItIs() async throws {
        stub(#"{"joined":[\#(Self.alice),\#(Self.bohdan)]}"#)

        let page = try await service.fetchInviteJoinedPage(after: nil).get()

        #expect(page.total == 2)
        #expect(page.nextCursor == nil)
        let url = try #require(InviteLinkURLProtocol.requests.withLock { $0[testID]?.last?.url })
        #expect(url.query() == nil)
    }

    @Test
    func aRefusedCursorIsAFailedPage() async {
        stub(#"{"type":"/errors/validation-failed","title":"x","status":400,"detail":"cursor"}"#, status: 400)

        guard case .failure(.validation) = await service.fetchInviteJoinedPage(after: "x") else {
            Issue.record("A 400 should be a validation error")
            return
        }
    }

    // MARK: - Helpers

    private static let alice = #"{"user_id":"@alice:spiral.md","joined_at":"2026-12-24T10:00:00Z"}"#
    private static let bohdan = #"{"user_id":"@bohdan:spiral.md","joined_at":"2026-12-23T10:00:00Z"}"#

    private func stub(_ body: String, status: Int = 200) {
        InviteLinkURLProtocol.stubs.withLock { $0[testID] = .init(status: status, body: Data(body.utf8), headers: [:]) }
    }
}

/// Answers each test from its own stub, told apart by a header every request of that test's session carries.
private nonisolated class InviteLinkURLProtocol: URLProtocol {
    struct Stub {
        let status: Int
        let body: Data
        let headers: [String: String]
    }

    static let testIDHeader = "X-Test-ID"
    static let stubs = Mutex<[String: Stub]>([:])
    static let requests = Mutex<[String: [URLRequest]]>([:])

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let testID = request.value(forHTTPHeaderField: Self.testIDHeader) ?? ""
        Self.requests.withLock { $0[testID, default: []].append(request) }
        let stub = Self.stubs.withLock { $0[testID] } ?? Stub(status: 500, body: Data(), headers: [:])

        let contentType = stub.status == 200 ? "application/json" : "application/problem+json"
        let headers = stub.headers.merging(["Content-Type": contentType]) { current, _ in current }
        guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }
}
