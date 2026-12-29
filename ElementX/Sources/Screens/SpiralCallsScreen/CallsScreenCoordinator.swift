//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

struct CallsScreenCoordinatorParameters {
    let callHistory: CallHistoryService
    let clientProxy: ClientProxyProtocol
    let mediaProvider: MediaProviderProtocol
    /// The tab's second half; without it there is no switch.
    var contacts: ContactsScreenCoordinator?
}

enum CallsScreenCoordinatorAction: Equatable {
    case callBack(roomID: String, isVoiceCall: Bool, name: String)
    case openRunningCall(roomID: String, callID: String, isVoiceCall: Bool)
    case openChat(roomID: String, callID: String)
}

final class CallsScreenCoordinator: CoordinatorProtocol {
    private let viewModel: CallsScreenViewModelProtocol
    let contacts: ContactsScreenCoordinator?
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<CallsScreenCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<CallsScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    /// Readable, so a test can tap a row.
    var context: CallsScreenViewModelType.Context {
        viewModel.context
    }
    
    init(parameters: CallsScreenCoordinatorParameters) {
        viewModel = CallsScreenViewModel(callHistory: parameters.callHistory,
                                         clientProxy: parameters.clientProxy,
                                         mediaProvider: parameters.mediaProvider,
                                         contacts: parameters.contacts?.viewModel)
        contacts = parameters.contacts
    }
    
    func start() {
        viewModel.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .callBack(let roomID, let isVoiceCall, let name):
                    self?.actionsSubject.send(.callBack(roomID: roomID, isVoiceCall: isVoiceCall, name: name))
                case .openRunningCall(let roomID, let callID, let isVoiceCall):
                    self?.actionsSubject.send(.openRunningCall(roomID: roomID, callID: callID, isVoiceCall: isVoiceCall))
                case .openChat(let roomID, let callID):
                    self?.actionsSubject.send(.openChat(roomID: roomID, callID: callID))
                }
            }
            .store(in: &cancellables)
    }
    
    /// Its account's flow is gone, another account's is shown: the list goes with it.
    func stop() {
        viewModel.stop()
        contacts?.stop()
    }
    
    func setTabShown(_ isShown: Bool) {
        viewModel.setTabShown(isShown)
        contacts?.setTabShown(isShown)
    }
    
    func setAppInFront(_ isInFront: Bool) {
        viewModel.setAppInFront(isInFront)
        contacts?.setAppInFront(isInFront)
    }
    
    func toPresentable() -> AnyView {
        AnyView(CallsScreen(context: context, contacts: contacts?.context))
    }
}
