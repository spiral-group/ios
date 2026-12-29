//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation

enum ShareSheetFlowCoordinatorAction {
    case finished(Result)
    
    enum Result {
        /// Nothing left to show, as the share was cancelled.
        case dismissed
        /// Opens the account's room with the shared text in its composer.
        case roomWithPayload(roomID: String, userID: String)
        /// Opens the account's only picked room once it got the shared media.
        case room(roomID: String, userID: String)
        /// Shows the account's chats once a share to several rooms went out.
        case roomList(userID: String)
    }
}

/// Shares a payload to the rooms the user picks, previewing any media before it's sent.
class ShareSheetFlowCoordinator: FlowCoordinatorProtocol {
    let payload: ShareExtensionPayload // AGENT-PLATFORM (1.0.5): read by the root, which keeps it while a call has the screen.
    private let userSession: UserSessionProtocol
    private let sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never>
    private let navigationStackCoordinator: NavigationStackCoordinator
    private let appMediator: AppMediatorProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    private var cancellables = Set<AnyCancellable>()
    private var hasSentMedia = false // AGENT-PLATFORM (1.0.5)
    
    private let actionsSubject: PassthroughSubject<ShareSheetFlowCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<ShareSheetFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(payload: ShareExtensionPayload,
         userSession: UserSessionProtocol,
         sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never>,
         navigationStackCoordinator: NavigationStackCoordinator,
         appMediator: AppMediatorProtocol,
         userIndicatorController: UserIndicatorControllerProtocol) {
        self.payload = payload
        self.userSession = userSession
        self.sessionsPublisher = sessionsPublisher
        self.navigationStackCoordinator = navigationStackCoordinator
        self.appMediator = appMediator
        self.userIndicatorController = userIndicatorController
    }
    
    func start(animated: Bool) {
        presentRoomSelectionScreen()
    }
    
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        fatalError()
    }
    
    func clearRoute(animated: Bool) {
        fatalError()
    }
    
    /// AGENT-PLATFORM (1.0.5): a send it started is under way, text to several rooms or media from its preview, and
    /// goes on if the sheet closes; or rooms got the media and the picker, a hop behind its preview, is yet to finish.
    var isSending: Bool {
        guard !hasSentMedia else { return true }
        let roomSelection = navigationStackCoordinator.rootCoordinator as? RoomSelectionScreenCoordinator
        let mediaPreview = navigationStackCoordinator.sheetCoordinator as? MediaUploadPreviewScreenCoordinator
        return roomSelection?.isSendingText == true || mediaPreview?.isSending == true
    }
    
    // MARK: - Private
    
    private func presentRoomSelectionScreen() {
        let coordinator = RoomSelectionScreenCoordinator(parameters: .init(payload: payload,
                                                                           userSession: userSession,
                                                                           sessionsPublisher: sessionsPublisher,
                                                                           appMediator: appMediator,
                                                                           userIndicatorController: userIndicatorController))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .dismiss:
                    actionsSubject.send(.finished(.dismissed))
                case .openRoomWithPayload(let roomID, let userID):
                    actionsSubject.send(.finished(.roomWithPayload(roomID: roomID, userID: userID)))
                case .presentMediaUploadPreview(let mediaURLs, let mediaSenders, let userSession, let continuation):
                    presentMediaUploadPreview(for: mediaURLs, mediaSenders: mediaSenders, userSession: userSession, continuation: continuation)
                case .openRoom(let roomID, let userID):
                    actionsSubject.send(.finished(.room(roomID: roomID, userID: userID)))
                case .openRoomList(let userID):
                    actionsSubject.send(.finished(.roomList(userID: userID)))
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setRootCoordinator(coordinator)
    }
    
    /// Shows the shared media's preview for the given account, yielding how many rooms it sent the media to.
    private func presentMediaUploadPreview(for mediaURLs: [URL],
                                           mediaSenders: [MediaSenderProtocol],
                                           userSession: UserSessionProtocol,
                                           continuation: AsyncStream<Int>.Continuation) {
        let parameters = MediaUploadPreviewScreenCoordinatorParameters(mediaURLs: mediaURLs,
                                                                       caption: nil,
                                                                       title: mediaURLs.count == 1 ? mediaURLs.first?.lastPathComponent : nil,
                                                                       // AGENT-PLATFORM: no caption warning or gallery flag; Spiral's preview decides the album (question 413).
                                                                       mediaUploadingPreprocessor: MediaUploadingPreprocessor(userSettings: userSession.userSettings),
                                                                       mediaSenders: mediaSenders,
                                                                       clientProxy: userSession.clientProxy,
                                                                       userIndicatorController: userIndicatorController)
        let coordinator = MediaUploadPreviewScreenCoordinator(parameters: parameters)
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .dismiss(let sentRoomCount):
                    // Yield first, closing the preview finishes the continuation and would drop the value.
                    if let sentRoomCount {
                        hasSentMedia = sentRoomCount > 0 // AGENT-PLATFORM (1.0.5)
                        continuation.yield(sentRoomCount)
                    }
                    navigationStackCoordinator.setSheetCoordinator(nil)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setSheetCoordinator(coordinator) {
            continuation.finish()
        }
    }
}
