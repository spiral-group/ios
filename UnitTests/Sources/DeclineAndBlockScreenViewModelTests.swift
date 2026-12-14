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
struct DeclineAndBlockScreenViewModelTests {
    var viewModel: DeclineAndBlockScreenViewModelProtocol
    var clientProxy: ClientProxyMock
    
    var context: DeclineAndBlockScreenViewModelType.Context {
        viewModel.context
    }
    
    init() {
        clientProxy = ClientProxyMock(.init())
        viewModel = DeclineAndBlockScreenViewModel(userID: "@alice:matrix.org",
                                                   roomID: "!room:matrix.org",
                                                   clientProxy: clientProxy,
                                                   userIndicatorController: UserIndicatorControllerMock())
    }
    
    @Test
    func initialState() {
        #expect(!context.viewState.isDeclineDisabled)
        #expect(!context.shouldReport)
        #expect(context.shouldBlockUser)
    }
    
    @Test
    mutating func declineDisabled() {
        context.shouldBlockUser = false
        #expect(context.viewState.isDeclineDisabled)
        #expect(!context.shouldReport)
        #expect(!context.shouldBlockUser)
        context.shouldReport = true
        // Should report set to `true` always requires a non empty reason
        #expect(context.viewState.isDeclineDisabled)
        context.reportReason = "Test reason"
        #expect(!context.viewState.isDeclineDisabled)
    }
    
    @Test
    mutating func declineBlockAndReport() async throws {
        let reason = "Test reason"
        clientProxy.roomForIdentifierClosure = { id in
            #expect(id == "!room:matrix.org")
            let roomProxyMock = InvitedRoomProxyMock(.init(id: id))
            roomProxyMock.rejectInvitationReturnValue = .success(())
            return .invited(InvitedRoomProxyMock(.init(id: id)))
        }
        clientProxy.reportRoomForIdentifierReasonClosure = { id, reasonValue in
            #expect(id == "!room:matrix.org")
            #expect(reasonValue == reason)
            return .success(())
        }
        clientProxy.ignoreUserClosure = { userId in
            #expect(userId == "@alice:matrix.org")
            return .success(())
        }
        
        context.shouldReport = true
        context.reportReason = reason
        
        let deferredAction = deferFulfillment(viewModel.actionsPublisher) { action in
            action == .dismiss(hasDeclined: true)
        }
        context.send(viewAction: .decline)
        try await deferredAction.fulfill()
        #expect(clientProxy.roomForIdentifierCalled)
        #expect(clientProxy.reportRoomForIdentifierReasonCalled)
        #expect(clientProxy.ignoreUserCalled)
    }
    
    // AGENT-PLATFORM (re-walk review): the block's result overwrote the
    // report's, so a report that failed ended in «Success».
    @Test(arguments: [(reportFails: true, blockFails: false),
                      (reportFails: false, blockFails: true),
                      (reportFails: false, blockFails: false)])
    mutating func declineReportAndBlockSaysWhetherBothWorked(reportFails: Bool, blockFails: Bool) async throws {
        let indicators = UserIndicatorControllerMock()
        var titles: [String] = []
        indicators.submitIndicatorDelayClosure = { indicator, _ in titles.append(indicator.title) }
        viewModel = DeclineAndBlockScreenViewModel(userID: "@alice:matrix.org",
                                                   roomID: "!room:matrix.org",
                                                   clientProxy: clientProxy,
                                                   userIndicatorController: indicators)
        clientProxy.roomForIdentifierClosure = { id in .invited(InvitedRoomProxyMock(.init(id: id))) }
        clientProxy.reportRoomForIdentifierReasonReturnValue = reportFails ? .failure(.sdkError(ClientProxyMockError.generic)) : .success(())
        clientProxy.ignoreUserReturnValue = blockFails ? .failure(.sdkError(ClientProxyMockError.generic)) : .success(())
        context.shouldReport = true
        context.reportReason = "Spam"
        
        let deferredAction = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss(hasDeclined: true) }
        context.send(viewAction: .decline)
        try await deferredAction.fulfill()
        
        let expected = reportFails || blockFails ? L10n.errorUnknown : L10n.commonSuccess
        #expect(titles.last == expected)
    }
    
    // MARK: - Block (1.0.4, AD63)
    
    /// review L2: with no block offered, plain Decline stays possible; with one, turning it off still needs a report.
    @Test
    func declineStaysPossibleWhenNoBlockIsOffered() {
        var state = DeclineAndBlockScreenViewState()
        state.offersBlock = false
        state.bindings.shouldBlockUser = false
        #expect(!state.isDeclineDisabled)
        state.offersBlock = true
        #expect(state.isDeclineDisabled)
    }
    
    @Test
    func aPersonIsOfferedTheBlock() async {
        let store = await AgentProfileMock.readStore(.answers)
        let (viewModel, _) = Self.makeViewModel(userID: "@alice:matrix.org", agentsStore: store)
        #expect(viewModel.context.viewState.offersBlock)
        #expect(viewModel.context.shouldBlockUser)
    }
    
    @Test
    func anAgentIsOfferedTheBlockWithoutTheAgentPlatform() {
        let (viewModel, _) = Self.makeViewModel(userID: AgentProfileMock.othersAgentID, agentsStore: nil)
        #expect(viewModel.context.viewState.offersBlock)
        #expect(viewModel.context.shouldBlockUser)
    }
    
    @Test
    func someoneElsesAgentIsOfferedTheBlockAndBlocked() async throws {
        let store = await AgentProfileMock.readStore(.answers)
        let (viewModel, clientProxy) = Self.makeViewModel(userID: AgentProfileMock.othersAgentID, agentsStore: store)
        #expect(viewModel.context.viewState.offersBlock)
        #expect(viewModel.context.shouldBlockUser)
        
        try await Self.decline(viewModel)
        #expect(clientProxy.ignoreUserReceivedUserID == AgentProfileMock.othersAgentID)
    }
    
    /// The person's own agent: the invite is declined, never blocked, even with the binding turned on.
    @Test
    func theOwnAgentIsNotOfferedTheBlockAndNeverBlocked() async throws {
        let store = await AgentProfileMock.readStore(.answers)
        let (viewModel, clientProxy) = Self.makeViewModel(userID: AgentProfileMock.salesAgent.matrixUserID, agentsStore: store)
        #expect(!viewModel.context.viewState.offersBlock)
        #expect(!viewModel.context.shouldBlockUser, "the toggle starts off")
        
        viewModel.context.shouldBlockUser = true
        try await Self.decline(viewModel)
        #expect(!clientProxy.ignoreUserCalled)
    }
    
    /// An agent whose owner can't be read may be the person's own: no block either.
    @Test
    func anAgentWhoseOwnerCantBeReadIsNotOfferedTheBlockAndNeverBlocked() async throws {
        let store = await AgentProfileMock.readStore(.fails)
        let (viewModel, clientProxy) = Self.makeViewModel(userID: AgentProfileMock.othersAgentID, agentsStore: store)
        #expect(!viewModel.context.viewState.offersBlock)
        #expect(!viewModel.context.shouldBlockUser, "the toggle starts off")
        
        viewModel.context.shouldBlockUser = true
        try await Self.decline(viewModel)
        #expect(!clientProxy.ignoreUserCalled)
    }
    
    // MARK: - Helpers
    
    private static func makeViewModel(userID: String, agentsStore: AgentsStore?) -> (DeclineAndBlockScreenViewModel, ClientProxyMock) {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.roomForIdentifierClosure = { id in
            let roomProxy = InvitedRoomProxyMock(.init(id: id))
            roomProxy.rejectInvitationReturnValue = .success(())
            return .invited(roomProxy)
        }
        clientProxy.ignoreUserReturnValue = .success(())
        let viewModel = DeclineAndBlockScreenViewModel(userID: userID,
                                                       roomID: "!room:matrix.org",
                                                       clientProxy: clientProxy,
                                                       userIndicatorController: UserIndicatorControllerMock(),
                                                       agentsStore: agentsStore)
        return (viewModel, clientProxy)
    }
    
    /// Declines and waits until the screen is done: the invite was declined.
    private static func decline(_ viewModel: DeclineAndBlockScreenViewModel) async throws {
        let declined = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss(hasDeclined: true) }
        viewModel.context.send(viewAction: .decline)
        try await declined.fulfill()
    }
}
