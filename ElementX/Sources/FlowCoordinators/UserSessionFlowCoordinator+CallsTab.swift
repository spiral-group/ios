//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine

// AGENT-PLATFORM (1.0.5): beside the coordinator's file, which is at SwiftLint's length limit.
extension UserSessionFlowCoordinator {
    /// The Calls tab calls and opens chats by the app's own ways in: a Recents redial's, which asks before it ends another call,
    /// and a notification's routes.
    func startCallsTab() -> AnyCancellable? {
        let actions = callsTabFlowCoordinator?.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .callBack(let roomID, let isVoiceCall, let name):
                    startCall(roomID: roomID, isVoiceCall: isVoiceCall, name: name)
                case .openRunningCall(let roomID, let callID, let isVoiceCall):
                    let isInIt = liveCallRoomIDs.contains(roomID)
                    handleAppRoute(isInIt ? .call(roomID: roomID, isVoiceCall: isVoiceCall) : .event(eventID: callID, roomID: roomID, via: []), animated: true)
                case .open(let route):
                    handleAppRoute(route, animated: true)
                case .fromProfile(let action):
                    handleProfileAction(action)
                }
            }
        callsTabFlowCoordinator?.start()
        return actions
    }
    
    /// What a profile pushed on a tab's own stack comes to: Calls, Settings and Start chat push them alike.
    func handleProfileAction(_ action: PushedProfileAction) {
        switch action {
        case .call(let roomID, let isVoiceCall, let name):
            startCall(roomID: roomID, isVoiceCall: isVoiceCall, name: name)
        case .open(let route):
            handleAppRoute(route, animated: true)
        case .showAgentsTab:
            showAgentsTab()
        case .verifyUser(let userID):
            presentSessionVerificationScreen(flow: .userInitiator(userID: userID))
        }
    }
}
