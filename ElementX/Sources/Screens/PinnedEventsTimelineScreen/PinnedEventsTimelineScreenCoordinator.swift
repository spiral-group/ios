//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct PinnedEventsTimelineScreenCoordinatorParameters {
    let roomProxy: JoinedRoomProxyProtocol
    let timelineController: TimelineControllerProtocol
    let userSession: UserSessionProtocol
    let mediaPlayerProvider: MediaPlayerProviderProtocol
    let appMediator: AppMediatorProtocol
    let analytics: AnalyticsServiceProtocol
    let emojiProvider: EmojiProviderProtocol
    let linkMetadataProvider: LinkMetadataProviderProtocol
    let timelineControllerFactory: TimelineControllerFactoryProtocol
    let userIndicatorController: UserIndicatorControllerProtocol
}

enum PinnedEventsTimelineScreenCoordinatorAction {
    case dismiss
    case displayUser(userID: String)
    case presentLocationViewer(StaticLocationData)
    case presentLiveLocationViewer(sender: TimelineItemSender, initialLiveLocationShare: LiveLocationShare)
    case displayMessageForwarding(forwardingPayload: MessageForwardingPayload)
    case displayRoomScreenWithFocussedPin(eventID: String, threadRootEventID: String?)
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): a post's move refused from the pins: the room's banner says so.
    case spiralMovesPaused(SpiralMovesPaused)
    /// AGENT-PLATFORM (1.0.5): a pin's refused edit, removal or reaction, tapped: Element's resolve sheet.
    case displayResolveSendFailure(failure: TimelineItemSendFailure.VerifiedUser, resolver: VerifiedUserSendFailureResolver)
}

final class PinnedEventsTimelineScreenCoordinator: CoordinatorProtocol {
    private let viewModel: PinnedEventsTimelineScreenViewModelProtocol
    let timelineViewModel: TimelineViewModelProtocol // AGENT-PLATFORM (1.0.5): was private; a test taps a pin's mark through it
    
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<PinnedEventsTimelineScreenCoordinatorAction, Never> = .init()
    var actions: AnyPublisher<PinnedEventsTimelineScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: PinnedEventsTimelineScreenCoordinatorParameters) {
        viewModel = PinnedEventsTimelineScreenViewModel(roomProxy: parameters.roomProxy,
                                                        userIndicatorController: parameters.userIndicatorController,
                                                        userSettings: parameters.userSession.userSettings,
                                                        analyticsService: parameters.analytics)
        timelineViewModel = TimelineViewModel(roomProxy: parameters.roomProxy,
                                              timelineController: parameters.timelineController,
                                              userSession: parameters.userSession,
                                              mediaPlayerProvider: parameters.mediaPlayerProvider,
                                              userIndicatorController: parameters.userIndicatorController,
                                              appMediator: parameters.appMediator,
                                              analyticsService: parameters.analytics,
                                              emojiProvider: parameters.emojiProvider,
                                              linkMetadataProvider: parameters.linkMetadataProvider,
                                              timelineControllerFactory: parameters.timelineControllerFactory)
    }
    
    func start() {
        viewModel.actionsPublisher.sink { [weak self] action in
            MXLog.info("Coordinator: received view model action: \(action)")
            
            guard let self else { return }
            switch action {
            case .displayMessageForwarding(let forwardingPayload):
                actionsSubject.send(.displayMessageForwarding(forwardingPayload: forwardingPayload))
            case .viewInRoomTimeline(let eventID, let threadRootEventID):
                actionsSubject.send(.displayRoomScreenWithFocussedPin(eventID: eventID, threadRootEventID: threadRootEventID))
            case .dismiss:
                self.actionsSubject.send(.dismiss)
            }
        }
        .store(in: &cancellables)
        
        timelineViewModel.actions.sink { [weak self] action in
            MXLog.info("Coordinator: received timeline view model action: \(action)")
            guard let self else { return }
            
            switch action {
            case .displaySenderDetails(let userID):
                actionsSubject.send(.displayUser(userID: userID))
            case .displayMessageForwarding(let forwardingPayload):
                actionsSubject.send(.displayMessageForwarding(forwardingPayload: forwardingPayload))
            case .displayMediaPreview(let mediaPreviewViewModel):
                viewModel.displayMediaPreview(mediaPreviewViewModel)
            case .displayLocation(let location):
                actionsSubject.send(.presentLocationViewer(location))
            case .displayLiveLocation(let sender, let initialLiveLocationShare):
                actionsSubject.send(.presentLiveLocationViewer(sender: sender, initialLiveLocationShare: initialLiveLocationShare))
            case .spiralMovesPaused(let paused): // AGENT-PLATFORM (1.0.4, SDK spiral.28)
                actionsSubject.send(.spiralMovesPaused(paused))
            case .displayResolveSendFailure(let failure, let resolver): // AGENT-PLATFORM (1.0.5): was ignored here
                actionsSubject.send(.displayResolveSendFailure(failure: failure, resolver: resolver))
            case .viewInRoomTimeline(let eventID, let threadRootEventID):
                actionsSubject.send(.displayRoomScreenWithFocussedPin(eventID: eventID, threadRootEventID: threadRootEventID))
            // These other actions will not be handled in this view
            // AGENT-PLATFORM (Brief 0066): + .interactivePostPublished, .editInteractivePost.
            case .displayExpressionPicker, .displayReportContent, .displayCameraPicker, .displayMediaPicker,
                 .displayDocumentPicker, .displayLocationPicker, .displayNewPollForm, .displayEditPollForm, .displayMediaUploadPreviewScreen,
                 .displayThread, .composer, .hasScrolled, .displayRoom, .displayMediaDetails, .interactivePostPublished, .editInteractivePost,
                 .presentCallScreen, .displayAIConsentSettings: // AGENT-PLATFORM (decision 150)
                // These actions are not handled in this coordinator
                break
            }
        }
        .store(in: &cancellables)
    }
    
    func stop() {
        viewModel.stop()
    }
    
    func toPresentable() -> AnyView {
        AnyView(PinnedEventsTimelineScreen(context: viewModel.context, timelineContext: timelineViewModel.context))
    }
}
