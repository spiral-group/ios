//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, ios-defects-verified-2026-11-25 § 6–7): `POST /me/push-devices/remove` against a stubbed
// transport. Sign-out and the notifications switch take the phone off Spiral's own pushes with it; the key travels
// in the body, a 204 is done (also for a key no longer registered), and the errors map as the registration's do.
//

import AgentPlatformClient
import Foundation
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct PushDeviceRemovalWireTests {
    private let testID = UUID().uuidString
    private let service: AgentPlatformService

    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PushDeviceURLProtocol.self]
        configuration.httpAdditionalHeaders = [PushDeviceURLProtocol.testIDHeader: testID]
        let client = try AgentPlatformClient(serverURL: "https://platform.test",
                                             authProvider: StaticAuthTokenProvider(token: "mat_test"),
                                             urlSession: URLSession(configuration: configuration))
        service = AgentPlatformService(client: client)
    }

    @Test
    func removingPostsThePushkeyInTheBodyAndA204IsDone() async throws {
        stub(status: 204)

        let result = await service.removePushDevice(pushkey: Self.pushkey)

        guard case .success = result else {
            Issue.record("A 204 should be a success, got \(result)")
            return
        }
        let request = try #require(PushDeviceURLProtocol.requests.withLock { $0[testID]?.last })
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/api/v1/me/push-devices/remove")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer mat_test")
        let bodyData = try #require(PushDeviceURLProtocol.bodies.withLock { $0[testID]?.last })
        let json = try JSONSerialization.jsonObject(with: bodyData)
        let body = try #require(json as? [String: String])
        #expect(body == ["pushkey": Self.pushkey], "the key travels in the body only, never in the URL")
        #expect(request.url?.query() == nil)
    }

    /// A pushkey the server finds empty or too long.
    @Test
    func aRefusedKeyIsAValidationFailure() async {
        stub(status: 400, body: Self.problem(400, detail: "pushkey"))

        guard case .failure(.validation) = await service.removePushDevice(pushkey: Self.pushkey) else {
            Issue.record("A 400 should be a validation failure")
            return
        }
    }

    @Test
    func aBodyThatDoesNotFitIsAValidationFailure() async {
        stub(status: 422, body: Self.problem(422, detail: "pushkey: missing field"))

        guard case .failure(.validation) = await service.removePushDevice(pushkey: Self.pushkey) else {
            Issue.record("A 422 should be a validation failure")
            return
        }
    }

    /// The registration's retry: a 401 is tried once more (the SDK may be landing a refresh), then it is unauthorized.
    @Test
    func aTokenThatStaysRefusedIsUnauthorizedAfterOneRetry() async {
        stub(status: 401, body: Self.problem(401))

        guard case .failure(.unauthorized) = await service.removePushDevice(pushkey: Self.pushkey) else {
            Issue.record("A persistent 401 should be unauthorized")
            return
        }
        #expect(PushDeviceURLProtocol.requests.withLock { $0[testID]?.count } == 2)
    }

    @Test
    func aServerFailureIsAServerError() async {
        stub(status: 500, body: Self.problem(500))

        guard case .failure(.serverError(status: 500)) = await service.removePushDevice(pushkey: Self.pushkey) else {
            Issue.record("A 500 should be a server error")
            return
        }
    }

    /// A server without the route (an older backend) is not a removal.
    @Test
    func aServerWithoutTheRouteIsNotFound() async {
        stub(status: 404, body: Self.problem(404))

        guard case .failure(.notFound) = await service.removePushDevice(pushkey: Self.pushkey) else {
            Issue.record("An undocumented 404 should be not found")
            return
        }
    }

    // MARK: - Registration (1.0.4, multi-account option B)

    /// The account's secret, the round's `append` and its taker's secret travel in the body.
    @Test
    func registeringSendsTheSecretAndTheAppend() async throws {
        stub(status: 204)

        let result = await service.registerPushDevice(pushkey: Self.pushkey, appID: "app.id", clientSecret: Self.secret, takerClientSecret: Self.takerSecret)

        guard case .success = result else {
            Issue.record("A 204 should be a success, got \(result)")
            return
        }
        let bodyData = try #require(PushDeviceURLProtocol.bodies.withLock { $0[testID]?.last })
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["pushkey"] as? String == Self.pushkey)
        #expect(body["app_id"] as? String == "app.id")
        #expect(body["client_secret"] as? String == Self.secret)
        #expect(body["append"] as? Bool == true)
        #expect(body["taker_client_secret"] as? String == Self.takerSecret)
    }

    /// A take sends no `append` and no taker's secret (1.0.4, the taker's secret of 2026-12-01).
    @Test
    func takingTheKeySendsNoTakerSecret() async throws {
        stub(status: 204)

        let result = await service.registerPushDevice(pushkey: Self.pushkey, appID: "app.id", clientSecret: Self.secret, takerClientSecret: nil)

        guard case .success = result else {
            Issue.record("A 204 should be a success, got \(result)")
            return
        }
        let bodyData = try #require(PushDeviceURLProtocol.bodies.withLock { $0[testID]?.last })
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["append"] as? Bool != true)
        #expect(body["taker_client_secret"] == nil)
        #expect(body["client_secret"] as? String == Self.secret)
    }

    /// The platform's three refusals of an `append` are told apart from any other 409, by the problem's type.
    @Test(arguments: ["/errors/push-client-secret-taken", "/errors/push-key-owners-cap-reached", "/errors/push-append-taker-mismatch"])
    func aRefusedAppendIsAPushKeyConflict(problemType: String) async {
        stub(status: 409, body: Data(#"{"type":"\#(problemType)","title":"x","status":409,"detail":"x"}"#.utf8))

        let result = await service.registerPushDevice(pushkey: Self.pushkey, appID: "app.id", clientSecret: Self.secret, takerClientSecret: Self.takerSecret)

        guard case .failure(.pushKeyConflict(let type)) = result else {
            Issue.record("A 409 should be a push key conflict, got \(result)")
            return
        }
        #expect(type == problemType)
    }

    // MARK: - Helpers

    nonisolated static let secret = "alice-spiral-push-secret-aaaaaaaaaaaaaaaaaaaa"
    nonisolated static let takerSecret = "bob-spiral-push-secret-bbbbbbbbbbbbbbbbbbbbbbbb"

    nonisolated static let pushkey = Data("device-token".utf8).base64EncodedString()

    private static func problem(_ status: Int, detail: String = "x") -> Data {
        Data(#"{"type":"/errors/x","title":"x","status":\#(status),"detail":"\#(detail)"}"#.utf8)
    }

    private func stub(status: Int, body: Data = Data()) {
        PushDeviceURLProtocol.stubs.withLock { $0[testID] = .init(status: status, body: body) }
    }
}

/// Answers each test from its own stub, told apart by a header every request of that test's session carries.
private nonisolated class PushDeviceURLProtocol: URLProtocol {
    struct Stub {
        let status: Int
        let body: Data
    }

    static let testIDHeader = "X-Test-ID"
    static let stubs = Mutex<[String: Stub]>([:])
    static let requests = Mutex<[String: [URLRequest]]>([:])
    static let bodies = Mutex<[String: [Data]]>([:])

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
        let body = Self.bodyData(of: request)
        Self.requests.withLock { $0[testID, default: []].append(request) }
        Self.bodies.withLock { $0[testID, default: []].append(body) }
        let stub = Self.stubs.withLock { $0[testID] } ?? Stub(status: 500, body: Data())

        var headers: [String: String] = [:]
        if !stub.body.isEmpty {
            headers["Content-Type"] = "application/problem+json"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }

    /// URLSession hands a protocol the body as a stream, not as `httpBody`; read it to the end.
    private static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
