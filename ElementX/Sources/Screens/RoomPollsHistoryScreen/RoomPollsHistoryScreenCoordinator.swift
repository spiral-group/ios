//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct RoomPollsHistoryScreenCoordinatorParameters {
    let pollInteractionHandler: PollInteractionHandlerProtocol
    let roomProxy: JoinedRoomProxyProtocol // AGENT-PLATFORM (1.0.5): whom a refused vote's resolve sheet names
    let timelineController: TimelineControllerProtocol
    let userIndicatorController: UserIndicatorControllerProtocol
}

enum RoomPollsHistoryScreenCoordinatorAction {
    case editPoll(pollStartID: String, poll: Poll)
    case presentResolveSendFailure(failure: TimelineItemSendFailure.VerifiedUser, resolver: VerifiedUserSendFailureResolver) // AGENT-PLATFORM (1.0.5)
}

final class RoomPollsHistoryScreenCoordinator: CoordinatorProtocol {
    private var viewModel: RoomPollsHistoryScreenViewModelProtocol
    private let actionsSubject: PassthroughSubject<RoomPollsHistoryScreenCoordinatorAction, Never> = .init()
    private var cancellables = Set<AnyCancellable>()
    
    var actions: AnyPublisher<RoomPollsHistoryScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: RoomPollsHistoryScreenCoordinatorParameters) {
        viewModel = RoomPollsHistoryScreenViewModel(pollInteractionHandler: parameters.pollInteractionHandler,
                                                    roomProxy: parameters.roomProxy, // AGENT-PLATFORM (1.0.5)
                                                    timelineController: parameters.timelineController,
                                                    userIndicatorController: parameters.userIndicatorController)
    }
    
    func start() {
        viewModel.actions.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .editPoll(let pollStartID, let poll):
                actionsSubject.send(.editPoll(pollStartID: pollStartID, poll: poll))
            case .presentResolveSendFailure(let failure, let resolver): // AGENT-PLATFORM (1.0.5)
                actionsSubject.send(.presentResolveSendFailure(failure: failure, resolver: resolver))
            }
        }
        .store(in: &cancellables)
    }
    
    func toPresentable() -> AnyView {
        AnyView(RoomPollsHistoryScreen(context: viewModel.context))
    }
}
