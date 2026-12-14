//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
@testable import Spiral
import Testing

@MainActor
struct AddToolScreenViewModelTests {
    /// Text kinds and call kinds apart; a kind the catalogue doesn't name isn't offered.
    @Test
    func theKindsAreWhatTheCatalogueNames() async throws {
        let viewModel = makeViewModel(.success(catalog(["translate", "custom", "call_summary"])))
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.listState)) {
            $0 == .loaded(text: [.translate, .custom], calls: [.callSummary])
        }
        try await deferred.fulfill()
    }
    
    /// Decision 96.
    @Test
    func aKindNewerThanThisBuildIsLeftOut() async throws {
        let viewModel = makeViewModel(.success(catalog(["teleport", "simplify"])))
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.listState)) {
            $0 == .loaded(text: [.simplify], calls: [])
        }
        try await deferred.fulfill()
    }
    
    /// A failed read is "couldn't check", never "nothing fires here", and Retry reads again.
    @Test
    func aFailedReadSaysSoAndRetryReadsAgain() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .failure(.serverError(status: 500))
        let viewModel = makeViewModel(service: service)
        
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.listState)) { $0 == .failed }
        try await failed.fulfill()
        
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .success(catalog(["simplify"]))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.listState)) { $0 == .loaded(text: [.simplify], calls: []) }
        viewModel.context.send(viewAction: .retry)
        #expect(viewModel.context.viewState.listState == .loading, "Retry shows it has started")
        try await loaded.fulfill()
    }
    
    /// 1.0.4 (dev walk 2026-12-07): while the platform waits for the agent to join, the screen says so, not "loading".
    @Test
    func theScreenSaysTheAgentIsJoiningWhileThePlatformWaits() async throws {
        let service = AgentPlatformServiceMock()
        let joined = AsyncStream.makeStream(of: Void.self)
        service.fetchToolsCatalogAgentIDRoomIDClosure = { [catalog = catalog(["simplify"])] _, _ in
            RoomKindWait.current?.startWaiting()
            for await _ in joined.stream {
                break
            }
            return .success(catalog)
        }
        let viewModel = makeViewModel(service: service)
        
        let joining = deferFulfillment(viewModel.context.observe(\.viewState.listState)) { $0 == .joining }
        try await joining.fulfill()
        
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.listState)) { $0 == .loaded(text: [.simplify], calls: []) }
        joined.continuation.yield()
        try await loaded.fulfill()
    }

    /// 1.0.4: an agent that never joins within the retries' bound ends in the error and its Try again, not in the
    /// joining line for ever.
    @Test
    func anAgentThatNeverJoinsEndsInTheError() async throws {
        let service = AgentPlatformServiceMock()
        let retriesSpent = AsyncStream.makeStream(of: Void.self)
        service.fetchToolsCatalogAgentIDRoomIDClosure = { _, _ in
            RoomKindWait.current?.startWaiting()
            for await _ in retriesSpent.stream {
                break
            }
            return .failure(.serverError(status: 503))
        }
        let viewModel = makeViewModel(service: service)

        let joining = deferFulfillment(viewModel.context.observe(\.viewState.listState)) { $0 == .joining }
        try await joining.fulfill()

        let failed = deferFulfillment(viewModel.context.observe(\.viewState.listState)) { $0 == .failed }
        retriesSpent.continuation.yield()
        try await failed.fulfill()
    }

    /// 1.0.4: the platform's 503 for an agent the room already shows joined (its kind unreadable, or the platform not
    /// caught up) never says the agent is joining: an assistant in the chat for weeks isn't joining it.
    @Test
    func anAgentAlreadyInTheChatIsNeverShownJoining() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchRoomToolsRoomIDReturnValue = .success(RoomToolsView(roomID: "!r:host", agents: [
            RoomToolAgentEntry(agentID: "a", matrixUserID: "@assistant-a:host", displayName: "Aria · assistant",
                               ownerUserID: "@ann:host", isMine: true, tools: [])
        ]))
        let waited = AsyncStream.makeStream(of: Void.self)
        let answer = AsyncStream.makeStream(of: Void.self)
        service.fetchToolsCatalogAgentIDRoomIDClosure = { _, _ in
            RoomKindWait.current?.startWaiting()
            waited.continuation.yield()
            for await _ in answer.stream {
                break
            }
            return .failure(.serverError(status: 503))
        }
        let store = AgentsStore.standalone(service: service)
        let screen = NSObject()
        store.show(.roomTools(roomID: "!r:host"), by: screen)
        let deadline = ContinuousClock.now + .seconds(5)
        while store.value(.roomTools(roomID: "!r:host")) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        store.roomAgentsChanged(roomID: "!r:host", joined: ["@assistant-a:host"])

        let viewModel = AddToolScreenViewModel(roomID: "!r:host", agentID: "a", agentDisplayName: "Aria", store: store)
        for await _ in waited.stream {
            break
        }
        #expect(!store.isWaitingForTheAgentToJoin(.toolsCatalog(agentID: "a", roomID: "!r:host")))
        try await Task.sleep(for: .milliseconds(100))
        #expect(viewModel.context.viewState.listState == .loading, "The room shows the agent joined: no joining line")

        let failed = deferFulfillment(viewModel.context.observe(\.viewState.listState)) { $0 == .failed }
        answer.continuation.yield()
        try await failed.fulfill()
    }

    @Test
    func aKindOpensItsForm() async throws {
        let viewModel = makeViewModel(.success(catalog(["simplify"])))
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .selectKind(.simplify) }
        viewModel.context.send(viewAction: .selectKind(.simplify))
        try await deferred.fulfill()
    }
    
    // MARK: - Helpers
    
    private func catalog(_ kinds: [String]) -> ToolsCatalogView {
        ToolsCatalogView(textTranslationLanguages: [], voiceTranslationLanguages: [], availableToolKinds: kinds)
    }
    
    private func makeViewModel(_ result: Result<ToolsCatalogView, AgentPlatformError>) -> AddToolScreenViewModel {
        let service = AgentPlatformServiceMock()
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = result
        return makeViewModel(service: service)
    }
    
    private func makeViewModel(service: AgentPlatformServiceMock) -> AddToolScreenViewModel {
        AddToolScreenViewModel(roomID: "!r:host", agentID: "a", agentDisplayName: "Aria", store: AgentsStore.standalone(service: service))
    }
}
