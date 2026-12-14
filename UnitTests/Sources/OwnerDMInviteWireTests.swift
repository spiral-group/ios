//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, owner DM re-invite): `POST /agents/{id}/owner-dm/invite` against a stubbed transport — the
// room it answers, and each refusal mapped to the error the app tells the person by.
//

import AgentPlatformClient
import Foundation
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct OwnerDMInviteWireTests {
    private let testID = UUID().uuidString
    private let service: AgentPlatformService

    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OwnerDMInviteURLProtocol.self]
        configuration.httpAdditionalHeaders = [OwnerDMInviteURLProtocol.testIDHeader: testID]
        let client = try AgentPlatformClient(serverURL: "https://platform.test",
                                             authProvider: StaticAuthTokenProvider(token: "mat_test"),
                                             urlSession: URLSession(configuration: configuration))
        service = AgentPlatformService(client: client)
    }

    @Test(arguments: [("join", OwnerDMInvite.Membership.join), ("invite", .invite)])
    func theAnsweredRoomDecodes(membership: String, expected: OwnerDMInvite.Membership) async throws {
        stub(status: 200, body: Data(#"{"room_id":"!dm:spiral.md","membership":"\#(membership)"}"#.utf8))

        let invite = try await service.inviteOwnerToAgentDM(agentID: Self.agentID).get()

        #expect(invite == OwnerDMInvite(roomID: "!dm:spiral.md", membership: expected))
        let request = try #require(OwnerDMInviteURLProtocol.requests.withLock { $0[testID]?.last })
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/api/v1/agents/\(Self.agentID)/owner-dm/invite")
    }

    /// The mint cooldown: the person is told to wait a minute, not to retry at once.
    @Test
    func a429IsRateLimited() async {
        stub(status: 429, body: Self.problem(type: "/errors/too-many-requests", status: 429), headers: ["Retry-After": "42"])

        guard case .failure(.rateLimited) = await service.inviteOwnerToAgentDM(agentID: Self.agentID) else {
            Issue.record("A 429 should be rate limited")
            return
        }
    }

    /// The homeserver refused the repair: a retry won't help, so it isn't a server error to retry.
    @Test
    func a502IsTheHomeserverRefusing() async {
        stub(status: 502, body: Self.problem(type: "/errors/homeserver-refused", status: 502))

        guard case .failure(.homeserverRefused) = await service.inviteOwnerToAgentDM(agentID: Self.agentID) else {
            Issue.record("A 502 should be the homeserver refusing")
            return
        }
    }

    @Test
    func aPausedAgentsConflictIsAgentPaused() async {
        stub(status: 409, body: Self.problem(type: "/errors/agent-paused", status: 409))

        guard case .failure(.agentPaused) = await service.inviteOwnerToAgentDM(agentID: Self.agentID) else {
            Issue.record("A 409 agent-paused should be agent paused")
            return
        }
    }

    @Test
    func anArchivedAgentsConflictIsAConflict() async {
        stub(status: 409, body: Self.problem(type: "/errors/conflict", status: 409))

        guard case .failure(.conflict) = await service.inviteOwnerToAgentDM(agentID: Self.agentID) else {
            Issue.record("A 409 conflict should be a conflict")
            return
        }
    }

    @Test
    func a503IsAServerError() async {
        stub(status: 503, body: Self.problem(type: "/errors/service-unavailable", status: 503))

        guard case .failure(.serverError(status: 503)) = await service.inviteOwnerToAgentDM(agentID: Self.agentID) else {
            Issue.record("A 503 should be a server error")
            return
        }
    }

    // MARK: - Helpers

    nonisolated static let agentID = "0199d0a1-7c2e-7b44-9a51-3f1e2d4c5b02"

    private static func problem(type: String, status: Int) -> Data {
        Data(#"{"type":"\#(type)","title":"x","status":\#(status),"detail":"x"}"#.utf8)
    }

    private func stub(status: Int, body: Data, headers: [String: String] = [:]) {
        OwnerDMInviteURLProtocol.stubs.withLock { $0[testID] = .init(status: status, body: body, headers: headers) }
    }
}

/// Answers each test from its own stub, told apart by a header every request of that test's session carries.
private nonisolated class OwnerDMInviteURLProtocol: URLProtocol {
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
