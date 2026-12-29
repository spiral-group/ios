//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): `POST /me/phone-link` and `POST /me/phone/complete` against a stubbed transport.
//

import AgentPlatformClient
import Foundation
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct PhoneLinkWireTests {
    private let testID = UUID().uuidString
    private let service: AgentPlatformService
    private let code = "Zk3abcdefghijklmnopqrstuvwxyz0123456789-_AB"
    
    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PhoneLinkURLProtocol.self]
        configuration.httpAdditionalHeaders = [PhoneLinkURLProtocol.testIDHeader: testID]
        let client = try AgentPlatformClient(serverURL: "https://platform.test",
                                             authProvider: StaticAuthTokenProvider(token: "mat_test"),
                                             urlSession: URLSession(configuration: configuration))
        service = AgentPlatformService(client: client, identityHost: "id.platform.test")
    }
    
    @Test
    func aPageOpensOnTheIdentityHostAlone() async throws {
        stub(200, #"{"url":"https://id.platform.test/phone/link?ticket=t1","return_nonce":"Q2"}"#)
        let link = try await service.createPhoneLink().get()
        #expect(link == IdentityPageLink(url: "https://id.platform.test/phone/link?ticket=t1", returnNonce: "Q2"))
        #expect(requests.last?.url?.path() == "/api/v1/me/phone-link")
        #expect(requests.last?.httpMethod == "POST")
        
        stub(200, #"{"url":"https://evil.test/phone/link?ticket=t1","return_nonce":"Q2"}"#)
        guard case .failure(.validation) = await service.createPhoneLink() else {
            Issue.record("A page of another host should be refused")
            return
        }
    }
    
    @Test(arguments: [(200, #"{"result":"linked"}"#, PhoneLinkAnswer.linked), (200, #"{"result":"taken"}"#, .taken),
                      (200, #"{"result":"queued","later":1}"#, .unknown), (200, "{}", .unknown),
                      (403, problem("phone-link-other-account"), .otherAccount), (403, problem("phone-not-for-this-account"), .unavailable),
                      (410, problem("phone-link-expired"), .expired), (429, problem("too-many-requests"), .tooManyTries),
                      (422, problem("invalid-request-body"), .refused(status: 422)), (404, "", .refused(status: 404)),
                      (500, problem("internal"), .notNow(retryAfter: .seconds(7))), (502, "<html>", .notNow(retryAfter: .seconds(7))),
                      (503, problem("service-unavailable"), .notNow(retryAfter: .seconds(7))), (503, problem("phone-link-unavailable"), .unavailable)])
    func eachAnswerIsReadForWhatItIs(status: Int, body: String, answer: PhoneLinkAnswer) async throws {
        stub(status, body, retryAfter: "7")
        #expect(try await service.completePhone(code: #require(PhoneLinkCode(code))) == answer)
        #expect(requests.count == 1)
        #expect(requests.last?.url?.path() == "/api/v1/me/phone/complete")
        #expect(requests.last?.httpMethod == "POST")
        #expect(PhoneLinkURLProtocol.bodies.withLock { $0[testID] } == [#"{"code":"\#(code)"}"#])
    }
    
    @Test
    func aRefusedTokenIsRefusedOnceMoreAndThenSaidSo() async throws {
        stub(401, Self.problem("unauthorized"))
        #expect(try await service.completePhone(code: #require(PhoneLinkCode(code))) == .unauthorized)
        #expect(requests.count == 2)
    }
    
    /// The client's own error quotes the request it was for.
    @Test
    func noAnswerIsSaidWithoutTheCodeInTheLog() async throws {
        let phoneCode = try #require(PhoneLinkCode(code))
        let log = try await LogCapture.text {
            #expect(await service.completePhone(code: phoneCode) == .noAnswer)
        }
        #expect(log.contains("Confirming a phone number"))
        #expect(!log.contains(code))
    }
    
    // MARK: - Helpers
    
    private nonisolated static func problem(_ type: String) -> String {
        #"{"type":"/errors/\#(type)","title":"x","status":400,"detail":"x"}"#
    }
    
    private var requests: [URLRequest] {
        PhoneLinkURLProtocol.requests.withLock { $0[testID] ?? [] }
    }
    
    private func stub(_ status: Int, _ body: String, retryAfter: String? = nil) {
        PhoneLinkURLProtocol.stubs.withLock { $0[testID] = .init(status: status, body: Data(body.utf8), retryAfter: retryAfter) }
    }
}

/// Answers each test from its own stub, told apart by a header every request of that test's session carries. No stub: no network.
private nonisolated class PhoneLinkURLProtocol: URLProtocol {
    struct Stub {
        let status: Int
        let body: Data
        let retryAfter: String?
    }
    
    static let testIDHeader = "X-Test-ID"
    static let stubs = Mutex<[String: Stub]>([:])
    static let requests = Mutex<[String: [URLRequest]]>([:])
    static let bodies = Mutex<[String: [String]]>([:])
    
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }
    
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }
    
    override func startLoading() {
        let testID = request.value(forHTTPHeaderField: Self.testIDHeader) ?? ""
        Self.requests.withLock { $0[testID, default: []].append(request) }
        if let body = Self.body(of: request) {
            Self.bodies.withLock { $0[testID, default: []].append(body.filter { !$0.isWhitespace }) }
        }
        guard let url = request.url, let stub = Self.stubs.withLock({ $0[testID] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var headers = ["Content-Type": stub.status == 200 ? "application/json" : "application/problem+json"]
        headers["Retry-After"] = stub.retryAfter
        guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    
    override func stopLoading() { }
    
    private static func body(of request: URLRequest) -> String? {
        if let body = request.httpBody { return String(decoding: body, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: data, as: UTF8.self)
    }
}
