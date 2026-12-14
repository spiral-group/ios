//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.3, operator 2026-11-20): `GET /me/sign-in-methods` and `POST /me/apple-link` against a stubbed
// transport — a full answer, a missing field (unknown), an extra field (ignored), and an older server without the route.
//

import AgentPlatformClient
import Foundation
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct SignInMethodsWireTests {
    private let testID = UUID().uuidString
    private let service: AgentPlatformService

    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignInMethodsURLProtocol.self]
        configuration.httpAdditionalHeaders = [SignInMethodsURLProtocol.testIDHeader: testID]
        let client = try AgentPlatformClient(serverURL: "https://platform.test",
                                             authProvider: StaticAuthTokenProvider(token: "mat_test"),
                                             urlSession: URLSession(configuration: configuration))
        service = AgentPlatformService(client: client, identityHost: "id.platform.test")
    }

    @Test
    func aFullAnswerDecodes() async throws {
        stub(status: 200, body: #"{"phrase":false,"apple":true,"apple_available":true,"google":false,"google_available":false}"#)

        let methods = try await service.fetchSignInMethods().get()

        #expect(methods == SignInMethods(phrase: false, apple: true, appleAvailable: true, google: false, googleAvailable: false))
        #expect(methods.addsFirstPhrase)
        #expect(methods.appleRow == .linked)
        #expect(lastRequest?.url?.path() == "/api/v1/me/sign-in-methods")
        #expect(lastRequest?.httpMethod == "GET")
    }

    /// The fields are required: an answer without one is a failure, which the screen reads as
    /// unknown (or keeps its cached answer), never as a «no».
    @Test
    func aMissingFieldIsAFailure() async {
        stub(status: 200, body: #"{"apple":false}"#)

        guard case .failure = await service.fetchSignInMethods() else {
            Issue.record("An answer without phrase should not decode")
            return
        }
    }
    
    /// identity-login could not be asked: a failure, not «no phrase».
    @Test
    func anUnreachableIdentityServiceIsAFailure() async {
        stub(status: 503, body: #"{"type":"/errors/unavailable","title":"x","status":503,"detail":"x"}"#)

        guard case .failure(.serverError(status: 503)) = await service.fetchSignInMethods() else {
            Issue.record("A 503 should be a server error")
            return
        }
    }

    /// Forward tolerance (decision 96): a field this build does not know is ignored.
    @Test
    func anExtraFieldIsIgnored() async throws {
        stub(status: 200, body: #"{"phrase":true,"apple":false,"apple_available":true,"google":false,"google_available":false,"passkeys":2,"a_future_method":{"linked":true}}"#)

        let methods = try await service.fetchSignInMethods().get()

        #expect(methods == SignInMethods(phrase: true, apple: false, appleAvailable: true, google: false, googleAvailable: false))
        #expect(methods.appleRow == .add)
    }

    /// An older server answers 404: a failure, which the screen reads as unknown.
    @Test
    func anOlderServerIsAFailure() async {
        stub(status: 404, body: #"{"type":"/errors/not-found","title":"x","status":404,"detail":"x"}"#)

        guard case .failure(.notFound) = await service.fetchSignInMethods() else {
            Issue.record("A 404 should be not found")
            return
        }
    }

    /// Only an `https` page on the identity host opens; anything else is a failure before any web session.
    @Test(arguments: ["https://evil.test/link/apple?ticket=t1",
                      "http://id.platform.test/link/apple?ticket=t1",
                      "spiral://apple-linked?result=linked",
                      "javascript:alert(1)",
                      "not a url"])
    func anAppleLinkOffTheIdentityHostIsRefused(url: String) async {
        stub(status: 200, body: #"{"url":"\#(url)","return_nonce":"2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"}"#)

        guard case .failure(.validation) = await service.createAppleLink() else {
            Issue.record("\(url) should be refused")
            return
        }
    }
    
    /// New phrase's page gets the same check.
    @Test
    func aPhraseResetLinkIsCheckedToo() async throws {
        stub(status: 200, body: #"{"url":"spiral://phrase-changed?result=changed","expires_at":"2026-11-20T12:00:00Z","return_nonce":"2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"}"#)
        guard case .failure(.validation) = await service.createPhraseReset() else {
            Issue.record("A non-https phrase-reset link should be refused")
            return
        }
        
        stub(status: 200, body: #"{"url":"https://id.platform.test/rotate?ticket=t2","expires_at":"2026-11-20T12:00:00Z","return_nonce":"2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"}"#)
        let link = try await service.createPhraseReset().get()
        #expect(link.url.host() == "id.platform.test")
        #expect(link.returnNonce == "2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80")
        #expect(lastRequest?.url?.path() == "/api/v1/me/phrase-reset")
    }
    
    /// Without a known identity host (a platform URL of no known environment), `https` with a host is enough.
    @Test
    func anUnknownIdentityHostStillNeedsHttps() throws {
        #expect(try AgentPlatformService.identityPageURL("https://id.example.org/x", identityHost: nil).get().host() == "id.example.org")
        guard case .failure = AgentPlatformService.identityPageURL("https:///x", identityHost: nil),
              case .failure = AgentPlatformService.identityPageURL("ftp://id.example.org/x", identityHost: nil) else {
            Issue.record("A link without https and a host should be refused")
            return
        }
        #expect(try AgentPlatformService.identityPageURL("https://ID.Platform.test/x", identityHost: "id.platform.test").get().host() == "ID.Platform.test")
    }
    
    @Test
    func theAppleLinkIsTheIdentityPage() async throws {
        stub(status: 200, body: #"{"url":"https://id.platform.test/link/apple?ticket=t1","return_nonce":"2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"}"#)

        let link = try await service.createAppleLink().get()

        #expect(link.url.absoluteString == "https://id.platform.test/link/apple?ticket=t1")
        #expect(link.returnNonce == "2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80")
        #expect(lastRequest?.url?.path() == "/api/v1/me/apple-link")
        #expect(lastRequest?.httpMethod == "POST")
    }

    // AGENT-PLATFORM (1.0.4, lane AR): the flow keeps `return_nonce` to know its own return, so a link without one
    // (or with an empty one, which an empty `&nonce=` would match) never opens.
    @Test(arguments: [#"{"url":"https://id.platform.test/link/apple?ticket=t1"}"#,
                      #"{"url":"https://id.platform.test/link/apple?ticket=t1","return_nonce":""}"#,
                      #"{"url":"https://id.platform.test/link/apple?ticket=t1","return_nonce":null}"#])
    func anAppleLinkWithoutAReturnNonceIsAFailure(body: String) async {
        stub(status: 200, body: body)

        guard case .failure = await service.createAppleLink() else {
            Issue.record("A link without a return nonce should not open")
            return
        }
    }
    
    @Test(arguments: [#"{"url":"https://id.platform.test/rotate?ticket=t2","expires_at":"2026-11-20T12:00:00Z"}"#,
                      #"{"url":"https://id.platform.test/rotate?ticket=t2","expires_at":"2026-11-20T12:00:00Z","return_nonce":""}"#,
                      #"{"url":"https://id.platform.test/rotate?ticket=t2","expires_at":"2026-11-20T12:00:00Z","return_nonce":null}"#])
    func aPhraseResetWithoutAReturnNonceIsAFailure(body: String) async {
        stub(status: 200, body: body)

        guard case .failure = await service.createPhraseReset() else {
            Issue.record("A link without a return nonce should not open")
            return
        }
    }

    // MARK: - Sign in with Google (1.0.4, G7)

    @Test("Google's two fields decode: linked, and offered by the server")
    func googleDecodes() async throws {
        stub(status: 200, body: #"{"phrase":true,"apple":false,"apple_available":true,"google":true,"google_available":true}"#)

        let methods = try await service.fetchSignInMethods().get()

        #expect(methods == SignInMethods(phrase: true, apple: false, appleAvailable: true, google: true, googleAvailable: true))
        #expect(methods.googleRow == .linked)
        #expect(methods.appleRow == .add)
    }

    /// The Google fields are required: a server without them is a failure (unknown), never «Google: no».
    @Test("An answer without Google's keys is a failure, not «no Google»")
    func anAnswerWithoutGoogleIsAFailure() async {
        stub(status: 200, body: #"{"phrase":true,"apple":false,"apple_available":true}"#)

        guard case .failure = await service.fetchSignInMethods() else {
            Issue.record("An answer without google should not decode")
            return
        }
    }

    @Test("The Google link is the identity page, with its return nonce")
    func theGoogleLinkIsTheIdentityPage() async throws {
        stub(status: 200, body: #"{"url":"https://id.platform.test/link/google?ticket=t1","return_nonce":"2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"}"#)

        let link = try await service.createGoogleLink().get()

        #expect(link.url.absoluteString == "https://id.platform.test/link/google?ticket=t1")
        #expect(link.returnNonce == "2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80")
        #expect(lastRequest?.url?.path() == "/api/v1/me/google-link")
        #expect(lastRequest?.httpMethod == "POST")
    }

    @Test("A Google link off the identity host, or without a return nonce, never opens",
          arguments: [#"{"url":"https://evil.test/link/google?ticket=t1","return_nonce":"2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"}"#,
                      #"{"url":"http://id.platform.test/link/google?ticket=t1","return_nonce":"2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"}"#,
                      #"{"url":"https://id.platform.test/link/google?ticket=t1"}"#,
                      #"{"url":"https://id.platform.test/link/google?ticket=t1","return_nonce":""}"#])
    func aBadGoogleLinkIsAFailure(body: String) async {
        stub(status: 200, body: body)

        guard case .failure = await service.createGoogleLink() else {
            Issue.record("\(body) should not open")
            return
        }
    }

    @Test("A server without Google answers 404: a failure, never a link")
    func aServerWithoutGoogleIsAFailure() async {
        stub(status: 404, body: #"{"type":"/errors/not-found","title":"x","status":404,"detail":"x"}"#)

        guard case .failure(.notFound) = await service.createGoogleLink() else {
            Issue.record("A 404 should be not found")
            return
        }
    }

    @Test("The answer 1.0.3 cached, without Google's keys, still reads: Google unknown, the rest as cached")
    func aCacheWithoutGoogleDecodes() throws {
        let cached = Data(#"{"phrase":true,"apple":false,"appleAvailable":true}"#.utf8)

        let methods = try JSONDecoder().decode(SignInMethods.self, from: cached)

        #expect(methods == SignInMethods(phrase: true, apple: false, appleAvailable: true, google: nil, googleAvailable: false))
        #expect(methods.appleRow == .add)
        #expect(methods.googleRow == nil)
        let roundTrip = SignInMethods(phrase: true, apple: false, appleAvailable: true, google: true, googleAvailable: true)
        #expect(try JSONDecoder().decode(SignInMethods.self, from: JSONEncoder().encode(roundTrip)) == roundTrip)
    }

    // MARK: - Helpers

    private var lastRequest: URLRequest? {
        SignInMethodsURLProtocol.requests.withLock { $0[testID]?.last }
    }

    private func stub(status: Int, body: String) {
        SignInMethodsURLProtocol.stubs.withLock { $0[testID] = .init(status: status, body: Data(body.utf8)) }
    }
}

/// Answers each test from its own stub, told apart by a header every request of that test's session carries.
private nonisolated class SignInMethodsURLProtocol: URLProtocol {
    struct Stub {
        let status: Int
        let body: Data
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
        let stub = Self.stubs.withLock { $0[testID] } ?? Stub(status: 500, body: Data())

        let contentType = stub.status == 200 ? "application/json" : "application/problem+json"
        guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }
}
