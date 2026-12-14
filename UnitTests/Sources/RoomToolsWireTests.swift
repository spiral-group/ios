//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (ADR-0088): room tools against a stubbed transport — the
// room read, what goes on the wire for an edit, and how the backend's typed
// refusals come back from the arm and from attaching an agent that is already
// in the call; and call translation's contract (ADR-0094 A.2, A.3, A.8).
//

import AgentPlatformClient
import Foundation
import MatrixRustSDK
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct RoomToolsWireTests {
    private let testID = UUID().uuidString
    private let service: AgentPlatformService
    private let waits = RoomKindWaits()

    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoomToolsURLProtocol.self]
        configuration.httpAdditionalHeaders = [RoomToolsURLProtocol.testIDHeader: testID]
        let client = try AgentPlatformClient(serverURL: "https://platform.test",
                                             authProvider: StaticAuthTokenProvider(token: "mat_test"),
                                             urlSession: URLSession(configuration: configuration))
        service = AgentPlatformService(client: client,
                                       serviceUnavailableRetryDelay: Self.retryDelay,
                                       roomKindRetryDelays: Self.roomKindRetryDelays) { [waits] in await waits.wait($0) }
    }

    // MARK: - Edit

    @Test
    func anEditSendsTheReplacedToolID() async throws {
        stub(status: 200, contentType: "application/json", body: Self.applied)

        _ = try await service.armTool(agentID: "agent-1",
                                      roomID: "!room:platform.test",
                                      params: .translate(targetLanguage: "fr"),
                                      trigger: .onMessage(senderScope: .anyone),
                                      replacesToolID: "old-1").get()

        let body = try requestBody()
        #expect(body["replaces_tool_id"] as? String == "old-1")
        #expect((body["params"] as? [String: Any])?["kind"] as? String == "translate")
    }

    /// ADR-0094 A.5 as the backend decodes it (implementation note 3): one language, and the scope a bare string.
    @Test
    func thePersonalCallTranslationToolSendsOneLanguageForAnyone() async throws {
        stub(status: 200, contentType: "application/json", body: Self.applied)

        _ = try await service.armTool(agentID: "agent-1",
                                      roomID: "!room:platform.test",
                                      params: .liveTranslate(language: "zh-Hans"),
                                      trigger: .onVoiceCall(speakerScope: .anyone),
                                      replacesToolID: nil).get()

        let body = try requestBody()
        let params = try #require(body["params"] as? [String: Any])
        #expect(NSDictionary(dictionary: params) == NSDictionary(dictionary: ["kind": "live_translate", "language": "zh-Hans"]))
        let trigger = try #require(body["trigger"] as? [String: Any])
        #expect(trigger["kind"] as? String == "on_voice_call")
        #expect(trigger["speaker_scope"] as? String == "anyone")
    }

    @Test
    func aNewToolSendsNoReplacedToolID() async throws {
        stub(status: 200, contentType: "application/json", body: Self.applied)

        _ = try await service.armTool(agentID: "agent-1",
                                      roomID: "!room:platform.test",
                                      params: .simplify,
                                      trigger: .onMessage(senderScope: .anyone),
                                      replacesToolID: nil).get()

        let body = try requestBody()
        #expect(body["replaces_tool_id"] == nil)
    }

    // MARK: - Refusals

    // Rust reads the answer (A3, its vectors); these pin that the app hands it the status and the problem as they came.

    @Test(arguments: [(409, "/errors/tool-cap-reached", SpiralToolWriteError.capReached),
                      (409, "/errors/tool-duplicate", .duplicate),
                      (409, "/errors/tool-replaced-gone", .replacedGone),
                      (409, "/errors/ai-consent-required", .aiConsentRequired),
                      (422, "/errors/tool-does-not-fire-here", .doesNotFireHere),
                      // The prose is free to change; only the `type` names a refusal.
                      (409, "/errors/conflict", .unknown),
                      (422, "/errors/unprocessable", .unknown),
                      (403, "/errors/forbidden", .forbidden),
                      (500, "/errors/internal", .server)])
    func theRefusalIsReadFromItsStatusAndType(status: Int, type: String, error: SpiralToolWriteError) async {
        stub(status: status, contentType: "application/problem+json", body: Self.problem(type: type, status: status, detail: "tool-cap-reached: 5 tools"))

        guard case .failure(let refusal) = await arm() else {
            Issue.record("A \(status) \(type) should be refused")
            return
        }
        #expect(refusal == error)
    }

    /// Decision 168: a call tool on a company agent is refused with the same typed 422; the kind the arm was for says
    /// what it means.
    @Test
    func aCallToolOnAnAgentThatJoinsNoCallsIsReadWithItsKind() async {
        stub(status: 422, contentType: "application/problem+json", body: Self.problem(type: "/errors/tool-does-not-fire-here", status: 422))

        let result = await service.armTool(agentID: "agent-1", roomID: "!room:platform.test", params: .callSummary,
                                           trigger: .onVoiceCall(speakerScope: .anyone), replacesToolID: nil)
        guard case .failure(.agentDoesNotJoinCalls) = result else {
            Issue.record("A 422 tool-does-not-fire-here on a call summary should be .agentDoesNotJoinCalls, got \(result)")
            return
        }
    }

    /// A success's body is read too: one that isn't a gate answer isn't a success.
    @Test
    func anUnreadableSuccessIsUnknown() async {
        stub(status: 200, contentType: "application/json", body: Data(#"{"status":"applied"}"#.utf8))

        guard case .failure(.unknown) = await arm() else {
            Issue.record("A 200 without an action log id should be .unknown")
            return
        }
    }

    /// The catalog says, per kind, whether arming it needs AI consent.
    @Test
    func theCatalogSaysWhichKindsNeedAIConsent() async throws {
        stub(status: 200, contentType: "application/json", body: Self.catalog)

        let catalog = try await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test").get()

        #expect(catalog.aiConsentKinds == ["simplify"])
    }

    /// A stale token is retried once, as for every other platform call.
    @Test
    func anExpiredTokenIsRetriedOnce() async throws {
        stub(status: 401, contentType: "application/problem+json", body: Self.problem(type: "/errors/unauthorized", status: 401))

        guard case .failure(.unknown) = await arm() else {
            Issue.record("A 401 after its retry should be .unknown")
            return
        }
        let requests = try #require(RoomToolsURLProtocol.requests.withLock { $0[testID] })
        #expect(requests.count == 2)
    }

    /// AGENT-PLATFORM (1.0.4): a write the transport never got an answer for is status 0, `.unknown`, sent once.
    @Test
    func aWriteWithNoAnswerIsUnknownAndSentOnce() async {
        stub([.init(status: 0, contentType: "", body: Data(), failure: URLError(.notConnectedToInternet))])

        guard case .failure(.unknown) = await arm() else {
            Issue.record("No answer should be .unknown")
            return
        }
        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 1)
    }

    /// A 202 awaiting the owner's consent is a success: the owner's approval card settles it (vector write-19).
    @Test
    func anArmAwaitingConsentIsASuccess() async throws {
        stub(status: 202, contentType: "application/json", body: Data(#"{"status":"awaiting_consent","action_log_id":"log-1"}"#.utf8))

        _ = try await arm().get()
    }

    /// The room's kind not read yet, then a stale token: each retry runs once, in turn, and the third send lands.
    @Test
    func anArmRetriedForTheRoomsKindThenForAStaleTokenLands() async throws {
        stub([Self.notJoinedYet,
              .init(status: 401, contentType: "application/problem+json", body: Self.problem(type: "/errors/unauthorized", status: 401)),
              .init(status: 200, contentType: "application/json", body: Self.applied)])

        _ = try await arm().get()

        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 3)
        #expect(waits.delays == [Self.roomKindRetryDelays[0]])
    }

    // MARK: - The turn-off's raw answer (review, lane BW)

    /// A stale token is retried once, and the answer after it is what Rust reads.
    @Test
    func aTurnOffAnswerIsTheOneAfterTheTokenRetry() async throws {
        stub([.init(status: 401, contentType: "application/problem+json", body: Self.problem(type: "/errors/unauthorized", status: 401)),
              .init(status: 200, contentType: "application/json", body: Self.applied)])

        let answer = await service.disableToolAnswer(agentID: "agent-1", roomID: "!room:platform.test", toolID: "t1")

        #expect(answer.status == 200)
        #expect(answer.body.contains(#""status":"applied""#))
        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 2)
    }

    /// A 200 whose body the client can't read is still an answer: its status and body go to Rust as they came, never
    /// status 0.
    @Test
    func aTurnOffAnswerTheClientCantReadKeepsItsStatusAndBody() async {
        stub(status: 200, contentType: "application/json", body: Data(#"{"status":"applied"}"#.utf8))

        let answer = await service.disableToolAnswer(agentID: "agent-1", roomID: "!room:platform.test", toolID: "t1")

        #expect(answer.status == 200)
        #expect(answer.body == #"{"status":"applied"}"#)
    }

    /// An answer the contract doesn't name (a proxy's page) keeps its status and body.
    @Test
    func aTurnOffAnswerTheContractDoesntNameKeepsItsBody() async {
        stub(status: 502, contentType: "text/html", body: Data("<html>Bad Gateway</html>".utf8))

        let answer = await service.disableToolAnswer(agentID: "agent-1", roomID: "!room:platform.test", toolID: "t1")

        #expect(answer.status == 502)
        #expect(answer.body == "<html>Bad Gateway</html>")
    }

    /// No answer at all is status 0 with no body.
    @Test
    func aTurnOffWithNoAnswerIsStatusZero() async {
        stub([.init(status: 0, contentType: "", body: Data(), failure: URLError(.notConnectedToInternet))])

        let answer = await service.disableToolAnswer(agentID: "agent-1", roomID: "!room:platform.test", toolID: "t1")

        #expect(answer.status == 0)
        #expect(answer.body.isEmpty)
    }

    /// The turn-off's answer is read the same way.
    @Test
    func aTurnOffRefusalIsRead() async {
        stub(status: 403, contentType: "application/problem+json", body: Self.problem(type: "/errors/forbidden", status: 403))

        guard case .failure(.forbidden) = await service.disableTool(agentID: "agent-1", roomID: "!room:platform.test", toolID: "t1") else {
            Issue.record("A 403 should be .forbidden")
            return
        }
    }

    // MARK: - The room's kind not read yet (backend 980a367f)

    /// Right after the app invites the agent it hasn't joined yet, and the arm answers 503 (`Retry-After: 5`): the
    /// service tries again by itself, so the person sees the form saving, not an error.
    @Test
    func anArmAnsweredWhileTheAgentJoinsIsRetried() async throws {
        stub([Self.notJoinedYet, .init(status: 200, contentType: "application/json", body: Self.applied)])

        _ = try await arm().get()

        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 2)
        #expect(waits.delays == [Self.roomKindRetryDelays[0]])
    }

    /// Bounded: after the last wait the 503 is the answer, and the screen shows its usual error.
    @Test
    func theArmsRetryIsBoundedThenTheError() async {
        stub([Self.notJoinedYet])

        guard case .failure(.server) = await arm() else {
            Issue.record("A 503 after every retry should fail as a server error")
            return
        }
        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 1 + Self.roomKindRetryDelays.count)
    }

    /// The catalog's 503 the same way, while its screen shows the catalog loading.
    @Test
    func aCatalogReadWhileTheAgentJoinsIsRetried() async throws {
        stub([Self.notJoinedYet, Self.notJoinedYet, .init(status: 200, contentType: "application/json", body: Self.catalog)])

        let catalog = try await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test").get()

        #expect(catalog.availableToolKinds == ["simplify"])
        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 3)
    }

    @Test
    func theCatalogsRetryIsBoundedThenTheError() async {
        stub([Self.notJoinedYet])

        guard case .failure(.serverError(status: 503)) = await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test") else {
            Issue.record("A 503 after every retry should fail as a server error")
            return
        }
        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 1 + Self.roomKindRetryDelays.count)
    }

    /// Only the 503 waits: any other failure is the answer at once.
    @Test
    func anotherCatalogFailureIsNotRetried() async {
        stub(status: 500, contentType: "application/problem+json", body: Self.problem(type: "/errors/internal", status: 500))

        guard case .failure(.serverError(status: 500)) = await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test") else {
            Issue.record("A 500 should fail as a server error")
            return
        }
        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 1)
    }

    /// review M1 and L2: with the service's real retry, a catalog 503 is retried by the service alone. The store shows
    /// the error and its Try again and schedules nothing: four requests, not sixteen.
    @Test
    func anExhaustedCatalogReadIsRetriedByTheServiceAlone() async throws {
        stub([Self.notJoinedYet])
        let store = AgentsStore.standalone(service: service)
        let resource = AgentsResource.toolsCatalog(agentID: "agent-1", roomID: "!room:platform.test")
        let screen = NSObject()

        store.show(resource, by: screen)
        try await Self.waitUntil { if case .failed = store.readState(resource, \.toolsCatalog) { true } else { false } }

        #expect(requestCount == 1 + Self.roomKindRetryDelays.count)
        #expect(waits.delays == Self.roomKindRetryDelays)
        // 1.0.4 R1: the core's retries are its own (2 s first); a read the service retried schedules none.
        try await Task.sleep(for: .milliseconds(2600))
        #expect(requestCount == 1 + Self.roomKindRetryDelays.count)
        guard case .failed(.serverError(status: 503)) = store.readState(resource, \.toolsCatalog) else {
            Issue.record("The screen should show the error")
            return
        }
        store.stopShowing(resource, by: screen)
    }

    /// Any other failure keeps the store's own retries, and the service's none.
    @Test
    func anotherCatalogFailureKeepsTheStoresRetries() async throws {
        stub(status: 500, contentType: "application/problem+json", body: Self.problem(type: "/errors/internal", status: 500))
        let store = AgentsStore.standalone(service: service)
        let resource = AgentsResource.toolsCatalog(agentID: "agent-1", roomID: "!room:platform.test")
        let screen = NSObject()

        store.show(resource, by: screen)
        try await Self.waitUntil { if case .failed = store.readState(resource, \.toolsCatalog) { true } else { false } }

        #expect(requestCount == 1)
        #expect(waits.delays.isEmpty)
        // 1.0.4 R1: the core's first retry comes after 2 s.
        try await Self.waitUntil { requestCount == 2 }
        store.stopShowing(resource, by: screen)
    }

    /// review L1: a read cancelled while it waits asks nothing more; the 503 it holds is the answer.
    @Test
    func aCancelledWaitAsksNoMore() async throws {
        stub([Self.notJoinedYet])
        waits.holds = true

        let read = Task { await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test") }
        try await Self.waitUntil { waits.delays.count == 1 } // The 503 is in, and the service is in its wait.
        read.cancel()
        let result = await read.value

        guard case .failure(.serverError(status: 503)) = result else {
            Issue.record("A cancelled retry should return the 503 it holds, got \(result)")
            return
        }
        #expect(requestCount == 1)
    }

    /// 1.0.4 (dev walk 2026-12-07): the agent's join, as the room sees it, ends the catalogue's wait for the 503's
    /// `Retry-After`; the next read goes after the short grace, and the screen said the agent was joining meanwhile.
    /// Here the store doesn't know the agent's Matrix ID, so any agent's join in its room wakes it.
    @Test
    func anAgentsJoinEndsTheCatalogsWait() async throws {
        stub([Self.notJoinedYet(retryAfter: "5"), .init(status: 200, contentType: "application/json", body: Self.catalog)])
        waits.holdsAtLeast = .seconds(1)
        let store = AgentsStore.standalone(service: service)
        let resource = AgentsResource.toolsCatalog(agentID: "agent-1", roomID: "!room:platform.test")
        let screen = NSObject()
        store.roomAgentsChanged(roomID: "!room:platform.test", joined: [])
        store.roomAgentsChanged(roomID: "!room:other.test", joined: [])

        store.show(resource, by: screen)
        try await Self.waitUntil { store.isWaitingForTheAgentToJoin(resource) && waits.delays.count == 1 }
        #expect(requestCount == 1)

        store.roomAgentsChanged(roomID: "!room:other.test", joined: ["@assistant-1:platform.test"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(requestCount == 1, "Another room's join wakes nothing")

        store.roomAgentsChanged(roomID: "!room:platform.test", joined: ["@assistant-1:platform.test"])
        try await Self.waitUntil { if case .loaded = store.readState(resource, \.toolsCatalog) { true } else { false } }

        #expect(requestCount == 2)
        #expect(waits.delays == [.seconds(5), AgentPlatformService.roomKindJoinGrace])
        #expect(!store.isWaitingForTheAgentToJoin(resource))
        store.stopShowing(resource, by: screen)
    }

    /// A join that came while the request was out ends the wait its 503 starts at once; with no join the wait stays.
    @Test
    func aJoinBeforeTheWaitEndsItAtOnce() async {
        #expect(await !Self.ends(RoomKindWait { }), "With no join the wait goes on")

        let joinedDuringTheRequest = RoomKindWait { }
        joinedDuringTheRequest.agentJoined()
        #expect(await Self.ends(joinedDuringTheRequest))

        let alreadyJoined = RoomKindWait(onWaiting: { }, isAgentJoined: { true })
        alreadyJoined.startWaiting()
        #expect(await Self.ends(alreadyJoined), "The room had the agent before the wait began")
        #expect(await !Self.ends(RoomKindWait(onWaiting: { }, isAgentJoined: { false }), startingFirst: true))
    }

    /// A join ends one wait of a read: the platform heard of a join the room saw and still says no, so the waits after it
    /// are the server's own, not quick rounds that spend the retries.
    @Test
    func aJoinEndsOneWaitOfARead() async throws {
        let wait = RoomKindWait { }
        let first = Task { await wait.untilTheAgentJoins() }
        try await Task.sleep(for: .milliseconds(50))
        wait.agentJoined()
        await first.value

        wait.agentJoined()
        #expect(await !Self.ends(wait), "The next wait is the server's own")
    }

    /// review L3: the 503's `Retry-After` sets the wait instead of the service's own, for the catalog and the arm.
    @Test
    func theRetryAfterSetsTheCatalogsWait() async throws {
        stub([Self.notJoinedYet(retryAfter: "1"), .init(status: 200, contentType: "application/json", body: Self.catalog)])

        _ = try await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test").get()

        #expect(requestCount == 2)
        #expect(waits.delays == [.seconds(1)])
    }

    @Test
    func theRetryAfterSetsTheArmsWait() async throws {
        stub([Self.notJoinedYet(retryAfter: "2"), .init(status: 200, contentType: "application/json", body: Self.applied)])

        _ = try await arm().get()

        #expect(requestCount == 2)
        #expect(waits.delays == [.seconds(2)])
    }

    /// A `Retry-After` that isn't whole seconds above zero (an HTTP date, or `0`) leaves the service's own wait.
    @Test(arguments: ["Wed, 21 Oct 2026 07:28:00 GMT", "0"])
    func anotherRetryAfterFallsBack(retryAfter: String) async throws {
        stub([Self.notJoinedYet(retryAfter: retryAfter), .init(status: 200, contentType: "application/json", body: Self.catalog)])

        _ = try await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test").get()

        #expect(waits.delays == [Self.roomKindRetryDelays[0]])
    }

    /// Two reads at once each follow their own 503's `Retry-After`.
    @Test
    func concurrentRetriesKeepTheirOwnRetryAfter() async throws {
        stub(method: "GET", [Self.notJoinedYet(retryAfter: "1"), .init(status: 200, contentType: "application/json", body: Self.catalog)])
        stub(method: "POST", [Self.notJoinedYet(retryAfter: "3"), .init(status: 200, contentType: "application/json", body: Self.applied)])
        let service = service

        let catalog = Task {
            await RoomKindCall.$name.withValue("catalog") {
                await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test").map { _ in () }.mapError { $0 as Error }
            }
        }
        let arm = Task {
            await RoomKindCall.$name.withValue("arm") {
                await self.arm().map { _ in () }.mapError { $0 as Error }
            }
        }
        try await catalog.value.get()
        try await arm.value.get()

        #expect(waits.log.contains { $0.call == "catalog" && $0.delay == .seconds(1) })
        #expect(waits.log.contains { $0.call == "arm" && $0.delay == .seconds(3) })
        #expect(waits.log.count == 2)
    }

    /// `Retry-After` is followed up to 5 s, the contract's value; the service's own wait when there is none or `0`.
    @Test(arguments: [(nil, Duration.seconds(2), Duration.seconds(2)),
                      (1, .seconds(2), .seconds(1)),
                      (0, .seconds(2), .seconds(2)),
                      (30, .seconds(2), .seconds(5))])
    func theRetryAfterIsCapped(retryAfterSeconds: Int?, fallback: Duration, wait: Duration) {
        #expect(AgentPlatformService.roomKindRetryDelay(retryAfterSeconds: retryAfterSeconds, fallback: fallback) == wait)
    }

    /// Only the 503 waits: an arm the platform refused or failed is sent once.
    @Test(arguments: [(500, "/errors/internal"), (409, "/errors/tool-duplicate"), (422, "/errors/tool-does-not-fire-here")])
    func anotherArmFailureIsSentOnce(status: Int, type: String) async {
        stub(status: status, contentType: "application/problem+json", body: Self.problem(type: type, status: status))

        guard case .failure = await arm() else {
            Issue.record("A \(status) should fail")
            return
        }
        #expect(requestCount == 1)
    }

    // MARK: - Call controls

    /// Review: the call controls documented a stale-token retry and ran once.
    @Test
    func aCallControlsReadRetriesOnceOnAStaleToken() async throws {
        stub(status: 401, contentType: "application/problem+json", body: Self.problem(type: "/errors/unauthorized", status: 401))

        guard case .failure = await service.voiceSessionControls(sessionID: "session-1") else {
            Issue.record("A 401 twice should fail")
            return
        }
        let requests = try #require(RoomToolsURLProtocol.requests.withLock { $0[testID] })
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.url?.path() == "/api/v1/voice-sessions/session-1/controls" })
    }

    // MARK: - ADR-0094 A.2: the translation writes

    /// Rows 7–8: the write is the intent alone — `for_language`, or the pocket interpreter — with the revision, in the
    /// catalog's exact codes; no `directions`, `style` or speaker scopes.
    @Test(arguments: [VoiceTranslationParams.forLanguage("zh-Hans"), .pocket("uk", "pt-BR")])
    func anEnablingWriteSendsTheIntentOnly(params: VoiceTranslationParams) async throws {
        let expected: [String: Any] = switch params {
        case .forLanguage(let language): ["kind": "translation", "for_language": language]
        case .pocket(let first, let second): ["kind": "translation", "pocket": [first, second]]
        }
        stub(status: 200, contentType: "application/json", body: Self.setControl)

        _ = try await service.setVoiceTranslation(sessionID: "session-1", params: params, revision: 4).get()

        let body = try requestBody()
        #expect(body["state"] as? String == "enabled")
        #expect(body["revision"] as? Int == 4)
        let sent = try #require(body["params"] as? [String: Any])
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: expected))
        let request = try #require(RoomToolsURLProtocol.requests.withLock { $0[testID]?.last })
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.path() == "/api/v1/voice-sessions/session-1/controls/translation")
    }

    /// The attach carries the same intent under `controls.translation`.
    @Test
    func theAttachCarriesTheIntent() async throws {
        stub(status: 202, contentType: "application/json", body: Self.accepted)

        _ = try await service.attachVoiceAgent(agentID: "agent-1",
                                               roomID: "!room:platform.test",
                                               params: VoiceAttachParams(translation: .forLanguage("uk"), recording: false, summary: false, conversation: false)).get()

        let controls = try #require(try requestBody()["controls"] as? [String: [String: Any]])
        #expect(controls["translation"]?["state"] as? String == "enabled")
        let sent = try #require(controls["translation"]?["params"] as? [String: Any])
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: ["kind": "translation", "for_language": "uk"]))
    }

    // MARK: - Session controls while the agent joins (backend `classify_room`)

    /// Right after the app invites the assistant it hasn't joined yet, and every session-control write answers the
    /// agent-not-joined 503 (`Retry-After: 5`), as `/tools` does. The service tries again by itself, so the toggle keeps
    /// its progress instead of the error.
    @Test(arguments: SessionControlWrite.allCases)
    func aSessionControlWriteWhileTheAgentJoinsIsRetried(_ write: SessionControlWrite) async throws {
        stub([Self.notJoinedYet, .init(status: 200, contentType: "application/json", body: Self.setControl)])

        _ = try await send(write).get()

        let requests = try #require(RoomToolsURLProtocol.requests.withLock { $0[testID] })
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.httpMethod == "PUT" && $0.url?.path() == write.path })
        #expect(waits.delays == [Self.roomKindRetryDelays[0]])
    }

    /// Bounded: after the last wait the 503 is the answer, and the toggle shows its usual error.
    @Test(arguments: SessionControlWrite.allCases)
    func aSessionControlWritesRetryIsBoundedThenTheError(_ write: SessionControlWrite) async {
        stub([Self.notJoinedYet])

        let result = await send(write)

        guard case .failure(.serviceUnavailable(let retryAfter)) = result else {
            Issue.record("A 503 after every retry should fail as service unavailable, got \(result)")
            return
        }
        #expect(retryAfter == Self.retryDelay)
        #expect(requestCount == 1 + Self.roomKindRetryDelays.count)
        #expect(waits.delays == Self.roomKindRetryDelays)
    }

    /// The 503's `Retry-After` sets the wait, up to the contract's 5 s; one that isn't whole seconds above zero leaves
    /// the service's own.
    @Test(arguments: SessionControlWrite.allCases, [("1", Duration.seconds(1)), ("30", .seconds(5)), ("0", nil),
                                                    ("Wed, 21 Oct 2026 07:28:00 GMT", nil)])
    func theRetryAfterSetsASessionControlWritesWait(_ write: SessionControlWrite, retryAfter: (header: String, wait: Duration?)) async throws {
        stub([Self.notJoinedYet(retryAfter: retryAfter.header), .init(status: 200, contentType: "application/json", body: Self.setControl)])

        _ = try await send(write).get()

        #expect(waits.delays == [retryAfter.wait ?? Self.roomKindRetryDelays[0]])
    }

    /// Only the 503 waits: a write the platform refused or failed is sent once.
    @Test(arguments: SessionControlWrite.allCases, [(500, "/errors/internal"), (409, "/errors/conflict"), (410, "/errors/gone"),
                                                    (422, "/errors/validation-failed")])
    func anotherSessionControlFailureIsSentOnce(_ write: SessionControlWrite, failure: (status: Int, type: String)) async {
        stub(status: failure.status, contentType: "application/problem+json", body: Self.problem(type: failure.type, status: failure.status))

        guard case .failure = await send(write) else {
            Issue.record("A \(failure.status) should fail")
            return
        }
        #expect(requestCount == 1)
        #expect(waits.delays.isEmpty)
    }

    /// A write cancelled while it waits sends nothing more; the 503 it holds is the answer.
    @Test(arguments: SessionControlWrite.allCases)
    func aCancelledSessionControlWriteSendsNothingMore(_ write: SessionControlWrite) async throws {
        stub([Self.notJoinedYet])
        waits.holds = true

        let sent = Task { await send(write) }
        try await Self.waitUntil { waits.delays.count == 1 } // The 503 is in, and the service is in its wait.
        sent.cancel()
        let result = await sent.value

        guard case .failure(.serviceUnavailable) = result else {
            Issue.record("A cancelled retry should return the 503 it holds, got \(result)")
            return
        }
        #expect(requestCount == 1)
    }

    // MARK: - An assistant that has left the room (1.0.4, «Four answers from the night's report»)

    /// An enabling write while the session's assistant is no longer in the call's room answers the final
    /// `409 /errors/agent-not-in-room`, without `Retry-After`: it is typed apart from the stale revision's 409, sent once
    /// and never waited on.
    @Test(arguments: [SessionControlWrite.recording, .conversation, .translationOn])
    func anEnablingWriteForAnAssistantThatLeftIsFinal(_ write: SessionControlWrite) async {
        stub(status: 409, contentType: "application/problem+json",
             body: Self.problem(type: "/errors/agent-not-in-room", status: 409, detail: "the agent is no longer in this room"))

        let result = await send(write)

        guard case .failure(.agentNotInRoom) = result else {
            Issue.record("The agent-not-in-room 409 should be typed, got \(result)")
            return
        }
        #expect(requestCount == 1)
        #expect(waits.delays.isEmpty)
    }

    /// The stale revision's 409 is still the conflict to read again, and a 410 still the call that ended.
    @Test(arguments: SessionControlWrite.allCases)
    func theConflictAndTheEndedCallKeepTheirMeaning(_ write: SessionControlWrite) async {
        stub(status: 409, contentType: "application/problem+json", body: Self.problem(type: "/errors/conflict", status: 409))
        guard case .failure(.conflict) = await send(write) else {
            Issue.record("A stale revision should stay a conflict")
            return
        }

        stub(status: 410, contentType: "application/problem+json", body: Self.problem(type: "/errors/gone", status: 410))
        guard case .failure(.gone) = await send(write) else {
            Issue.record("A 410 should stay gone")
            return
        }
        #expect(requestCount == 2)
        #expect(waits.delays.isEmpty)
    }

    /// Over the wire through the agent center: the switch's write goes once, the tap goes back, and the row says the
    /// assistant has left this chat.
    @Test(arguments: [VoiceSessionSwitch.recording, .summary, .conversation])
    func aSwitchForAnAssistantThatLeftGoesBackAndSaysSo(_ control: VoiceSessionSwitch) async {
        stub(status: 409, contentType: "application/problem+json", body: Self.problem(type: "/errors/agent-not-in-room", status: 409))
        let controller = await agentCenter()

        let didSucceed = await controller.setSwitch(sessionID: "session-1", control: control, enabled: true)

        #expect(!didSucceed)
        #expect(requestCount == 1)
        #expect(waits.delays.isEmpty)
        #expect((controller.snapshot.pendingOwnerWrites[Self.agentMxid] ?? []).isEmpty, "the tap goes back")
        #expect(controller.snapshot.lastError == .agentLeft)
        #expect(controller.snapshot.lastErrorScope == .session("session-1", Self.row(of: control)))
    }

    // MARK: - Only the platform's own 503 is retried (review, 2026-11-30)

    /// A 503 without the platform's problem type — a proxy's, or another kind of answer — says nothing about the agent
    /// joining: it is the answer at once, for the tools and for the session controls.
    @Test(arguments: 0..<3)
    func aBare503IsNotRetried(_ kind: Int) async {
        let answer = [RoomToolsURLProtocol.Stub(status: 503, contentType: "text/plain", body: Data("Service Unavailable".utf8)),
                      RoomToolsURLProtocol.Stub(status: 503, contentType: "text/html", body: Data("<html>503</html>".utf8),
                                                headers: ["Retry-After": "5"]),
                      RoomToolsURLProtocol.Stub(status: 503, contentType: "application/problem+json",
                                                body: Self.problem(type: "/errors/feed-unavailable", status: 503))][kind]
        stub([answer])
        guard case .failure = await service.fetchToolsCatalog(agentID: "agent-1", roomID: "!room:platform.test") else {
            Issue.record("A bare 503 should fail the catalog")
            return
        }
        #expect(requestCount == 1)

        stub([answer])
        guard case .failure = await arm() else {
            Issue.record("A bare 503 should fail the arm")
            return
        }
        #expect(requestCount == 2)

        for write in SessionControlWrite.allCases {
            stub([answer])
            guard case .failure = await send(write) else {
                Issue.record("A bare 503 should fail \(write)")
                return
            }
        }
        #expect(requestCount == 2 + SessionControlWrite.allCases.count)
        #expect(waits.delays.isEmpty)
    }

    // MARK: - The agent center over the wire

    /// The service retries a switch's agent-not-joined 503 within its bound, on the wire: the tap shows and no error
    /// does while it retries; after the last try the row shows its usual error.
    @Test(arguments: [VoiceSessionSwitch.recording, .summary, .conversation])
    func aSwitchShowsTheErrorOnlyAfterTheServicesLastTry(_ control: VoiceSessionSwitch) async throws {
        stub([Self.notJoinedYet])
        let controller = await agentCenter()
        waits.holds = true

        let tap = Task { await controller.setSwitch(sessionID: "session-1", control: control, enabled: true) }
        try await Self.waitUntil { waits.delays.count == 1 }
        #expect(controller.snapshot.pendingOwnerWrites[Self.agentMxid]?.map(\.fact) == [Self.fact(control, true)], "the tap shows")
        #expect(controller.snapshot.lastError == nil, "no error while the service retries")

        waits.holds = false
        let didSucceed = await tap.value

        #expect(!didSucceed)
        #expect(requestCount == 1 + Self.roomKindRetryDelays.count)
        #expect(controller.snapshot.lastError == .unavailable("service unavailable"))
        #expect(controller.snapshot.lastErrorScope == .session("session-1", Self.row(of: control)))
    }

    /// The same for translation, turned on and off.
    @Test(arguments: [true, false])
    func aTranslationWriteShowsTheErrorOnlyAfterTheServicesLastTry(_ isTurningOn: Bool) async throws {
        stub([Self.notJoinedYet])
        let controller = await agentCenter(translating: !isTurningOn)
        waits.holds = true

        let tap = Task {
            isTurningOn
                ? await controller.setTranslation(sessionID: "session-1", params: .forLanguage("uk"))
                : await controller.disableTranslation(sessionID: "session-1")
        }
        try await Self.waitUntil { waits.delays.count == 1 }
        #expect(controller.snapshot.lastError == nil, "no error while the service retries")

        waits.holds = false
        let didSucceed = await tap.value

        #expect(!didSucceed)
        #expect(requestCount == 1 + Self.roomKindRetryDelays.count)
        #expect(controller.snapshot.lastError == .unavailable("service unavailable"))
        #expect(controller.snapshot.lastErrorScope == .session("session-1", .translation))
    }

    /// review, 2026-11-30: the latest tap wins. Off, tapped while On waits to retry, cancels it — nothing more of it is
    /// sent — and is the write that goes and the state that shows, with no error.
    @Test(arguments: [VoiceSessionSwitch.recording, .summary, .conversation])
    func aTapDuringTheRetryReplacesTheWriteItInterrupts(_ control: VoiceSessionSwitch) async throws {
        stub([Self.notJoinedYet, .init(status: 200, contentType: "application/json", body: Self.setControl)])
        let controller = await agentCenter()
        waits.holds = true

        let on = Task { await controller.setSwitch(sessionID: "session-1", control: control, enabled: true) }
        try await Self.waitUntil { waits.delays.count == 1 }
        let off = await controller.setSwitch(sessionID: "session-1", control: control, enabled: false)
        waits.holds = false // A write the tap didn't replace goes on to the next answer.

        #expect(off)
        #expect(await on.value == false)
        let states = RoomToolsURLProtocol.bodies.withLock { $0[testID] ?? [] }
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .map { $0["state"] as? String }
        #expect(states == ["enabled", "disabled"], "Off is sent last, and On no more")
        #expect(controller.snapshot.pendingOwnerWrites[Self.agentMxid]?.map(\.fact) == [Self.fact(control, false)], "Off shows")
        #expect(controller.snapshot.lastError == nil)
    }

    /// The same tap twice is one write.
    @Test
    func theSameTapTwiceDuringTheRetryIsOneWrite() async throws {
        stub([Self.notJoinedYet, .init(status: 200, contentType: "application/json", body: Self.setControl)])
        let controller = await agentCenter()
        waits.holds = true

        let first = Task { await controller.setSwitch(sessionID: "session-1", control: .summary, enabled: true) }
        try await Self.waitUntil { waits.delays.count == 1 }
        let second = await controller.setSwitch(sessionID: "session-1", control: .summary, enabled: true)
        waits.holds = false

        #expect(!second)
        #expect(await first.value)
        #expect(requestCount == 2)
    }

    /// review, 2026-11-30: hanging up stops a write still retrying. Nothing more is sent, so no retry outlives the call
    /// to meet a 410, and nothing is reported.
    @Test(arguments: [SessionControlWrite.recording, .translationOn, .translationOff])
    func hangingUpStopsAWriteStillRetrying(_ write: SessionControlWrite) async throws {
        stub([Self.notJoinedYet, .init(status: 200, contentType: "application/json", body: Self.setControl)])
        let controller = await agentCenter(translating: write == .translationOff)
        waits.holds = true

        let tap = Task { () -> Bool in
            switch write {
            case .translationOn: await controller.setTranslation(sessionID: "session-1", params: .forLanguage("uk"))
            case .translationOff: await controller.disableTranslation(sessionID: "session-1")
            default: await controller.setSwitch(sessionID: "session-1", control: .recording, enabled: true)
            }
        }
        try await Self.waitUntil { waits.delays.count == 1 }
        controller.stop()
        waits.holds = false // A retry the hang-up didn't stop goes on to the next answer.
        let didSucceed = await tap.value

        #expect(!didSucceed)
        #expect(requestCount == 1)
        #expect(controller.snapshot.lastError == nil)
    }

    /// The attach's 503 (undeclared in the export) goes back after one request: the agent center retries it, since
    /// the retry may need the assistant re-invited (operator, 2026-11-23).
    @Test
    func theAttachsServiceUnavailableIsLeftToTheCaller() async {
        stub(status: 503, contentType: "application/problem+json", body: Self.problem(type: "/errors/service-unavailable", status: 503),
             headers: ["Retry-After": "5"])

        let result = await service.attachVoiceAgent(agentID: "agent-1",
                                                    roomID: "!room:platform.test",
                                                    params: VoiceAttachParams(translation: .forLanguage("uk"), recording: false, summary: false, conversation: false))

        guard case .failure(.serviceUnavailable(let retryAfter)) = result else {
            Issue.record("A 503 should fail as service unavailable, got \(result)")
            return
        }
        #expect(retryAfter == Self.retryDelay)
        #expect(RoomToolsURLProtocol.requests.withLock { $0[testID]?.count } == 1)
    }

    /// Row 12: the two typed 422s, with their extension members; another 422 stays a plain rejection.
    @Test
    func theTranslationRefusalsAreTyped() async {
        stub(status: 422, contentType: "application/problem+json",
             body: Data(#"{"type":"/errors/translation-paused","title":"x","status":422,"detail":"x","reason":"call_cap","pause_until":null}"#.utf8))
        guard case .failure(.translationPaused(let paused)) = await service.setVoiceTranslation(sessionID: "s", params: .forLanguage("uk"), revision: 1) else {
            Issue.record("A translation-paused 422 should be typed")
            return
        }
        #expect(paused == VoiceTranslationRefusal(reason: .callCap, pauseUntil: nil))

        stub(status: 422, contentType: "application/problem+json",
             body: Data(#"{"type":"/errors/translation-paused","title":"x","status":422,"detail":"x","reason":"translation_paused","pause_until":"2026-11-16T00:00:00Z"}"#.utf8))
        guard case .failure(.translationPaused(let until)) = await service.setVoiceTranslation(sessionID: "s", params: .forLanguage("uk"), revision: 1) else {
            Issue.record("A translation-paused 422 should be typed")
            return
        }
        #expect(until == VoiceTranslationRefusal(reason: .translationPaused, pauseUntil: Date(timeIntervalSince1970: 1_794_787_200)))

        stub(status: 422, contentType: "application/problem+json",
             body: Data(#"{"type":"/errors/translation-intent-unavailable","title":"x","status":422,"detail":"x","room_kind":"owner_dm"}"#.utf8))
        guard case .failure(.intentUnavailable(let roomKind)) = await service.setVoiceTranslation(sessionID: "s", params: .forLanguage("uk"), revision: 1) else {
            Issue.record("A translation-intent-unavailable 422 should be typed")
            return
        }
        #expect(roomKind == "owner_dm")

        stub(status: 422, contentType: "application/problem+json", body: Self.problem(type: "/errors/validation-failed", status: 422, detail: "bad code"))
        guard case .failure(.rejected("bad code")) = await service.setVoiceTranslation(sessionID: "s", params: .forLanguage("uk"), revision: 1) else {
            Issue.record("Any other 422 stays rejected")
            return
        }
    }

    /// A.3: the owner's read — the intent, the lanes it holds (an unknown input left out), standby, the stop reason
    /// (an unknown one is `ended`) and syncing.
    @Test
    func theControlsReadTheEffectiveIntent() async throws {
        let effective = #"{"source":"room_tool","style":"simultaneous","for_language":"uk","pocket":null,"lanes":[{"speaker":"@john:x","input":"voice","language":"uk"},{"speaker":"@me:x","input":"device","language":"uk"}],"standby":false,"stopped_reason":"from_the_future","syncing":true,"paused":false,"pause_until":null,"paused_reason":null,"category":null}"#
        stub(status: 200, contentType: "application/json", body: Data(Self.controlsBody(effective: effective).utf8))

        let controls = try await service.voiceSessionControls(sessionID: "session-1").get()

        #expect(controls.effective == VoiceControlsEffective(source: "room_tool", style: "simultaneous", forLanguage: "uk", pocket: nil,
                                                             lanes: [.init(speaker: "@john:x", language: "uk")],
                                                             isStandby: false, stoppedReason: .ended, isSyncing: true, pause: nil))
    }

    // MARK: - Question 387: the join check (B4) and the ended session's reason (B1)

    @Test(arguments: [("ok", VoiceJoinCheckReason.ok), ("ask_to_join", .askToJoin), ("ai_consent_room", .aiConsentRoom),
                      ("from_the_future", .unknown("from_the_future"))])
    func theJoinCheckReadsItsReason(wire: String, reason: VoiceJoinCheckReason) async {
        stub(status: 200, contentType: "application/json", body: Data(#"{"reason":"\#(wire)"}"#.utf8))

        guard case .success(let read) = await service.voiceJoinCheck(agentID: "agent-1", roomID: "!room:example.org") else {
            Issue.record("The join check should decode")
            return
        }
        #expect(read == reason)
    }

    /// Question 395: Calls paused by their cap. The check names no date; the agent's usage does.
    @Test
    func theJoinCheckReadsACategoryPause() async {
        stub(status: 200, contentType: "application/json", body: Data(#"{"reason":"category_paused"}"#.utf8))

        guard case .success(let read) = await service.voiceJoinCheck(agentID: "agent-1", roomID: "!room:example.org") else {
            Issue.record("The join check should decode")
            return
        }
        #expect(read == .categoryPaused(nil))
    }

    /// Question 395: the controls say when Call translation is paused while the session goes on; `null` is no date.
    @Test(arguments: [(#""paused":true,"pause_until":"2026-11-16T00:00:00Z","paused_reason":"category_paused","category":"call_translation""#,
                       AILimitPause?.some(.until(Date(timeIntervalSince1970: 1_794_787_200)))),
                      (#""paused":true,"pause_until":null,"paused_reason":"category_paused","category":"call_translation""#, .some(.untilChanged)),
                      (#""paused":false,"pause_until":null,"paused_reason":null,"category":null"#, nil)])
    func theControlsSayWhenTranslationIsPaused(fields: String, pause: AILimitPause?) async {
        let body = Self.controlsBody(effective: #"{"source":"off","style":null,"lanes":[],"standby":false,"syncing":false,\#(fields)}"#)
        stub(status: 200, contentType: "application/json", body: Data(body.utf8))

        guard case .success(let controls) = await service.voiceSessionControls(sessionID: "session-1") else {
            Issue.record("The controls should decode")
            return
        }
        #expect(controls.effective.pause == pause)
        #expect(NativeAgentCenterTranslation(controls).pause == pause)
    }

    /// A check the backend could not make is no verdict.
    @Test
    func aJoinCheckThatCouldNotBeMadeIsUnavailable() async {
        stub(status: 503, contentType: "application/problem+json",
             body: Self.problem(type: "/errors/service-unavailable", status: 503, detail: "could not check"))

        guard case .failure(.unavailable) = await service.voiceJoinCheck(agentID: "agent-1", roomID: "!room:example.org") else {
            Issue.record("A 503 is unavailable, not a reason")
            return
        }
    }

    @Test(arguments: [(#""state":"pending_join""#, VoiceSessionProgress.joining),
                      (#""state":"active""#, .active),
                      (#""state":"ended","end_reason":"ai_consent_room""#, .ended(.aiConsentRoom)),
                      (#""state":"ended","end_reason":"notice_failed""#, .ended(.failed)),
                      (#""state":"ended","end_reason":"budget_reached""#, .ended(.budgetReached))])
    func theSessionSaysWhereItIs(fields: String, progress: VoiceSessionProgress) async {
        let body = #"{"id":"0190a3b2-0000-7000-8000-000000000001","agent_id":"0190a3b2-0000-7000-8000-000000000002","agent_mxid":"@a:example.org","room_id":"!r:example.org","voice_mode":"x","leave_policy":"call_end","was_room_member_before":false,"mode_state":{},"created_at":"2026-11-09T10:00:00Z",\#(fields)}"#
        stub(status: 200, contentType: "application/json", body: Data(body.utf8))

        guard case .success(let read) = await service.voiceSessionProgress(sessionID: "s") else {
            Issue.record("The session should decode")
            return
        }
        #expect(read == progress)
    }

    /// Question 395: a category's cap names the category; a newer one reads as other.
    @Test(arguments: [(#""category":"call_translation""#, AgentUsage.Category.callTranslation),
                      (#""category":"calls""#, .calls),
                      (#""category":"voice_cloning""#, .other),
                      (#""category":null"#, .other)])
    func aCategoryPauseNamesItsCategory(field: String, category: AgentUsage.Category) async {
        let body = #"{"id":"0190a3b2-0000-7000-8000-000000000001","agent_id":"0190a3b2-0000-7000-8000-000000000002","agent_mxid":"@a:example.org","room_id":"!r:example.org","voice_mode":"x","leave_policy":"call_end","was_room_member_before":false,"mode_state":{},"created_at":"2026-11-09T10:00:00Z","state":"ended","end_reason":"category_paused",\#(field)}"#
        stub(status: 200, contentType: "application/json", body: Data(body.utf8))

        guard case .success(let read) = await service.voiceSessionProgress(sessionID: "s") else {
            Issue.record("The session should decode")
            return
        }
        #expect(read == .ended(.categoryPaused(category)))
    }

    /// Every 409 of a write is the revision clash, whatever its prose says (ADR-0094 A.2: no translation conflicts).
    @Test
    func aPlainConflictIsARevisionClash() async {
        stub(status: 409, contentType: "application/problem+json",
             body: Self.problem(type: "/errors/conflict", status: 409,
                                detail: "rejected: [booth-conflict agent=agent-2] Bob's Assistant already translates this speaker"))

        guard case .failure(.conflict) = await service.setVoiceSwitch(sessionID: "session-1", control: .conversation, enabled: true, revision: 3) else {
            Issue.record("A plain 409 should be .conflict")
            return
        }
    }

    // MARK: - Attaching an agent that is already in the call

    @Test
    func anActiveSessionIsJoined() async {
        stub(status: 409, contentType: "application/problem+json",
             body: Data(#"{"type":"/errors/voice-session-active","title":"x","status":409,"detail":"x","existing_session_id":"session-7"}"#.utf8))

        guard case .success("session-7") = await attach() else {
            Issue.record("A voice-session-active 409 should join the existing session")
            return
        }
    }

    /// Not a voice agent, or the running session could not be read back: a
    /// retry, never a join of whatever id happens to ride along.
    @Test
    func anyOtherAttachConflictIsARetry() async {
        stub(status: 409, contentType: "application/problem+json",
             body: Data(#"{"type":"/errors/conflict","title":"x","status":409,"detail":"x","existing_session_id":"session-7"}"#.utf8))

        guard case .failure(.conflict) = await attach() else {
            Issue.record("An untyped attach 409 should be .conflict")
            return
        }
    }

    // MARK: - Add agent (decision 180)

    /// WYSIWYG: every toggle of the sheet is on the wire, Conversation included.
    @Test
    func theAttachSendsConversationWithEveryOtherControl() async throws {
        stub(status: 202, contentType: "application/json", body: Self.accepted)

        _ = try await attach(conversation: true).get()

        let controls = try #require(try requestBody()["controls"] as? [String: [String: Any]])
        #expect(controls["conversation"]?["state"] as? String == "enabled")
        #expect(controls["translation"]?["state"] as? String == "disabled")
        #expect(controls["recording"]?["state"] as? String == "disabled")
        #expect(controls["summary"]?["state"] as? String == "enabled")
    }

    /// Off is the call's own rule, so the owner's own chat with the
    /// assistant still talks: `inherit`, never `disabled`.
    @Test
    func conversationOffIsTheCallsOwnRule() async throws {
        stub(status: 202, contentType: "application/json", body: Self.accepted)

        _ = try await attach(conversation: false).get()

        let controls = try #require(try requestBody()["controls"] as? [String: [String: Any]])
        #expect(controls["conversation"]?["state"] as? String == "inherit")
    }

    /// A.8: the catalog for anyone signed in, no agent and no session.
    @Test
    func theVoiceCatalogIsReadWithoutAnAgent() async throws {
        stub(status: 200, contentType: "application/json", body: Data(#"""
        {"languages":[{"code":"uk","display_name":"Ukrainian"},{"code":"zh-Hans","display_name":"Chinese (Simplified)"}]}
        """#.utf8))

        let catalog = try await service.voiceLanguages().get()

        #expect(catalog == [.init(code: "uk", label: "Ukrainian"), .init(code: "zh-Hans", label: "Chinese (Simplified)")])
        let request = try #require(RoomToolsURLProtocol.requests.withLock { $0[testID]?.last })
        #expect(request.url?.path == "/api/v1/voice/languages")
    }

    // MARK: - Room read

    /// The room read as the platform sends it: joined agents only, so no
    /// membership field (room-tools audit finding 12).
    @Test
    func aRoomReadDecodes() async throws {
        stub(status: 200, contentType: "application/json", body: Self.roomRead)

        let room = try await service.fetchRoomTools(roomID: "!room:platform.test").get()

        #expect(room == Self.expectedRoom)
    }

    /// `applies_to_viewer` is a plain string: a value this build doesn't know is `unknown`, and the read still decodes.
    @Test(arguments: [("yes", ToolAppliesToViewer.yes), ("no", .no), ("not_applicable", .notApplicable), ("unknown", .unknown), ("sometimes", .unknown)])
    func aToolSaysWhetherItTouchesTheReader(wire: String, value: ToolAppliesToViewer) async throws {
        let body = #"""
        {"room_id":"!room:platform.test","agents":[
          {"agent_id":"agent-2","matrix_user_id":"@assistant-bob:platform.test","display_name":"Bob's Assistant",
           "owner_user_id":"@bob:platform.test","is_mine":false,
           "tools":[{"id":null,"tool_kind":"summarize","trigger_kind":"on_message","target_language":null,
                     "params":null,"trigger":null,"applies_to_viewer":"\#(wire)"}]}
        ]}
        """#
        stub(status: 200, contentType: "application/json", body: Data(body.utf8))

        let room = try await service.fetchRoomTools(roomID: "!room:platform.test").get()

        #expect(room.agents.first?.tools.first?.appliesToViewer == value)
    }

    /// Question 404: the 409 of a second recording names the assistant that records and its owner, on a switch and on
    /// an add; either may be null, and it is still the covered recording; another 409 stays the plain conflict.
    @Test
    func aCoveredRecordingIsTyped() async {
        let covered = Data(#"{"type":"/errors/recording-covered","title":"Call already recorded","status":409,"detail":"another assistant already records this call","recording_agent":"@assistant-mira:platform.test","recording_owner":"@mira:platform.test"}"#.utf8)
        let expected = VoiceRecordingCover(agentMxid: "@assistant-mira:platform.test", ownerMxid: "@mira:platform.test")

        stub(status: 409, contentType: "application/problem+json", body: covered)
        guard case .failure(.recordingCovered(let cover)) = await service.setVoiceSwitch(sessionID: "s", control: .recording, enabled: true, revision: 1) else {
            Issue.record("A recording-covered 409 on the switch should be typed")
            return
        }
        #expect(cover == expected)

        stub(status: 409, contentType: "application/problem+json", body: covered)
        guard case .failure(.recordingCovered(let attachCover)) = await attach() else {
            Issue.record("A recording-covered 409 on an add should be typed")
            return
        }
        #expect(attachCover == expected)

        stub(status: 409, contentType: "application/problem+json",
             body: Data(#"{"type":"/errors/recording-covered","title":"x","status":409,"detail":"x","recording_agent":null,"recording_owner":null}"#.utf8))
        guard case .failure(.recordingCovered(let anonymous)) = await service.setVoiceSwitch(sessionID: "s", control: .recording, enabled: true, revision: 1) else {
            Issue.record("A recording-covered 409 naming no one should still be typed")
            return
        }
        #expect(anonymous == VoiceRecordingCover(agentMxid: nil, ownerMxid: nil))

        stub(status: 409, contentType: "application/problem+json", body: Self.problem(type: "/errors/conflict", status: 409))
        guard case .failure(.conflict) = await service.setVoiceSwitch(sessionID: "s", control: .recording, enabled: true, revision: 1) else {
            Issue.record("Another 409 should stay the conflict")
            return
        }
    }

    // MARK: - Helpers

    private static let applied = Data(#"{"status":"applied","action_log_id":"log-1"}"#.utf8)

    private static let retryDelay: Duration = .milliseconds(300)
    private static let roomKindRetryDelays: [Duration] = [.milliseconds(50), .milliseconds(50), .milliseconds(50)]

    /// `/tools`' answer while the agent hasn't joined the room (backend `docs/API.md` § "No kind, no arm"), without its
    /// `Retry-After`, so the service's own short waits apply.
    private static let notJoinedYet = notJoinedYet(retryAfter: nil)

    private static func notJoinedYet(retryAfter: String?) -> RoomToolsURLProtocol.Stub {
        RoomToolsURLProtocol.Stub(status: 503,
                                  contentType: "application/problem+json",
                                  body: problem(type: "/errors/service-unavailable", status: 503,
                                                detail: "the agent has not joined this room yet; try again in a moment"),
                                  headers: retryAfter.map { ["Retry-After": $0] } ?? [:])
    }

    private var requestCount: Int {
        RoomToolsURLProtocol.requests.withLock { $0[testID]?.count ?? 0 }
    }

    /// Whether the wait ends within 300 ms; the wait is cancelled if it doesn't.
    private static func ends(_ wait: RoomKindWait, startingFirst: Bool = false) async -> Bool {
        if startingFirst {
            wait.startWaiting()
        }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { await wait.untilTheAgentJoins(); return !Task.isCancelled }
            group.addTask { try? await Task.sleep(for: .milliseconds(300)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Polls `condition` for up to 5 s.
    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition(), "timed out")
    }

    private static let catalog = Data(#"""
    {"agent_id":"agent-1","room_id":"!room:platform.test","params_schema":{},"trigger_schema":{},
     "text_translation_languages":[],"voice_translation_languages":[],"available_tool_kinds":["simplify"],
     "tool_kinds":[{"kind":"simplify","needs_ai_consent":true},{"kind":"a_future_kind","needs_ai_consent":false}]}
    """#.utf8)

    private static func controlsBody(effective: String) -> String {
        #"{"session_id":"session-1","room_id":"!r:example.org","effective":\#(effective),"overrides":[],"call_artifacts":{"recording_enabled":false,"summary_enabled":true,"recording_stopped":false,"recording_segment_count":0,"recording_segments_pending":0,"recording_segments_delivered":0,"recording_segments_failed":0},"conversation":{"active":false,"available":true,"revision":0}}"#
    }

    private static var setControl: Data {
        Data(#"{"status":"applied","action_log_id":"log-1","controls":\#(controlsBody(effective: #"{"source":"override","style":"simultaneous","for_language":"uk","lanes":[],"standby":true,"syncing":false,"paused":false}"#))}"#.utf8)
    }

    /// An own agent with a full Tool and another owner's agent with a safe slice.
    private static let roomRead = Data(#"""
    {"room_id":"!room:platform.test","agents":[
      {"agent_id":"agent-1","matrix_user_id":"@assistant-alice:platform.test","display_name":"Alice's Assistant",
       "owner_user_id":"@alice:platform.test","is_mine":true,
       "tools":[{"id":"tool-1","tool_kind":"translate","trigger_kind":"on_message","target_language":"fr",
                 "params":{"kind":"translate","target_language":"fr"},
                 "trigger":{"kind":"on_message","sender_scope":"anyone"},"applies_to_viewer":"yes"}]},
      {"agent_id":"agent-2","matrix_user_id":"@assistant-bob:platform.test","display_name":"Bob's Assistant",
       "owner_user_id":"@bob:platform.test","is_mine":false,
       "tools":[{"id":null,"tool_kind":"summarize","trigger_kind":"on_message","target_language":null,
                 "params":null,"trigger":null,"applies_to_viewer":"no"}]}
    ]}
    """#.utf8)

    private static let expectedRoom = RoomToolsView(roomID: "!room:platform.test", agents: [
        RoomToolAgentEntry(agentID: "agent-1", matrixUserID: "@assistant-alice:platform.test", displayName: "Alice's Assistant",
                           ownerUserID: "@alice:platform.test", isMine: true,
                           tools: [RoomToolView(toolID: "tool-1", toolKind: "translate", triggerKind: "on_message", targetLanguage: "fr",
                                                params: .translate(targetLanguage: "fr"), trigger: .onMessage(senderScope: .anyone),
                                                safeSliceSalt: "0.0", appliesToViewer: .yes)]),
        RoomToolAgentEntry(agentID: "agent-2", matrixUserID: "@assistant-bob:platform.test", displayName: "Bob's Assistant",
                           ownerUserID: "@bob:platform.test", isMine: false,
                           tools: [RoomToolView(toolID: nil, toolKind: "summarize", triggerKind: "on_message", targetLanguage: nil,
                                                params: nil, trigger: nil, safeSliceSalt: "1.0", appliesToViewer: .no)])
    ])

    private static func problem(type: String, status: Int, detail: String = "x") -> Data {
        Data(#"{"type":"\#(type)","title":"x","status":\#(status),"detail":"\#(detail)"}"#.utf8)
    }

    private static let agentMxid = "@assistant-red:spiral.md"

    /// An agent center whose reads come from a mock and whose writes go over the stubbed wire through the real service.
    private func agentCenter(translating: Bool = false) async -> NativeAgentCenterController {
        let platform = AgentPlatformServiceMock()
        platform.voiceSessionControlContextsRoomIDReturnValue = .success([VoiceSessionControlContext(sessionID: "session-1",
                                                                                                     agentMxid: Self.agentMxid,
                                                                                                     canControl: true,
                                                                                                     state: "active")])
        platform.voiceSessionControlsSessionIDReturnValue = .success(Self.readControls(translating: translating))
        platform.listMyPersonalAgentsReturnValue = .success(.init(agents: [], provisioningStatus: .ready))
        platform.voiceSessionProgressSessionIDReturnValue = .success(.active)
        let service = service
        platform.setVoiceSwitchSessionIDControlEnabledRevisionClosure = { sessionID, control, enabled, revision in
            await service.setVoiceSwitch(sessionID: sessionID, control: control, enabled: enabled, revision: revision)
        }
        platform.setVoiceTranslationSessionIDParamsRevisionClosure = { sessionID, params, revision in
            await service.setVoiceTranslation(sessionID: sessionID, params: params, revision: revision)
        }
        platform.disableVoiceTranslationSessionIDRevisionClosure = { sessionID, revision in
            await service.disableVoiceTranslation(sessionID: sessionID, revision: revision)
        }
        let controller = NativeAgentCenterController(agentPlatformService: platform,
                                                     roomID: "!room:platform.test",
                                                     roomMemberMxids: { [Self.agentMxid] },
                                                     inviteAgent: { _ in true })
        await controller.reload()
        return controller
    }

    /// Everything off but the conversation's availability; translating into Ukrainian when asked.
    private static func readControls(translating: Bool) -> VoiceControlsState {
        VoiceControlsState(sessionID: "session-1",
                           effective: .init(source: translating ? "override" : "off",
                                            style: translating ? "simultaneous" : nil,
                                            forLanguage: translating ? "uk" : nil,
                                            lanes: []),
                           override: translating ? .init(state: "enabled", revision: 3) : nil,
                           artifacts: .init(recording: .init(enabled: false, revision: 1, delivery: nil, deliveryTarget: nil, stopped: false),
                                            summary: .init(enabled: false, revision: 1, delivery: nil, deliveryTarget: nil, stopped: false)),
                           conversation: .init(active: false, available: true, revision: 1))
    }

    private static func row(of control: VoiceSessionSwitch) -> NativeAgentCenterErrorScope.Row {
        switch control {
        case .recording: .recording
        case .summary: .summary
        case .conversation: .mainJob
        }
    }

    private static func fact(_ control: VoiceSessionSwitch, _ enabled: Bool) -> NativeAgentCenterPendingWrite.Fact {
        switch control {
        case .recording: .recording(enabled)
        case .summary: .summary(enabled)
        case .conversation: .conversation(enabled)
        }
    }

    private func send(_ write: SessionControlWrite) async -> Result<VoiceControlsState, VoiceControlsError> {
        switch write {
        case .recording: await service.setVoiceSwitch(sessionID: "session-1", control: .recording, enabled: true, revision: 1)
        case .summary: await service.setVoiceSwitch(sessionID: "session-1", control: .summary, enabled: false, revision: 1)
        case .conversation: await service.setVoiceSwitch(sessionID: "session-1", control: .conversation, enabled: true, revision: 1)
        case .translationOn: await service.setVoiceTranslation(sessionID: "session-1", params: .forLanguage("uk"), revision: 1)
        case .translationOff: await service.disableVoiceTranslation(sessionID: "session-1", revision: 1)
        }
    }

    private func attach(conversation: Bool = false) async -> Result<String, VoiceControlsError> {
        await service.attachVoiceAgent(agentID: "agent-1",
                                       roomID: "!room:platform.test",
                                       params: VoiceAttachParams(translation: nil, recording: false, summary: true, conversation: conversation))
    }

    private static let accepted = Data(#"""
    {"session_id":"session-1","agent_mxid":"@assistant-alice:platform.test","room_id":"!room:platform.test",
     "state":"pending_consent","leave_policy":"call_end","call_in_progress":false}
    """#.utf8)

    private func arm() async -> Result<Void, SpiralToolWriteError> {
        await service.armTool(agentID: "agent-1",
                              roomID: "!room:platform.test",
                              params: .translate(targetLanguage: "fr"),
                              trigger: .onMessage(senderScope: .anyone),
                              replacesToolID: nil)
    }

    private func stub(status: Int, contentType: String, body: Data, headers: [String: String] = [:]) {
        stub([.init(status: status, contentType: contentType, body: body, headers: headers)])
    }

    /// Answers in order; the last answers every request after it.
    private func stub(_ stubs: [RoomToolsURLProtocol.Stub]) {
        RoomToolsURLProtocol.stubs.withLock { $0[testID] = stubs }
    }

    /// The same for the requests of one HTTP method only.
    private func stub(method: String, _ stubs: [RoomToolsURLProtocol.Stub]) {
        RoomToolsURLProtocol.stubs.withLock { $0["\(testID) \(method)"] = stubs }
    }

    private func requestBody() throws -> [String: Any] {
        let data = try #require(RoomToolsURLProtocol.bodies.withLock { $0[testID]?.last })
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

/// Answers each test from its own stub, told apart by a header every request
/// of that test's session carries.
private nonisolated class RoomToolsURLProtocol: URLProtocol {
    struct Stub {
        let status: Int
        let contentType: String
        let body: Data
        var headers: [String: String] = [:]
        /// The transport fails instead of answering.
        var failure: URLError?
    }

    static let testIDHeader = "X-Test-ID"
    static let stubs = Mutex<[String: [Stub]]>([:])
    static let bodies = Mutex<[String: [Data]]>([:])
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
        Self.bodies.withLock { $0[testID, default: []].append(Self.bodyData(of: request)) }
        let methodKey = "\(testID) \(request.httpMethod ?? "GET")"
        let stub = Self.stubs.withLock { stubs -> Stub? in
            let key = stubs[methodKey] == nil ? testID : methodKey
            guard var queue = stubs[key], !queue.isEmpty else { return nil }
            let first = queue.count > 1 ? queue.removeFirst() : queue[0]
            stubs[key] = queue
            return first
        } ?? Stub(status: 500, contentType: "application/problem+json", body: Data())

        if let failure = stub.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let headers = stub.headers.merging(["Content-Type": stub.contentType]) { first, _ in first }
        guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }

    /// URLSession hands a protocol the body as a stream, not as `httpBody`.
    /// The transport writes it while this reads, so read to the end: stopping
    /// at "no bytes yet" lost the body, and closing the stream under the
    /// writer crashed it (`wroteFinalChunk() called in invalid state: closed`).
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

/// Stands in for the service's wait before a retry: it records each wait, and with `holds` stays in it until `holds`
/// is turned off or the task is cancelled.
@MainActor
private final class RoomKindWaits {
    var holds = false
    /// Holds only the waits this long or longer.
    var holdsAtLeast: Duration?
    private(set) var log: [(call: String?, delay: Duration)] = []

    var delays: [Duration] {
        log.map(\.delay)
    }

    func wait(_ delay: Duration) async {
        log.append((RoomKindCall.name, delay))
        while holds || holdsAtLeast.map({ delay >= $0 }) == true, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// The session-control writes the backend's agent-not-joined 503 reaches (`classify_room` before every
/// `PUT …/controls/{control}`).
nonisolated enum SessionControlWrite: String, CaseIterable {
    case recording
    case summary
    case conversation
    case translationOn
    case translationOff

    var path: String {
        switch self {
        case .recording: "/api/v1/voice-sessions/session-1/controls/recording"
        case .summary: "/api/v1/voice-sessions/session-1/controls/summary"
        case .conversation: "/api/v1/voice-sessions/session-1/controls/conversation"
        case .translationOn, .translationOff: "/api/v1/voice-sessions/session-1/controls/translation"
        }
    }
}

/// Which call a wait belongs to, for tests that run several at once.
private nonisolated enum RoomKindCall {
    @TaskLocal static var name: String?
}
