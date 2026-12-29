//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import SwiftUI

struct CallTranslationToolScreenCoordinatorParameters {
    let roomID: String
    let agentID: String
    let agentDisplayName: String
    let agentPlatformService: AgentPlatformServiceProtocol
    /// The person's AI consent, asked for when arming the tool needs it (operator, 2026-12-03, 2026-12-22).
    let agentsStore: AgentsStore
    /// Remembers their «Not now» to it.
    let accountSettings: AccountSettings
}

final class CallTranslationToolScreenCoordinator: CoordinatorProtocol {
    private let viewModel: CallTranslationToolScreenViewModel

    init(parameters: CallTranslationToolScreenCoordinatorParameters) {
        let myLanguageStore = NativeCallMyLanguageStore.onDevice(of: parameters.accountSettings)
        viewModel = CallTranslationToolScreenViewModel(service: CallTranslationToolService(roomID: parameters.roomID,
                                                                                           agentID: parameters.agentID,
                                                                                           service: parameters.agentPlatformService,
                                                                                           myLanguageStore: myLanguageStore),
                                                       agentsStore: parameters.agentsStore,
                                                       accountSettings: parameters.accountSettings,
                                                       myLanguageStore: myLanguageStore,
                                                       agentDisplayName: parameters.agentDisplayName)
    }

    func stop() {
        viewModel.stop()
    }

    func toPresentable() -> AnyView {
        AnyView(CallTranslationToolScreen(context: viewModel.context))
    }
}
