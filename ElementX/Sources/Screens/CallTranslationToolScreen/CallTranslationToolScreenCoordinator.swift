//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import SwiftUI

struct CallTranslationToolScreenCoordinatorParameters {
    let roomID: String
    let agentID: String
    let agentDisplayName: String
    let agentPlatformService: AgentPlatformServiceProtocol
    /// The person's AI consent, asked for before the tool is armed (operator, 2026-12-03).
    let agentsStore: AgentsStore
}

final class CallTranslationToolScreenCoordinator: CoordinatorProtocol {
    private let viewModel: CallTranslationToolScreenViewModel

    init(parameters: CallTranslationToolScreenCoordinatorParameters) {
        viewModel = CallTranslationToolScreenViewModel(service: CallTranslationToolService(roomID: parameters.roomID,
                                                                                           agentID: parameters.agentID,
                                                                                           service: parameters.agentPlatformService),
                                                       agentsStore: parameters.agentsStore,
                                                       agentDisplayName: parameters.agentDisplayName)
    }

    func stop() {
        viewModel.stop()
    }

    func toPresentable() -> AnyView {
        AnyView(CallTranslationToolScreen(context: viewModel.context))
    }
}
