//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
struct RoomPollsHistoryScreenViewModelTests {
    var viewModel: RoomPollsHistoryScreenViewModelProtocol!
    var interactionHandler: PollInteractionHandlerMock!
    var timelineController: TimelineControllerMock!
    let userIndicatorController = UserIndicatorControllerMock()
    
    init() throws {
        interactionHandler = PollInteractionHandlerMock()
        timelineController = TimelineControllerMock(.init())
        viewModel = RoomPollsHistoryScreenViewModel(pollInteractionHandler: interactionHandler,
                                                    roomProxy: JoinedRoomProxyMock(.init()),
                                                    timelineController: timelineController,
                                                    userIndicatorController: userIndicatorController)
    }
    
    @Test
    func backPaginate() async throws {
        timelineController.setupBackPagination(responses: [
            [PollRoomTimelineItem.mock(poll: .emptyDisclosed, isEditable: true),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: true)),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: false)),
             PollRoomTimelineItem.mock(poll: .endedDisclosed)]
        ])
        
        let deferredViewState = deferFulfillment(viewModel.context.$viewState, keyPath: \.isBackPaginating, transitionValues: [false, true, false])
        
        viewModel.context.send(viewAction: .loadMore)
        
        try await deferredViewState.fulfill()
        
        #expect(viewModel.context.viewState.pollTimelineItems.count == 3)
        #expect(!viewModel.context.viewState.canBackPaginate)
    }
    
    @Test
    func backPaginateCanBackPaginate() async throws {
        timelineController.setupBackPagination(responses: [
            [PollRoomTimelineItem.mock(poll: .emptyDisclosed, isEditable: true),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: true)),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: false)),
             PollRoomTimelineItem.mock(poll: .endedDisclosed)],
            []
        ])
        
        let deferredViewState = deferFulfillment(viewModel.context.$viewState, keyPath: \.isBackPaginating, transitionValues: [false, true, false])
        
        viewModel.context.send(viewAction: .loadMore)
        
        try await deferredViewState.fulfill()
        
        #expect(viewModel.context.viewState.pollTimelineItems.count == 3)
        #expect(viewModel.context.viewState.canBackPaginate)
    }
    
    @Test
    func backPaginateTwice() async throws {
        timelineController.setupBackPagination(responses: [
            [PollRoomTimelineItem.mock(poll: .emptyDisclosed, isEditable: true),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: true)),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: false))],
            [PollRoomTimelineItem.mock(poll: .endedDisclosed)]
        ])
        let deferredViewState = deferFulfillment(viewModel.context.$viewState, keyPath: \.isBackPaginating, transitionValues: [false, true, false])
        
        viewModel.context.send(viewAction: .loadMore)
        viewModel.context.send(viewAction: .loadMore)
        
        try await deferredViewState.fulfill()
        
        #expect(viewModel.context.viewState.pollTimelineItems.count == 3)
        #expect(viewModel.context.viewState.canBackPaginate)
    }
    
    @Test
    func filters() async throws {
        timelineController.setupBackPagination(responses: [
            [PollRoomTimelineItem.mock(poll: .emptyDisclosed, isEditable: true),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: true)),
             PollRoomTimelineItem.mock(poll: .disclosed(createdByAccountOwner: false)),
             PollRoomTimelineItem.mock(poll: .endedDisclosed)],
            []
        ])
        
        let deferredViewState = deferFulfillment(viewModel.context.$viewState) { value in
            !value.pollTimelineItems.isEmpty
        }
        
        viewModel.context.filter = .ongoing
        viewModel.context.send(viewAction: .loadMore)
        
        try await deferredViewState.fulfill()
        
        #expect(viewModel.context.viewState.pollTimelineItems.count == 3)
        
        viewModel.context.send(viewAction: .filter(.past))
        #expect(viewModel.context.viewState.pollTimelineItems.count == 1)
    }
    
    @Test
    func endPoll() async throws {
        let deferred = deferFulfillment(interactionHandler.publisher.delay(for: 0.1, scheduler: DispatchQueue.main)) { _ in true }
        
        interactionHandler.endPollPollStartIDReturnValue = .success(())
        viewModel.context.send(viewAction: .end(pollStartID: "somePollID"))
        
        try await deferred.fulfill()
        
        #expect(interactionHandler.endPollPollStartIDCalled)
        #expect(interactionHandler.endPollPollStartIDReceivedPollStartID == "somePollID")
    }
    
    @Test
    func endPollFailure() async throws {
        let toasts = toastTitles() // AGENT-PLATFORM (1.0.5): said in a toast, as in the timeline.
        let deferred = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        
        interactionHandler.endPollPollStartIDReturnValue = .failure(.failed)
        viewModel.context.send(viewAction: .end(pollStartID: "somePollID"))
        
        try await deferred.fulfill()
        
        #expect(interactionHandler.endPollPollStartIDCalled)
        #expect(interactionHandler.endPollPollStartIDReceivedPollStartID == "somePollID")
    }
    
    @Test
    func sendPollResponse() async throws {
        let deferred = deferFulfillment(interactionHandler.publisher.delay(for: 0.1, scheduler: DispatchQueue.main)) { _ in true }
        
        interactionHandler.sendPollResponsePollStartIDAnswerIDsReturnValue = .success(())
        viewModel.context.send(viewAction: .sendPollResponse(pollStartID: "somePollID", answerIDs: ["firstOptionID", "secondOptionID"]))
        
        try await deferred.fulfill()
        
        #expect(interactionHandler.sendPollResponsePollStartIDAnswerIDsCalled)
        #expect(interactionHandler.sendPollResponsePollStartIDAnswerIDsReceivedInvocations[0].pollStartID == "somePollID")
        #expect(interactionHandler.sendPollResponsePollStartIDAnswerIDsReceivedInvocations[0].answerIDs == ["firstOptionID", "secondOptionID"])
    }
    
    @Test
    func sendPollResponseFailure() async throws {
        let toasts = toastTitles() // AGENT-PLATFORM (1.0.5): said in a toast, as in the timeline.
        let deferred = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        
        interactionHandler.sendPollResponsePollStartIDAnswerIDsReturnValue = .failure(.failed)
        viewModel.context.send(viewAction: .sendPollResponse(pollStartID: "somePollID", answerIDs: ["someOptionID"]))
        
        try await deferred.fulfill()
        
        #expect(interactionHandler.sendPollResponsePollStartIDAnswerIDsCalled)
        #expect(interactionHandler.sendPollResponsePollStartIDAnswerIDsReceivedInvocations[0].pollStartID == "somePollID")
        #expect(interactionHandler.sendPollResponsePollStartIDAnswerIDsReceivedInvocations[0].answerIDs == ["someOptionID"])
    }
    
    @Test
    func editPoll() async throws {
        let expectedPoll: Poll = .emptyDisclosed
        let expectedPollStartID = "someEventID"
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            switch action {
            case .editPoll(let pollStartID, let poll):
                expectedPollStartID == pollStartID && expectedPoll == poll
            case .presentResolveSendFailure:
                false
            }
        }
        
        viewModel.context.send(viewAction: .edit(pollStartID: expectedPollStartID, poll: expectedPoll))
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.5): the timeline shows a vote and an end from the list at once, so one that fails must be told.
    @Test("A vote or an end that fails after the polls list closed is still told", arguments: [true, false])
    func failureAfterTheListClosedIsTold(isVote: Bool) async throws {
        var finish: CheckedContinuation<Result<Void, SpiralDirectSendFailure>, Never>?
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        interactionHandler.sendPollResponsePollStartIDAnswerIDsClosure = { _, _ in
            await withCheckedContinuation {
                finish = $0
                startedContinuation.yield()
            }
        }
        interactionHandler.endPollPollStartIDClosure = { _ in
            await withCheckedContinuation {
                finish = $0
                startedContinuation.yield()
            }
        }
        var list: RoomPollsHistoryScreenViewModel? = .init(pollInteractionHandler: interactionHandler,
                                                           roomProxy: JoinedRoomProxyMock(.init()),
                                                           timelineController: timelineController,
                                                           userIndicatorController: userIndicatorController)
        list?.context.send(viewAction: isVote ? .sendPollResponse(pollStartID: "somePollID", answerIDs: ["a"]) : .end(pollStartID: "somePollID"))
        var starts = started.makeAsyncIterator()
        _ = await starts.next()
        
        list = nil // The person went back to the chat.
        let toasts = toastTitles()
        let deferred = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        finish?.resume(returning: .failure(.failed))
        
        try await deferred.fulfill()
    }
    
    /// The titles of what the person is told from now on.
    private func toastTitles() -> AnyPublisher<String, Never> {
        let titles = PassthroughSubject<String, Never>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in titles.send(indicator.title) }
        return titles.eraseToAnyPublisher()
    }
}
