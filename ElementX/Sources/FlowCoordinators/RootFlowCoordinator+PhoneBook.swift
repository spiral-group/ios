//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

// AGENT-PLATFORM (1.0.5): beside the coordinator's file, as it is Spiral's own: a call back to somebody the phone book found.
extension RootFlowCoordinator {
    /// The direct chat of a call back to a person.
    private enum DirectChat {
        /// They are called in it (`ContactCalls.rings`).
        case called(roomID: String)
        /// They left, haven't joined yet, or it couldn't be told; or it is an invitation of one's own.
        case opened(roomID: String)
        case noChat
    }
    
    /// A call back by a phone number: from Recents, a contact card or a suggestion of Siri's. As a call button of Contacts
    /// (`ContactCalls`): they are called only in the direct chat both have joined, asked about now, so nobody else is rung;
    /// otherwise that chat opens, and without one their profile, which has its own «Message». Whatever drops a call back to a bare
    /// room drops this one too.
    func handleCallBack(toPerson personID: String, accountID: String, isVoiceCall: Bool, animated: Bool, presence: CallBackPresence) {
        cancelCallBackResolution()
        guard !accountsBeingRemoved.contains(accountID) else {
            MXLog.info("Not calling back: the account that found the person is signing out")
            showRouteToast(UntranslatedL10n.screenCallBackSignInToAccount)
            return
        }
        let wasInACall = isInACall
        resolveCallBack { [weak self] in
            await self?.directChat(with: personID, accountID: accountID)
        } then: { [weak self] chat in
            guard let self else { return }
            switch chat {
            case .called(let roomID):
                guard wasInACall || !isInACall else {
                    MXLog.info("Dropping a call back by a number: a call started during its lookup")
                    return
                }
                placeCallBack(.call(roomID: roomID, isVoiceCall: isVoiceCall), userID: accountID, animated: animated, presence: presence)
            case .opened(let roomID):
                MXLog.info("Not calling back by a number: the person isn't known to be in the chat, opening it")
                handleAppRoute(.room(roomID: roomID, via: []), userID: accountID, awaitsRoom: false, animated: animated)
            case .noChat:
                MXLog.info("Not calling back by a number: no chat with the person yet, opening their profile")
                handleAppRoute(.userProfile(userID: personID), userID: accountID, awaitsRoom: false, animated: animated)
            case nil:
                MXLog.info("Not calling back by a number: the chat couldn't be looked up in time")
                showRouteToast(UntranslatedL10n.screenCallBackOpenChat)
            }
        }
    }
    
    /// The chat `accountID` has with the person, once that account is live; `nil` when it can't be told in time.
    private func directChat(with personID: String, accountID: String) async -> DirectChat? {
        guard await waitForRestores(until: { [weak self] in self?.userSessionManager.session(for: accountID) != nil }), !Task.isCancelled,
              let clientProxy = userSessionManager.session(for: accountID)?.clientProxy else { return nil }
        guard case .success(let roomID) = clientProxy.directRoomOrPendingInviteForUserID(personID) else { return nil }
        guard let roomID else { return .noChat }
        let isRung = await answer(within: callBackRoomCheckTimeout) { await ContactCalls.rings(personID, in: roomID, of: clientProxy) }
        return isRung == true ? .called(roomID: roomID) : .opened(roomID: roomID)
    }
}
