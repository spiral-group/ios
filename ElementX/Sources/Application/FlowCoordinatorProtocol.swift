//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

// AGENT-PLATFORM (Brief 0067): `ElementCallService` → `CallKitService` — the one call stack.

protocol FlowCoordinatorProtocol {
    func start(animated: Bool)
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool)
    func clearRoute(animated: Bool)
}

extension FlowCoordinatorProtocol {
    func start() {
        start(animated: true)
    }
}

/// Core parameters that are shared across the main flows for easy dependency injection.
///
/// Please do **not** pass this type directly to screen coordinators/view models.
struct CommonFlowParameters {
    /// The session of the account this flow tree belongs to. It never changes, even when another account becomes active.
    let userSession: UserSessionProtocol
    /// Every signed in account, most recently active first, so the first one is `userSession`'s.
    let availableSessionsPublisher: CurrentValuePublisher<[UserSessionDetails], Never>
    let bugReportService: BugReportServiceProtocol
    let callKitService: CallKitServiceProtocol
    let timelineControllerFactory: TimelineControllerFactoryProtocol
    let emojiProvider: EmojiProviderProtocol
    let linkMetadataProvider: LinkMetadataProviderProtocol
    let appMediator: AppMediatorProtocol
    let analytics: AnalyticsServiceProtocol
    let userIndicatorController: UserIndicatorControllerProtocol
    let stateMachineFactory: StateMachineFactoryProtocol
    /// AGENT-PLATFORM (1.0.4 R1, review round 5): signs out the account whose Spiral account the server deleted, by its
    /// ID, through the session manager. Held by the root, so it outlives the flow that asked (replaced by an account
    /// switch) and the session object (rebuilt by clearing the caches) while `DELETE /me` is out.
    let signOutDeletedAccount: @MainActor (_ userID: String) -> Void
    /// AGENT-PLATFORM (1.0.5, Q9 review): marks an account's deletion as on its way, or failed, through the session
    /// manager (`setRemovalExpected`), so the server ending its session first isn't told as «Device removed».
    var setRemovalExpected: @MainActor (_ expected: Bool, _ userID: String) -> Void = { _, _ in }
    /// AGENT-PLATFORM (1.0.5): whether the phone holds several accounts, so that a sign-out says which one it signs out.
    /// It asks for the stored ones: right after a launch `availableSessionsPublisher` misses those not restored yet.
    var hasSeveralAccounts: @MainActor () -> Bool = { false }
    /// AGENT-PLATFORM (1.0.5, Brief 0088): takes the way back from the page that confirms a phone number to the account it is for.
    var phoneLinkReturned: @MainActor (PhoneLinkReturn) -> Void = { _ in }
    
    var windowManager: WindowManagerProtocol {
        appMediator.windowManager
    }
    
    var ongoingCallRoomIDPublisher: CurrentValuePublisher<String?, Never> {
        callKitService.ongoingCallRoomIDPublisher
    }
}
