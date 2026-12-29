//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Algorithms
import Combine
import OrderedCollections
import SwiftUI

typealias RoomPollsHistoryScreenViewModelType = StateStoreViewModel<RoomPollsHistoryScreenViewState, RoomPollsHistoryScreenViewAction>

class RoomPollsHistoryScreenViewModel: RoomPollsHistoryScreenViewModelType, RoomPollsHistoryScreenViewModelProtocol {
    private enum Constants {
        static let backPaginationEventLimit: UInt16 = 250
        static let toastErrorID = "RoomPollsHistoryScreenToastError" // AGENT-PLATFORM (1.0.5)
    }
    
    private let pollInteractionHandler: PollInteractionHandlerProtocol
    private let roomProxy: JoinedRoomProxyProtocol // AGENT-PLATFORM (1.0.5): whom a refused vote's resolve sheet names
    private let pollVotes: SpiralPollVotes // AGENT-PLATFORM (1.0.5): shared with the room's timelines
    private let timelineController: TimelineControllerProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    private var paginateBackwardsTask: Task<Void, Never>?
    private let isPaginatingIndicatorID = UUID().uuidString
    
    private var actionsSubject: PassthroughSubject<RoomPollsHistoryScreenViewModelAction, Never> = .init()
    
    var actions: AnyPublisher<RoomPollsHistoryScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(pollInteractionHandler: PollInteractionHandlerProtocol,
         roomProxy: JoinedRoomProxyProtocol, // AGENT-PLATFORM (1.0.5)
         timelineController: TimelineControllerProtocol,
         userIndicatorController: UserIndicatorControllerProtocol) {
        self.pollInteractionHandler = pollInteractionHandler
        self.roomProxy = roomProxy // AGENT-PLATFORM (1.0.5)
        pollVotes = .of(roomProxy) // AGENT-PLATFORM (1.0.5)
        self.timelineController = timelineController
        self.userIndicatorController = userIndicatorController
        
        super.init(initialViewState: RoomPollsHistoryScreenViewState(title: L10n.screenPollsHistoryTitle,
                                                                     canBackPaginate: true,
                                                                     bindings: .init(filter: .ongoing)))
        
        setupSubscriptions()
        updatePollsList(filter: state.bindings.filter)
    }
    
    // MARK: - Public
    
    override func process(viewAction: RoomPollsHistoryScreenViewAction) {
        switch viewAction {
        case .edit(let pollStartID, let poll):
            actionsSubject.send(.editPoll(pollStartID: pollStartID, poll: poll))
        case .end(let pollStartID):
            endPoll(pollStartID: pollStartID)
        case .filter(let filter):
            updatePollsList(filter: filter)
        case .loadMore:
            paginateBackwards()
        case .sendPollResponse(let pollStartID, let answerIDs):
            sendPollResponse(pollStartID: pollStartID, answerIDs: answerIDs)
        }
    }
    
    // MARK: - Private
    
    private func setupSubscriptions() {
        // AGENT-PLATFORM (1.0.5): a vote or an end on its way shows on every screen of the room that has the poll.
        pollVotes.pendingPublisher
            .sink { [weak self] pending in
                self?.state.spiralPendingPolls = pending
            }
            .store(in: &cancellables)
        
        timelineController.callbacks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] callback in
                guard let self else { return }
                
                switch callback {
                case .updatedTimelineItems:
                    self.updatePollsList(filter: state.bindings.filter)
                case .paginationState(let paginationState):
                    let canBackPaginate = paginationState.backward != .endReached
                    if self.state.canBackPaginate != canBackPaginate {
                        self.state.canBackPaginate = canBackPaginate
                    }
                case .isLive, .messageSentOrEdited, .fullyReadEventID:
                    break
                }
            }
            .store(in: &cancellables)
        
        context.$viewState
            .map(\.isBackPaginating)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isBackPaginating in
                guard let self else { return }
                if isBackPaginating {
                    userIndicatorController.submitIndicator(.init(id: isPaginatingIndicatorID, type: .modal(progress: .indeterminate, interactiveDismissDisabled: true, allowsInteraction: false), title: L10n.commonLoading))
                } else {
                    userIndicatorController.retractIndicatorWithId(isPaginatingIndicatorID)
                }
            }
            .store(in: &cancellables)
    }
    
    // AGENT-PLATFORM (1.0.5): a toast, as in the timeline, not this screen's alert: a slow send can fail after the list
    // closed, and by then the timeline has shown the choice as made.
    private func displayError(message: String) {
        userIndicatorController.submitIndicator(UserIndicator(id: Constants.toastErrorID, type: .toast, title: message, icon: \.close))
    }
    
    // MARK: - Poll Interaction Handler
    
    // AGENT-PLATFORM (1.0.5): a vote and a poll's end are sent directly. A verified user's refusal asks through
    // Element's resolve sheet and sends again on the person's word; other failures say why. With no local echo, the
    // poll shows the person's choice, or its end on its way, until it was sent and the poll counts it; one not sent
    // shows the poll's own.
    private func endPoll(pollStartID: String) {
        guard pollVotes.pending.startEnding(pollStartID) else { return }
        Task {
            if await sendDirectly({ await self.pollInteractionHandler.endPoll(pollStartID: pollStartID) }) != .sent {
                pollVotes.pending.dropEnding(pollStartID)
            }
        }
    }
    
    private func sendPollResponse(pollStartID: String, answerIDs: [String]) {
        let vote = pollVotes.pending.vote(answerIDs, in: pollStartID)
        Task {
            switch await sendDirectly({ await self.pollInteractionHandler.sendPollResponse(pollStartID: pollStartID, answerIDs: answerIDs) }) {
            case .sent:
                pollVotes.pending.markSent(vote, in: pollStartID, polls: SpiralPendingPolls.polls(in: timelineController.timelineItems))
            case .superseded, .notNow, .failed:
                pollVotes.pending.dropVote(vote, in: pollStartID) // Nothing goes when a newer vote has its place.
            }
        }
    }
    
    private func sendDirectly(_ attempt: () async -> Result<Void, SpiralDirectSendFailure>) async -> SpiralDirectSendOutcome {
        let outcome = await SpiralDirectSendResolution.send(roomProxy: roomProxy,
                                                            present: { actionsSubject.send(.presentResolveSendFailure(failure: $0, resolver: $1)) },
                                                            attempt: attempt)
        if case .failed(let message) = outcome {
            displayError(message: message)
        }
        return outcome
    }
    
    // MARK: - Timeline
    
    private func updatePollsList(filter: RoomPollsHistoryFilter) {
        if !pollVotes.pending.isEmpty { // AGENT-PLATFORM (1.0.5)
            pollVotes.pending.settle(with: SpiralPendingPolls.polls(in: timelineController.timelineItems))
        }
        // Get the poll timeline items to display
        var items: [PollRoomTimelineItem] = []
        for timelineItem in timelineController.timelineItems {
            if let pollRoomTimelineItem = timelineItem as? PollRoomTimelineItem {
                // Apply the filter
                switch filter {
                case .ongoing where !pollRoomTimelineItem.poll.hasEnded:
                    items.append(pollRoomTimelineItem)
                case .past where pollRoomTimelineItem.poll.hasEnded:
                    items.append(pollRoomTimelineItem)
                default:
                    break
                }
            }
        }
        
        // Map into RoomPollsHistoryPollDetails to have both the event timestamp and the timeline item
        state.pollTimelineItems = items.map { item in
            guard let timestamp = timelineController.eventTimestamp(for: item.id) else {
                return nil
            }
            return RoomPollsHistoryPollDetails(timestamp: timestamp, item: item)
        }
        .compactMap { $0 }
        .sorted { $0.timestamp > $1.timestamp }
    }
    
    private func paginateBackwards() {
        guard paginateBackwardsTask == nil else {
            return
        }
        
        paginateBackwardsTask = Task { [weak self] in
            guard let self else {
                return
            }
            state.isBackPaginating = true
            switch await timelineController.paginateBackwards(requestSize: Constants.backPaginationEventLimit) {
            case .failure(let error):
                MXLog.error("failed to back paginate. \(error)")
            default:
                break
            }
            paginateBackwardsTask = nil
            state.isBackPaginating = false
        }
    }
}
