//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias ResolveVerifiedUserSendFailureScreenViewModelType = StateStoreViewModelV2<ResolveVerifiedUserSendFailureScreenViewState, ResolveVerifiedUserSendFailureScreenViewAction>

class ResolveVerifiedUserSendFailureScreenViewModel: ResolveVerifiedUserSendFailureScreenViewModelType, ResolveVerifiedUserSendFailureScreenViewModelProtocol {
    private let iterator: VerifiedUserSendFailureIterator
    private let failure: TimelineItemSendFailure.VerifiedUser
    // AGENT-PLATFORM (Brief 0066 § 5.87): what an answer does, so the screen
    // also resolves a raw send, which has no send handle.
    private let resolver: VerifiedUserSendFailureResolver
    private let roomProxy: JoinedRoomProxyProtocol
    // AGENT-PLATFORM: the user after the one on screen, read ahead so the
    // resolver knows when the last answer is given.
    private var upcoming: (userID: String, failure: TimelineItemSendFailure.VerifiedUser)?
    private var members: [String: RoomMemberProxyProtocol]
    // AGENT-PLATFORM (1.0.4): one answer at a time. The buttons stay enabled while an answer
    // is carried out, and each tap started its own: a second could agree for the next user
    // before the sheet showed them.
    private var isActing = false
    // AGENT-PLATFORM (1.0.4): the sheet was told to go. Closing is final: an answer still being carried out when it
    // was cancelled shows nothing and dismisses nothing more, or it would take down the sheet that replaced this one.
    private var isClosed = false
    
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    private let actionsSubject: PassthroughSubject<ResolveVerifiedUserSendFailureScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<ResolveVerifiedUserSendFailureScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(failure: TimelineItemSendFailure.VerifiedUser,
         resolver: VerifiedUserSendFailureResolver, // AGENT-PLATFORM: was `sendHandle`
         userIndicatorController: UserIndicatorControllerProtocol) {
        iterator = switch failure {
        case .hasUnsignedDevice(let devices): UnsignedDeviceFailureIterator(devices: devices)
        case .changedIdentity(let users): ChangedIdentityFailureIterator(users: users)
        }
        
        self.failure = failure
        self.resolver = resolver
        roomProxy = resolver.roomProxy
        self.userIndicatorController = userIndicatorController
        
        members = Dictionary(uniqueKeysWithValues: roomProxy.membersPublisher.value.map { ($0.userID, $0) })
        
        guard let (userID, failure) = iterator.next() else {
            MXLog.error("There aren't any known users/devices to resolve the failure with.")
            fatalError("There aren't any known users/devices to resolve the failure with.")
        }
        upcoming = iterator.next()
        
        super.init(initialViewState: ResolveVerifiedUserSendFailureScreenViewState(currentFailure: failure,
                                                                                   currentMemberDisplayName: members[userID]?.displayName ?? userID,
                                                                                   isYou: userID == roomProxy.ownUserID,
                                                                                   resendButtonTitle: resolver.resendTitle, // AGENT-PLATFORM (spiral.28)
                                                                                   discardButtonTitle: resolver.discard?.title)) // AGENT-PLATFORM (1.0.5)
    }
    
    // MARK: Public
    
    override func process(viewAction: ResolveVerifiedUserSendFailureScreenViewAction) {
        MXLog.info("View model: received view action: \(viewAction)")
        
        switch viewAction {
        case .resolveAndResend:
            act { await self.resolveAndResend() } // AGENT-PLATFORM: was `Task { await resolveAndResend() }`
        case .resend:
            act { await self.resend() } // AGENT-PLATFORM: was `Task { await resend() }`
        case .discard:
            act { await self.discard() } // AGENT-PLATFORM (1.0.5)
        case .cancel:
            close() // AGENT-PLATFORM (1.0.4): was `actionsSubject.send(.dismiss)`
        }
    }
    
    // AGENT-PLATFORM (1.0.4): the one way the sheet is told to go, once.
    private func close() {
        guard !isClosed else { return }
        isClosed = true
        actionsSubject.send(.dismiss)
    }
    
    // AGENT-PLATFORM (1.0.4): a tap while another answer is carried out, or after the sheet was told to go, is ignored.
    private func act(_ action: @escaping () async -> Void) {
        guard !isClosed else { return }
        guard !isActing else {
            MXLog.info("Ignoring a tap while an answer is being carried out")
            return
        }
        isActing = true
        Task {
            await action()
            isActing = false
        }
    }
    
    private func resolveAndResend() async {
        // AGENT-PLATFORM (Brief 0066 § 5.87): through the resolver — for a
        // send-queue item it ignores/withdraws for the whole failure and
        // resends, exactly as before.
        let result = await resolver.resolve(state.currentFailure, failure, upcoming == nil)
        guard !isClosed else { return } // AGENT-PLATFORM (1.0.4): closed while it was carried out
        
        if case let .failure(error) = result {
            MXLog.error("Failed to resolve send failure: \(error)")
            showFailureIndicator()
            return
        }
        
        if let (userID, failure) = upcoming {
            upcoming = iterator.next()
            state.currentMemberDisplayName = members[userID]?.displayName ?? userID
            state.currentFailure = failure
            state.isYou = userID == roomProxy.ownUserID
        } else {
            close() // AGENT-PLATFORM (1.0.4): was `actionsSubject.send(.dismiss)`
        }
    }
    
    private func resend() async {
        let result = await resolver.resend() // AGENT-PLATFORM: was `sendHandle.resend()`
        guard !isClosed else { return } // AGENT-PLATFORM (1.0.4): closed while it was carried out
        switch result {
        case .success:
            close() // AGENT-PLATFORM (1.0.4): was `actionsSubject.send(.dismiss)`
        case .failure(let error):
            MXLog.error("Failed to resend message: \(error)")
            showFailureIndicator()
        }
    }
    
    // AGENT-PLATFORM (1.0.5): drops what was refused, for a person who won't lower anyone's trust.
    private func discard() async {
        guard let discard = resolver.discard else { return }
        let result = await discard.action()
        guard !isClosed else { return }
        switch result {
        case .success:
            close()
        case .failure(let error):
            MXLog.error("Failed to discard the refused send: \(error)")
            showFailureIndicator()
        }
    }
    
    private static let failureIndicatorIdentifier = "\(ResolveVerifiedUserSendFailureScreenViewModel.self)-Failure"
    
    private func showFailureIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: Self.failureIndicatorIdentifier,
                                                              type: .toast,
                                                              title: L10n.errorUnknown,
                                                              icon: \.close))
    }
}

// MARK: - Iterators

private protocol VerifiedUserSendFailureIterator {
    func next() -> (userID: String, failure: TimelineItemSendFailure.VerifiedUser)?
}

private class UnsignedDeviceFailureIterator: VerifiedUserSendFailureIterator {
    private var iterator: [String: [String]].Iterator
    
    init(devices: [String: [String]]) {
        iterator = devices.makeIterator()
    }
    
    func next() -> (userID: String, failure: TimelineItemSendFailure.VerifiedUser)? {
        guard let nextUserDevices = iterator.next() else { return nil }
        return (nextUserDevices.key, .hasUnsignedDevice(devices: [nextUserDevices.key: nextUserDevices.value]))
    }
}

private class ChangedIdentityFailureIterator: VerifiedUserSendFailureIterator {
    private var iterator: [String].Iterator
    
    init(users: [String]) {
        iterator = users.makeIterator()
    }
    
    func next() -> (userID: String, failure: TimelineItemSendFailure.VerifiedUser)? {
        guard let nextUserID = iterator.next() else { return nil }
        return (nextUserID, .changedIdentity(users: [nextUserID]))
    }
}
