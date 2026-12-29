//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AgentPlatformClient — public entry point for the iOS host app.
//
// Layers (top to bottom):
//
//   1. `AgentPlatformClient` (this file) — opaque facade that
//      hides the generated `Client` struct + middleware wiring.
//   2. `AuthMiddleware` (this file) — injects
//      `Authorization: Bearer <token>` on every request via the
//      caller-supplied `AuthTokenProviding`.
//   3. Generated `Client` (built by swift-openapi-generator from
//      `openapi.yaml`) — typed REST methods.
//   4. `URLSessionTransport` (swift-openapi-urlsession) — actual
//      network I/O.
//
// Until the generator plugin lands on first `swift build`, the
// `Client` symbol used below is a stub typealias to keep the
// crate compiling; first build flips it to the real generated
// type without any source change here.

import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession

/// Public facade over the swift-openapi-generator-produced
/// REST client.
///
/// Construct once per user session (the auth provider already
/// holds the live MAS token); pass through to view models /
/// services that need typed `/api/v1/*` calls.
public struct AgentPlatformClient: Sendable {
    /// Generated client. Until swift-openapi-generator runs its
    /// build plugin, `Client` is a stub symbol; the operator's
    /// first `swift build` flips it to the real generated type.
    public let underlying: Client
    /// The session every request goes through.
    public let urlSession: URLSession

    private let serverURL: URL
    private let transport: URLSessionTransport
    private let authMiddleware: AuthMiddleware

    /// A GDPR export of every call a long-lived account ever had stays well
    /// below this; a larger body is refused rather than held in memory.
    static let maximumDocumentSize = 256 * 1024 * 1024

    /// Build a client against a backend base URL with a
    /// caller-supplied auth token source.
    ///
    /// - Parameters:
    ///   - serverURL: Backend root, e.g.
    ///                `URL(string: "https://agent-x.pp.ua")!`.
    ///                Generated paths are relative (`/api/v1/...`)
    ///                so the URL is the protocol + host only.
    ///   - authProvider: Resolves the bearer token per request.
    ///                   See `AuthTokenProviding` for guidance.
    ///   - urlSession: Inject a custom `URLSession` for testing
    ///                 (mocked `URLProtocol` subclass). Defaults to
    ///                 `makeUncachedURLSession()`.
    public init(serverURL: URL,
                authProvider: any AuthTokenProviding,
                urlSession: URLSession = makeUncachedURLSession()) throws {
        let transport = URLSessionTransport(configuration: .init(session: urlSession))
        let authMiddleware = AuthMiddleware(provider: authProvider)
        // Override the runtime's default ISO 8601 transcoder.
        // The backend emits `chrono::DateTime<Utc>` timestamps
        // with microsecond precision (`...866997Z`); Foundation's
        // strict ISO 8601 parser used by `ISO8601DateTranscoder`
        // rejects any fractional seconds. `FlexibleISO8601DateTranscoder`
        // accepts plain, millisecond, microsecond, and nanosecond
        // precision on decode. See its docs for the contract.
        let configuration = Configuration(dateTranscoder: FlexibleISO8601DateTranscoder())
        underlying = Client(serverURL: serverURL,
                            configuration: configuration,
                            transport: transport,
                            middlewares: [authMiddleware, RetryAfterMiddleware(), RereadableBodyMiddleware()])
        self.serverURL = serverURL
        self.urlSession = urlSession
        self.transport = transport
        self.authMiddleware = authMiddleware
    }
    
    /// A session that keeps no copy of any response. Every `/api/v1/*` body
    /// carries personal data (a GDPR export is the whole account), and with
    /// `URLSession.shared` it would also land in the app's disk `URLCache`
    /// (`Library/Caches/…/Cache.db`) whenever the server sent no
    /// `Cache-Control`. The shared session's timeouts are kept.
    public static func makeUncachedURLSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = URLSession.shared.configuration.timeoutIntervalForRequest
        configuration.timeoutIntervalForResource = URLSession.shared.configuration.timeoutIntervalForResource
        return URLSession(configuration: configuration)
    }

    /// GETs a JSON document and returns its bytes exactly as the server sent
    /// them, with the same bearer token and transport as every typed call.
    ///
    /// For the GDPR exports (Brief 0078): the person receives the server's own
    /// file, and `GET /voice-sessions/{id}/export` documents its 200 without a
    /// body, so the generated operation drops it.
    ///
    /// - Parameter path: Absolute path under the server URL, e.g. `/api/v1/me/export`.
    public func jsonDocument(at path: String) async throws -> (status: Int, body: Data) {
        var request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: path)
        request.headerFields[.accept] = "application/json"
        let operationID = "json_document"

        let (response, body) = try await authMiddleware.intercept(request, body: nil, baseURL: serverURL, operationID: operationID) { request, body, baseURL in
            try await transport.send(request, body: body, baseURL: baseURL, operationID: operationID)
        }

        let data = if let body {
            try await Data(collecting: body, upTo: Self.maximumDocumentSize)
        } else {
            Data()
        }
        return (response.status.code, data)
    }

    /// Sends one request and returns its answer exactly as the server sent it, for a caller that reads it itself (the
    /// call's Agent Center, whose rules are the Rust SDK's), with the same bearer token, transport and `Retry-After`
    /// record as every typed call.
    ///
    /// - Parameters:
    ///   - path: Absolute path under the server URL, its query included, already percent-encoded.
    ///   - json: The JSON body, if any.
    public func answer(to method: String, at path: String, json: String? = nil) async throws -> RawAnswer {
        guard let method = HTTPRequest.Method(rawValue: method) else { throw URLError(.badURL) }
        var request = HTTPRequest(method: method, scheme: nil, authority: nil, path: path)
        request.headerFields[.accept] = "application/json, application/problem+json"
        if json != nil {
            request.headerFields[.contentType] = "application/json; charset=utf-8"
        }
        let operationID = "answer"
        let retryAfter = RetryAfterMiddleware()

        let (response, body) = try await authMiddleware.intercept(request, body: json.map { HTTPBody($0) }, baseURL: serverURL, operationID: operationID) { request, body, baseURL in
            try await retryAfter.intercept(request, body: body, baseURL: baseURL, operationID: operationID) { request, body, baseURL in
                try await transport.send(request, body: body, baseURL: baseURL, operationID: operationID)
            }
        }

        let data = if let body {
            try await Data(collecting: body, upTo: RereadableBodyMiddleware.bodyLimit)
        } else {
            Data()
        }
        return RawAnswer(status: response.status.code,
                         body: data,
                         retryAfterSeconds: response.headerFields[.retryAfter].flatMap { UInt64($0.trimmingCharacters(in: .whitespaces)) })
    }

    /// An answer exactly as the server sent it.
    public struct RawAnswer: Sendable {
        public let status: Int
        public let body: Data
        /// Its `Retry-After`; `nil` without one, or when it isn't whole seconds.
        public let retryAfterSeconds: UInt64?
    }
}

/// Inserts `Authorization: Bearer <token>` on every outgoing
/// request. Skipped silently when the provider returns `nil` —
/// the request goes out unauthenticated, and the server will
/// 401 it, which is the caller's cue to drive the OAuth2 re-
/// login flow.
///
/// A `401` to a token is answered once more with a newer token
/// when the provider has one: an access token lives minutes,
/// and the platform can refuse an expired one before the Matrix
/// SDK has refreshed it. A body that can be sent only once is not
/// replayed.
///
/// Implemented as a `ClientMiddleware` (OpenAPIRuntime 1.x) so
/// the bearer-injection point is shared across every typed
/// operation; we never have to remember to add headers in the
/// generated call sites.
public struct AuthMiddleware: ClientMiddleware {
    private let provider: any AuthTokenProviding

    public init(provider: any AuthTokenProviding) {
        self.provider = provider
    }

    public func intercept(_ request: HTTPRequest,
                          body: HTTPBody?,
                          baseURL: URL,
                          operationID: String,
                          next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        var mutableRequest = request
        let token = await provider.currentAccessToken()
        if let token {
            mutableRequest.headerFields[.authorization] = "Bearer \(token)"
        }
        let (response, responseBody) = try await next(mutableRequest, body, baseURL)

        guard response.status == .unauthorized, let token, body?.iterationBehavior != .single,
              let refreshed = await provider.refreshedAccessToken(replacing: token), refreshed != token else {
            return (response, responseBody)
        }
        mutableRequest.headerFields[.authorization] = "Bearer \(refreshed)"
        return try await next(mutableRequest, body, baseURL)
    }
}

/// Drops a `Retry-After` that is not whole seconds before the generated
/// decoder reads it. The spec types it as an integer, so a value such as an
/// HTTP date would fail the whole response; without it the caller falls back
/// to its own wait (Brief 0082: the feed's `503` retry). Inside
/// `RetryAfterRecorder.$current.withValue` it also tells the recorder what
/// the response was.
public struct RetryAfterMiddleware: ClientMiddleware {
    /// The most of a `503` problem body read for its `type`; the platform's are a few hundred bytes.
    static let problemBodyLimit = 16 * 1024

    public init() { }

    public func intercept(_ request: HTTPRequest,
                          body: HTTPBody?,
                          baseURL: URL,
                          operationID: String,
                          next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        var (response, responseBody) = try await next(request, body, baseURL)
        let seconds = response.headerFields[.retryAfter].flatMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }
        if seconds == nil {
            response.headerFields[.retryAfter] = nil
        }
        guard let recorder = RetryAfterRecorder.current else { return (response, responseBody) }
        var problemType: String?
        if response.status == .serviceUnavailable,
           response.headerFields[.contentType]?.lowercased().hasPrefix("application/problem+json") == true,
           let body = responseBody {
            let data = try await Data(collecting: body, upTo: Self.problemBodyLimit)
            responseBody = HTTPBody(data)
            problemType = (try? JSONDecoder().decode(ProblemType.self, from: data))?.type
        }
        recorder.record(seconds, problemType: problemType)
        return (response, responseBody)
    }

    private struct ProblemType: Decodable {
        let type: String?
    }
}

/// Keeps the body of a `/tools` write's answer readable after the generated decoder read it. Rust reads that answer
/// as it came (`spiralToolWriteResult`), also when the client couldn't decode it, such as a `200` whose body isn't the
/// contract's; the transport's body streams once, so the `ClientError`'s `responseBody` would be spent.
public struct RereadableBodyMiddleware: ClientMiddleware {
    /// The operations whose answer goes to Rust as it came.
    static let operationIDs: Set<String> = ["post_tool", "delete_tool"]

    /// The most of such a body kept; a gate answer or a problem is a few hundred bytes.
    static let bodyLimit = 1024 * 1024

    public init() { }

    public func intercept(_ request: HTTPRequest,
                          body: HTTPBody?,
                          baseURL: URL,
                          operationID: String,
                          next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, responseBody) = try await next(request, body, baseURL)
        guard Self.operationIDs.contains(operationID), let responseBody else { return (response, responseBody) }
        return try await (response, HTTPBody(Data(collecting: responseBody, upTo: Self.bodyLimit)))
    }
}

/// What the last response a request made inside `RetryAfterRecorder.$current.withValue` received said, for a caller
/// that retries it: its `Retry-After`, which a response whose spec declares no such header (the `/tools` 503) can't
/// carry, and whether a `503` was the platform's own.
public final class RetryAfterRecorder: @unchecked Sendable {
    @TaskLocal public static var current: RetryAfterRecorder?

    /// The platform's own `503` (`/errors/service-unavailable`): nothing changed, try again shortly.
    public static let serviceUnavailableType = "/errors/service-unavailable"

    private let lock = NSLock()
    private var lastSeconds: UInt64?
    private var lastProblemType: String?

    public init() { }

    /// Whole seconds, `nil` when the last response sent none (or not in seconds).
    public var seconds: UInt64? {
        lock.withLock { lastSeconds }
    }

    /// Whether the last response was the platform's own `503` problem, not a proxy's or another one.
    public var isServiceUnavailableProblem: Bool {
        lock.withLock { lastProblemType == Self.serviceUnavailableType }
    }

    func record(_ seconds: UInt64?, problemType: String?) {
        lock.withLock {
            lastSeconds = seconds
            lastProblemType = problemType
        }
    }
}

// `Client`, `Operations.<id>.{Input, Output}`, and every
// `Components.Schemas.<Name>` symbol referenced by the facade
// are emitted at build time by swift-openapi-generator from
// `Sources/AgentPlatformClient/openapi.yaml`. Run `swift build`
// at the package root to seed the build cache; subsequent
// rebuilds (including Xcode indexing) pick up the generated
// types automatically. Verified clean S146 on Swift 6.3 +
// Xcode 26.4.
