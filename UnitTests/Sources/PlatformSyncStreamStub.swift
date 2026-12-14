//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 R1): the platform's sync stream on 127.0.0.1, for the
// suites that follow a store through a real `spiral-platform` sync. The
// session's client restores a made-up session whose homeserver is this stub
// too; every request other than `GET /api/v1/sync` gets a 404. Frames are
// written when the test says: `ready` on every open, then `changes`,
// `limited`, or the end of the stream.
//

import Combine
import Foundation
import MatrixRustSDK
import Network
@testable import Spiral
import Testing

/// One change of the platform's log, as the wire names it (contract § 5).
nonisolated enum TestSyncChange {
    // The feed's.
    case postPublished(postID: String, authorID: String)
    case postState(postID: String, state: FeedPostState)
    case postUpdated(postID: String)
    case counts(postID: String, counts: FeedCounts)
    case commentAdded(postID: String, commentID: String?)
    case commentRemoved(postID: String, commentID: String?)
    case viewerLike(postID: String, liked: Bool)
    case hidden(postID: String)
    case unhidden(postID: String)
    case blocks
    case activity
    case notice
    // The Agents tab's.
    case agentUpdated(agentID: String, spaceID: String?)
    case agentConfig(agentID: String)
    case spaceUpdated(spaceID: String)
    case agentRooms(agentID: String, roomID: String)
    case agentTools(agentID: String, roomID: String)
    case agentActivity(agentID: String?)
    case agentUsage(agentID: String?)
    case agentBlocks(agentID: String)
    case agentOutreach(agentID: String)
    case approvalChanged(approvalID: String)
    case verificationChanged(verificationID: String, agentID: String?)
    case notificationVisitor(messageID: String?)
    case notificationSeen
    case profilePublic(agentID: String)

    private static func wire(_ state: FeedPostState) -> String {
        switch state {
        case .visible: "visible"
        case .held: "held"
        case .hiddenAuthor: "hidden_author"
        case .removed: "removed"
        case .other(let value): value
        }
    }

    var json: [String: Any] {
        func change(_ kind: String, _ fields: [String: Any?] = [:]) -> [String: Any] {
            var object: [String: Any] = ["kind": kind]
            for (key, value) in fields {
                if let value { object[key] = value }
            }
            return object
        }
        return switch self {
        case .postPublished(let post, let author): change("feed.post_published", ["post": post, "author": author])
        case .postState(let post, let state): change("feed.post_state", ["post": post, "state": Self.wire(state)])
        case .postUpdated(let post): change("feed.post_updated", ["post": post])
        case .counts(let post, let counts):
            change("feed.counts", ["post": post, "likes": counts.likes, "comments": counts.comments, "shares": counts.shares])
        case .commentAdded(let post, let comment): change("feed.comment_added", ["post": post, "comment": comment])
        case .commentRemoved(let post, let comment): change("feed.comment_removed", ["post": post, "comment": comment])
        case .viewerLike(let post, let liked): change("feed.viewer_like", ["post": post, "liked": liked])
        case .hidden(let post): change("feed.hidden", ["post": post])
        case .unhidden(let post): change("feed.unhidden", ["post": post])
        case .blocks: change("feed.blocks")
        case .activity: change("feed.activity")
        case .notice: change("feed.notice")
        case .agentUpdated(let agent, let space): change("agent.updated", ["agent": agent, "space": space])
        case .agentConfig(let agent): change("agent.config", ["agent": agent])
        case .spaceUpdated(let space): change("space.updated", ["space": space])
        case .agentRooms(let agent, let room): change("agent.rooms", ["agent": agent, "room": room])
        case .agentTools(let agent, let room): change("agent.tools", ["agent": agent, "room": room])
        case .agentActivity(let agent): change("agent.activity", ["agent": agent])
        case .agentUsage(let agent): change("agent.usage", ["agent": agent])
        case .agentBlocks(let agent): change("agent.blocks", ["agent": agent])
        case .agentOutreach(let agent): change("agent.outreach", ["agent": agent])
        case .approvalChanged(let approval): change("approval.changed", ["approval": approval])
        case .verificationChanged(let verification, let agent): change("verification.changed", ["verification": verification, "agent": agent])
        case .notificationVisitor(let message): change("notification.visitor", ["message": message])
        case .notificationSeen: change("notification.seen")
        case .profilePublic(let agent): change("profile.public", ["agent": agent])
        }
    }
}

nonisolated final class PlatformSyncStreamStub: @unchecked Sendable {
    /// What the stub saw: one entry per request, `GET /api/v1/sync?since=p3` and the like.
    nonisolated struct Request: Equatable {
        let path: String
        let authorization: String?
        let acceptLanguage: String?
        let at: ContinuousClock.Instant
    }

    private(set) var baseURL = ""
    private let listener: NWListener
    private var port: UInt16 = 0
    /// Offline: every new connection is reset (`goOffline`).
    private var isRefusing = false
    /// When the stub accepted each connection, for a slow setup's log.
    private var acceptedAt: [ContinuousClock.Instant] = []
    private let createdAt = ContinuousClock.now
    private let queue = DispatchQueue(label: "PlatformSyncStreamStub")

    // Confined to `queue`.
    private var streams: [NWConnection] = []
    private var requestLog: [Request] = []
    private var positions = 0
    private var endedAt: [ContinuousClock.Instant] = []
    /// The status of the next opens, `200` once they are used up.
    private var refusals: [Int] = []

    /// The session-less clients and syncs made over this stub, kept for its life.
    private var clients: [Client] = []

    init() async throws {
        listener = try NWListener(using: .tcp, on: .any)
        port = try await listen(on: listener)
        baseURL = "http://127.0.0.1:\(port)"
    }

    /// Starts `listener` and returns its port once it listens.
    private func listen(on listener: NWListener) async throws -> UInt16 {
        let ready = AsyncStream<UInt16> { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    continuation.yield(listener.port?.rawValue ?? 0)
                    continuation.finish()
                case .failed, .cancelled:
                    continuation.finish()
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        var port: UInt16 = 0
        for await value in ready {
            port = value
        }
        guard port != 0 else { throw URLError(.cannotConnectToHost) }
        return port
    }

    deinit {
        listener.cancel()
        // No `queue.sync` here: the last reference can be dropped by a receive callback running on `queue` itself
        // (`watchForClose` upgrades its weak self there), and a sync onto the current queue traps. A deinit has the
        // only reference, so reading `streams` directly is safe.
        streams.forEach { $0.cancel() }
    }

    var requests: [Request] {
        queue.sync { requestLog.filter { $0.path.hasPrefix("/api/v1/sync") } }
    }

    var openStreams: Int {
        queue.sync { streams.count }
    }

    /// When the stub ended a stream, in order.
    var streamEnds: [ContinuousClock.Instant] {
        queue.sync { endedAt }
    }

    /// The next opens are answered with these statuses, in order.
    func refuseNextOpens(_ statuses: [Int]) {
        queue.sync { refusals.append(contentsOf: statuses) }
    }

    /// The network goes: the open streams end, and every connection is reset as soon as it is made (a lost
    /// connection, a transport failure). The listener stays bound, so the port stays this stub's (review O-c).
    func goOffline() {
        queue.sync { isRefusing = true }
        endStreams()
    }

    /// Connections are answered again.
    func comeBackOnline() {
        queue.sync { isRefusing = false }
    }

    // MARK: - Sessions

    /// A session's sync over this stub, started in the foreground, once its first stream is open.
    @MainActor
    func platformSync(feedService: FeedServiceProtocol = FeedServiceMock.empty(),
                      agentsService: AgentPlatformServiceProtocol = AgentPlatformServiceMock(),
                      currentUserID: String = "@me:spiral.md",
                      isSessionLive: @escaping () -> Bool = { true },
                      reachability: AnyPublisher<HomeserverReachability, Never>? = nil,
                      appMoves: AnyPublisher<Bool, Never> = Empty().eraseToAnyPublisher(),
                      inBackground: Bool = false,
                      language: String = "en") async throws -> PlatformSync {
        if let feedMock = feedService as? FeedServiceMock {
            // The core reads the bell's badges on `limited` and while the stream waits: a suite that doesn't set them
            // reads an empty bell, not a nil the mock would crash on.
            if feedMock.noticesCursorLimitLanguageReturnValue == nil {
                feedMock.noticesCursorLimitLanguageReturnValue = .success(FeedNoticePage(items: [], nextCursor: nil, unread: 0))
            }
            if feedMock.activityCursorLimitReturnValue == nil {
                feedMock.activityCursorLimitReturnValue = .success(FeedActivityPage(items: [], nextCursor: nil, unread: 0))
            }
        }
        let client = try await makeClient(userID: currentUserID)
        let baseURL = baseURL
        let sync = try #require(PlatformSync(feedService: feedService,
                                             agentsService: agentsService,
                                             currentUserID: currentUserID,
                                             reachability: reachability,
                                             isApplicationInBackground: { inBackground },
                                             isSessionLive: isSessionLive,
                                             appMoves: appMoves) { effects in
                try? client.spiralPlatformSync(config: SpiralPlatformConfig(baseUrl: baseURL, language: language, userAgent: nil),
                                               me: currentUserID,
                                               effects: effects)
            })
        sync.start()
        guard !inBackground else { return sync }
        // Setup, not the behaviour under test: with ~70 suites in parallel a stream has taken over 5 s to go live.
        let began = ContinuousClock.now
        try await syncEventually("the first stream opens", seconds: 15) { self.openStreams > 0 }
        try await syncEventually("the sync is live", seconds: 15) { sync.state == .live }
        let took = ContinuousClock.now - began
        if took > .seconds(2) {
            // Once, so the cause shows next time (review O-d).
            let accepts = queue.sync { acceptedAt.map { $0 - createdAt } }
            MXLog.warning("PlatformSyncStreamStub: the sync took \(took) to go live; state \(sync.state), status \(String(describing: sync.feedStore.syncStatus)), accepts after \(accepts), requests \(requests.count)")
        }
        return sync
    }

    private func makeClient(userID: String) async throws -> Client {
        let client = try await ClientBuilder()
            .homeserverUrl(url: baseURL)
            .inMemoryStore()
            .slidingSyncVersionBuilder(versionBuilder: .none)
            .build()
        try await client.restoreSession(session: Session(accessToken: "stub-access-token",
                                                         refreshToken: nil,
                                                         userId: userID,
                                                         deviceId: "STUBDEVICE",
                                                         homeserverUrl: baseURL,
                                                         oauthData: nil,
                                                         slidingSyncVersion: .none))
        queue.sync { clients.append(client) }
        return client
    }

    // MARK: - Frames

    /// One flush of changes to every open stream, at the next position.
    func send(_ changes: [TestSyncChange]) async throws {
        let position = queue.sync {
            positions += 1
            return "p\(positions)"
        }
        let data = try JSONSerialization.data(withJSONObject: ["position": position, "changes": changes.map(\.json)])
        try await write("id: \(position)\nevent: changes\ndata: \(String(decoding: data, as: UTF8.self))\n\n")
    }

    /// The changes, then what they ask the store for, done: the frame's way to the core and the reads it starts.
    @MainActor
    func apply(_ changes: [TestSyncChange], to store: AgentsStore) async throws {
        try await send(changes)
        try await Task.sleep(for: .milliseconds(250))
        await store.settle()
    }

    /// The changes, then what they ask the store for, done: the frame's way to the core and the reads it starts.
    @MainActor
    func apply(_ changes: [TestSyncChange], to store: FeedStore) async throws {
        try await send(changes)
        try await Task.sleep(for: .milliseconds(250))
        await store.settle()
    }

    /// The server is past its log: everything shown is read again.
    func limited() async throws {
        let position = queue.sync {
            positions += 1
            return "p\(positions)"
        }
        try await write("id: \(position)\nevent: limited\ndata: {\"position\":\"\(position)\"}\n\n")
    }

    /// The server ends every open stream (its 30 minutes, a restart, a drop).
    func endStreams() {
        queue.sync {
            for stream in streams {
                stream.cancel()
                endedAt.append(.now)
            }
            streams = []
        }
    }

    private func write(_ frame: String) async throws {
        let open = queue.sync { streams }
        #expect(!open.isEmpty, "a frame with no stream open")
        for stream in open {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                stream.send(content: Data(frame.utf8), completion: .contentProcessed { _ in continuation.resume() })
            }
        }
    }

    // MARK: - HTTP

    private func accept(_ connection: NWConnection) {
        acceptedAt.append(.now)
        if isRefusing {
            // Reset, not closed: the client sees its connection lost before any answer.
            connection.stateUpdateHandler = { state in
                if case .ready = state {
                    connection.forceCancel()
                }
            }
            connection.start(queue: queue)
            return
        }
        connection.start(queue: queue)
        receiveHead(connection, buffer: Data())
    }

    private func receiveHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                answer(connection, head: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receiveHead(connection, buffer: buffer)
            }
        }
    }

    /// On `queue`.
    private func answer(_ connection: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let authorization = lines.first { $0.lowercased().hasPrefix("authorization:") }
            .map { String($0.dropFirst("authorization:".count)).trimmingCharacters(in: .whitespaces) }
        let acceptLanguage = lines.first { $0.lowercased().hasPrefix("accept-language:") }
            .map { String($0.dropFirst("accept-language:".count)).trimmingCharacters(in: .whitespaces) }
        requestLog.append(Request(path: path, authorization: authorization, acceptLanguage: acceptLanguage, at: .now))

        guard path.hasPrefix("/api/v1/sync") else {
            reply(connection, status: 404, body: "{}")
            return
        }
        if !refusals.isEmpty {
            reply(connection, status: refusals.removeFirst(), body: "{}")
            return
        }
        // Every `ready` says the position held is good (`fresh: false`), the first one too: a fresh one marks every
        // list stale and reads the bell's badges, which the suites built on this stub don't expect.
        positions += 1
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        let ready = "id: p\(positions)\nevent: ready\ndata: {\"position\":\"p\(positions)\",\"fresh\":false}\n\n"
        streams.append(connection)
        connection.send(content: Data((head + ready).utf8), completion: .contentProcessed { _ in })
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .cancelled, .failed:
                streams.removeAll { $0 === connection }
            default:
                break
            }
        }
        watchForClose(connection)
    }

    /// The client closing its stream (`stop()`, a sign-out) ends the connection's reads: it is no longer open.
    private func watchForClose(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak connection] _, _, isComplete, error in
            guard let self, let connection else { return }
            if isComplete || error != nil {
                streams.removeAll { $0 === connection }
                connection.cancel()
            } else {
                watchForClose(connection)
            }
        }
    }

    private func reply(_ connection: NWConnection, status: Int, body: String) {
        let head = "HTTP/1.1 \(status) Stub\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Waits up to `seconds` for `condition`, then fails the test.
@MainActor
func syncEventually(_ what: Comment,
               seconds: Double = 5,
               sourceLocation: SourceLocation = #_sourceLocation,
               _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out: \(what)", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

extension AgentsStore {
    /// Waits until no read runs and none the core asked for is on its way (`hasReadsOnTheirWay`: the core marks a
    /// read when it asks for it, before its effect reaches the store over the sync's task and the main queue). One
    /// quiet round after that lets an effect queued behind the last answer land. Fails the test after 10 s.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var quietRounds = 0
        while quietRounds < 2 {
            guard ContinuousClock.now < deadline else {
                Issue.record("AgentsStore.settle: reads still on their way after 10 s (\(readTasks.count) running)",
                             sourceLocation: sourceLocation)
                return
            }
            if let task = readTasks.values.first {
                quietRounds = 0
                await task.value
                // Let the finished task take itself out before looking again.
                await Task.yield()
            } else if hasReadsOnTheirWay {
                quietRounds = 0
                try? await Task.sleep(for: .milliseconds(5))
            } else {
                quietRounds += 1
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }
}

/// Stores over a live stub stream, for the suites that drove the old stores with changes (`apply`). Each keeps its
/// stub and session wrapper for the run.
@MainActor
private var streamedStores: [ObjectIdentifier: (stub: PlatformSyncStreamStub, sync: PlatformSync)] = [:]

extension AgentsStore {
    /// The session's Agents store, over a stream of a fresh stub.
    static func streamed(service: AgentPlatformServiceProtocol) async throws -> AgentsStore {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync(agentsService: service)
        streamedStores[ObjectIdentifier(sync.agentsStore)] = (stub, sync)
        return sync.agentsStore
    }

    /// The changes over this store's stream (`streamed`), and what they ask for, done.
    func apply(_ changes: [TestSyncChange]) async throws {
        let stub = try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
        try await stub.apply(changes, to: self)
    }

    /// The changes over this store's stream, not waited for: for a change that lands while a read is held.
    func send(_ changes: [TestSyncChange]) async throws {
        let stub = try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
        try await stub.send(changes)
        try await Task.sleep(for: .milliseconds(250))
    }

    /// Past the log (`limited`): everything is read again, what is shown now.
    func markEverythingStale(settling: Bool = true) async throws {
        let stub = try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
        try await stub.limited()
        try await Task.sleep(for: .milliseconds(250))
        if settling {
            await settle()
        }
    }

    /// The stream drops and resumes from its position (`ready {fresh: false}`), and what that reads is done.
    func resumeStream() async throws {
        let stub = try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
        let opens = stub.requests.count
        stub.endStreams()
        try await syncEventually("the resumed stream", seconds: 8) { stub.requests.count > opens && stub.openStreams > 0 }
        try await Task.sleep(for: .milliseconds(250))
        await settle()
    }
}

extension FeedStore {
    /// The session's feed store, over a stream of a fresh stub.
    static func streamed(feedService: FeedServiceProtocol, currentUserID: String = "@me:spiral.md") async throws -> FeedStore {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync(feedService: feedService, currentUserID: currentUserID)
        streamedStores[ObjectIdentifier(sync.feedStore)] = (stub, sync)
        return sync.feedStore
    }

    /// The changes over this store's stream (`streamed`), and what they ask for, done.
    func apply(_ changes: [TestSyncChange]) async throws {
        let stub = try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
        try await stub.apply(changes, to: self)
    }

    /// The stub this store's stream runs over.
    func streamStub() throws -> PlatformSyncStreamStub {
        try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
    }

    /// The changes over this store's stream, not waited for: for a change that lands while a read is on its way.
    func send(_ changes: [TestSyncChange]) async throws {
        let stub = try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
        try await stub.send(changes)
        try await Task.sleep(for: .milliseconds(250))
    }

    /// Past the log: every list is read again, as `limited` asks.
    func markEverythingStale(settling: Bool = true) async throws {
        let stub = try #require(streamedStores[ObjectIdentifier(self)]?.stub, "a store made with `streamed`")
        try await stub.limited()
        try await Task.sleep(for: .milliseconds(250))
        if settling {
            await settle()
        }
    }
}

extension FeedEngagementController {
    /// A controller over a streamed store (`FeedStore.streamed`).
    static func streamed(_ service: FeedServiceProtocol,
                         userIndicatorController: UserIndicatorControllerProtocol = UserIndicatorControllerMock(),
                         currentUserID: String = "@me:spiral.md") async throws -> FeedEngagementController {
        try await FeedEngagementController(store: FeedStore.streamed(feedService: service, currentUserID: currentUserID),
                                           userIndicatorController: userIndicatorController)
    }
}
