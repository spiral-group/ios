//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

/// AGENT-PLATFORM (Element X 26.12.3 sync): Spiral's one-chat picker, for a catalogue link and an agent's «В чат».
/// It was Element's `RoomSelectionScreen` until upstream turned that into the share sheet (several rooms, any
/// account, sending from the sheet); Spiral's uses kept its single choice here.
struct SpiralChatPickerScreenCoordinatorParameters {
    let userSession: UserSessionProtocol
    let roomSummaryProvider: RoomSummaryProviderProtocol
    /// AGENT-PLATFORM (decision 111): a catalogue link continues, a share shares.
    var confirmTitle = L10n.actionShare
    /// AGENT-PLATFORM (Agents tab step B): «В чат» offers only the chats an agent can join.
    var roomFilter: (RoomSummary) -> Bool = { _ in true }
    /// AGENT-PLATFORM: why the filtered list is empty, judged from every chat the list holds and whether it may hold more.
    var emptyState: (([RoomSummary], Bool) -> SpiralChatPickerScreenEmptyState)?
}

enum SpiralChatPickerScreenCoordinatorAction {
    case dismiss
    case confirm(roomID: String)
}

final class SpiralChatPickerScreenCoordinator: CoordinatorProtocol {
    private var viewModel: SpiralChatPickerScreenViewModelProtocol
    private let actionsSubject: PassthroughSubject<SpiralChatPickerScreenCoordinatorAction, Never> = .init()
    private var cancellables = Set<AnyCancellable>()
    
    var actionsPublisher: AnyPublisher<SpiralChatPickerScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: SpiralChatPickerScreenCoordinatorParameters) {
        viewModel = SpiralChatPickerScreenViewModel(userSession: parameters.userSession,
                                                 roomSummaryProvider: parameters.roomSummaryProvider,
                                                 confirmTitle: parameters.confirmTitle,
                                                 roomFilter: parameters.roomFilter,
                                                 emptyState: parameters.emptyState)
    }
    
    func start() {
        viewModel.actionsPublisher.sink { [weak self] action in
            switch action {
            case .dismiss:
                self?.actionsSubject.send(.dismiss)
            case .confirm(let roomID):
                self?.actionsSubject.send(.confirm(roomID: roomID))
            }
        }
        .store(in: &cancellables)
    }
    
    func stop() {
        viewModel.stop()
    }
    
    func toPresentable() -> AnyView {
        AnyView(SpiralChatPickerScreen(context: viewModel.context))
    }
}
