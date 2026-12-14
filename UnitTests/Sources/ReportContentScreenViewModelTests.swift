//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import Spiral
import Testing

@MainActor
struct ReportContentScreenViewModelTests {
    let eventID = "test-id"
    let senderID = "@meany:server.com"
    let reportReason = "I don't like it."
    
    @Test
    func reportContent() async throws {
        // Given the report content view for some content.
        let roomProxy = JoinedRoomProxyMock(.init(name: "test"))
        roomProxy.reportContentReasonReturnValue = .success(())
        let clientProxy = ClientProxyMock(.init())
        let viewModel = ReportContentScreenViewModel(eventID: eventID,
                                                     senderID: senderID,
                                                     roomProxy: roomProxy,
                                                     clientProxy: clientProxy)
        
        // When reporting the content without ignoring the user.
        viewModel.state.bindings.reasonText = reportReason
        viewModel.state.bindings.ignoreUser = false
        viewModel.context.send(viewAction: .submit)
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            action == .submitFinished
        }
        
        try await deferred.fulfill()
        
        // Then the content should be reported, but the user should not be included.
        #expect(roomProxy.reportContentReasonCallsCount == 1, "The content should always be reported.")
        #expect(roomProxy.reportContentReasonReceivedArguments?.eventID == eventID, "The event ID should match the content being reported.")
        #expect(roomProxy.reportContentReasonReceivedArguments?.reason == reportReason, "The reason should match the user input.")
        #expect(clientProxy.ignoreUserCallsCount == 0, "A call to ignore a user should not have been made.")
        #expect(clientProxy.ignoreUserReceivedUserID == nil, "The sender shouldn't have been ignored.")
    }
    
    @Test
    func reportIgnoringSender() async throws {
        // Given the report content view for some content.
        let roomProxy = JoinedRoomProxyMock(.init(name: "test"))
        roomProxy.reportContentReasonReturnValue = .success(())
        let clientProxy = ClientProxyMock(.init())
        let viewModel = ReportContentScreenViewModel(eventID: eventID,
                                                     senderID: senderID,
                                                     roomProxy: roomProxy,
                                                     clientProxy: clientProxy)
        
        // When reporting the content and also ignoring the user.
        viewModel.state.bindings.reasonText = reportReason
        viewModel.state.bindings.ignoreUser = true
        
        viewModel.context.send(viewAction: .submit)
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            action == .submitFinished
        }
        
        try await deferred.fulfill()
        
        // Then the content should be reported, and the user should be ignored.
        #expect(roomProxy.reportContentReasonCallsCount == 1, "The content should always be reported.")
        #expect(roomProxy.reportContentReasonReceivedArguments?.eventID == eventID, "The event ID should match the content being reported.")
        #expect(roomProxy.reportContentReasonReceivedArguments?.reason == reportReason, "The reason should match the user input.")
        #expect(clientProxy.ignoreUserCallsCount == 1, "A call should have been made to ignore the sender.")
        #expect(clientProxy.ignoreUserReceivedUserID == senderID, "The ignored user ID should match the sender.")
    }
    
    // MARK: - Block (1.0.4, AD63)
    
    /// A person can always be blocked from a report.
    @Test
    func aPersonsReportOffersBlock() async {
        let store = await AgentProfileMock.readStore(.answers)
        let viewModel = makeViewModel(senderID: senderID, agentsStore: store)
        #expect(viewModel.context.viewState.offersBlock)
    }
    
    /// Without the agent platform nobody has agents: an agent's ID is blocked like anyone's.
    @Test
    func anAgentsReportOffersBlockWithoutTheAgentPlatform() {
        let viewModel = makeViewModel(senderID: AgentProfileMock.othersAgentID, agentsStore: nil)
        #expect(viewModel.context.viewState.offersBlock)
    }
    
    @Test
    func someoneElsesAgentsReportOffersBlockAndBlocks() async throws {
        let store = await AgentProfileMock.readStore(.answers)
        let (viewModel, roomProxy, clientProxy) = makeFixture(senderID: AgentProfileMock.othersAgentID, agentsStore: store)
        #expect(viewModel.context.viewState.offersBlock)
        
        try await submit(viewModel, ignoringSender: true)
        #expect(roomProxy.reportContentReasonCallsCount == 1)
        #expect(clientProxy.ignoreUserReceivedUserID == AgentProfileMock.othersAgentID)
    }
    
    /// Blocking reaches the person's own agents: their own assistant's message can be reported, never blocked.
    @Test
    func theOwnAgentsReportOffersNoBlockAndNeverBlocks() async throws {
        let store = await AgentProfileMock.readStore(.answers)
        let (viewModel, roomProxy, clientProxy) = makeFixture(senderID: AgentProfileMock.assistant.matrixUserID, agentsStore: store)
        #expect(!viewModel.context.viewState.offersBlock)
        
        try await submit(viewModel, ignoringSender: true)
        #expect(roomProxy.reportContentReasonCallsCount == 1, "The content is still reported.")
        #expect(clientProxy.ignoreUserCallsCount == 0, "The person's own agent is never blocked.")
    }
    
    /// A failed read can't say the agent isn't the person's own: no Block, even if the binding was set.
    @Test
    func anAgentWhoseOwnerCantBeReadOffersNoBlockAndNeverBlocks() async throws {
        let store = await AgentProfileMock.readStore(.fails)
        let (viewModel, roomProxy, clientProxy) = makeFixture(senderID: AgentProfileMock.othersAgentID, agentsStore: store)
        #expect(!viewModel.context.viewState.offersBlock)
        
        try await submit(viewModel, ignoringSender: true)
        #expect(roomProxy.reportContentReasonCallsCount == 1, "The content is still reported.")
        #expect(clientProxy.ignoreUserCallsCount == 0)
    }
    
    // MARK: - Helpers
    
    private func makeViewModel(senderID: String, agentsStore: AgentsStore?) -> ReportContentScreenViewModel {
        makeFixture(senderID: senderID, agentsStore: agentsStore).viewModel
    }
    
    private func makeFixture(senderID: String, agentsStore: AgentsStore?) -> (viewModel: ReportContentScreenViewModel,
                                                                              roomProxy: JoinedRoomProxyMock,
                                                                              clientProxy: ClientProxyMock) {
        let roomProxy = JoinedRoomProxyMock(.init(name: "test"))
        roomProxy.reportContentReasonReturnValue = .success(())
        let clientProxy = ClientProxyMock(.init())
        clientProxy.ignoreUserReturnValue = .success(())
        let viewModel = ReportContentScreenViewModel(eventID: eventID,
                                                     senderID: senderID,
                                                     roomProxy: roomProxy,
                                                     clientProxy: clientProxy,
                                                     agentsStore: agentsStore)
        return (viewModel, roomProxy, clientProxy)
    }
    
    private func submit(_ viewModel: ReportContentScreenViewModel, ignoringSender: Bool) async throws {
        viewModel.state.bindings.reasonText = reportReason
        viewModel.state.bindings.ignoreUser = ignoringSender
        let finished = deferFulfillment(viewModel.actions) { $0 == .submitFinished }
        viewModel.context.send(viewAction: .submit)
        try await finished.fulfill()
    }
}
