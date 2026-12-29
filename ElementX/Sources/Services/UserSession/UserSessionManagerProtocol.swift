//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK

enum UserSessionManagerCallback: Equatable {
    /// An account's session was restored and is now live.
    case didRestoreSession(userID: String)
    /// An account with a live session was selected and is now the active one.
    case didSelectAccount(userID: String, animated: Bool)
    /// AGENT-PLATFORM (1.0.3): an account with a live session is about to be logged out, whoever asked (the user, the
    /// server, a forgotten PIN). Sent before its session stops or its data goes, so a flow showing it can stop first.
    case willRemoveAccount(userID: String)
    /// An account was removed along with all of its data, with an error when the user didn't ask for it.
    case didRemoveAccount(userID: String, error: UserSessionManagerError?)
}

enum UserSessionManagerError: Error, Equatable {
    /// The server logged the account out.
    case remoteLogout(UserSessionDetails)
    /// The account's session couldn't be restored.
    case failedRestoringSession
    
    /// AGENT-PLATFORM (1.0.4): whether the server logged the account out, now that the case carries its details.
    var isRemoteLogout: Bool {
        if case .remoteLogout = self { true } else { false }
    }
}

// sourcery: AutoMockable
protocol UserSessionManagerProtocol: AnyObject {
    /// Every signed in account, most recently active first. Known before any session is live, so use it to count accounts.
    var userIDs: [String] { get }
    /// The live sessions, in the same order as `userIDs`, republished when one of their profiles or unread counts changes.
    var sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never> { get }
    /// The session of the account whose UI is on screen.
    var activeSession: UserSessionProtocol? { get }
    /// The changes made to the accounts, such as an account being removed.
    var callbacksPublisher: AnyPublisher<UserSessionManagerCallback, Never> { get }
    /// The delegate that stores changes to a client's session, such as refreshed tokens.
    var clientSessionDelegate: ClientSessionDelegate { get }
    
    func session(for userID: String) -> UserSessionProtocol?
    
    // MARK: - Lifecycle
    
    /// Restores every account that isn't live, or whose caches were cleared, most recently selected first and one after the other.
    ///
    /// Each session is migrated, added, reported with `didRestoreSession`, then resumed if the services are running.
    /// An account that fails is removed (the store deletes its data).
    /// AGENT-PLATFORM (1.0.4, multi-account Q9): every account, with no developer flag limiting it to one.
    func restoreSessions() async
    /// Clears an account's caches, then restores it to replace its session
    ///
    /// The session will be reported as ready with `didRestoreSession`.
    func clearCaches(userID: String) async
    /// Creates the session of an account that has just signed in, and stores its credentials.
    ///
    /// The session isn't registered: add it with `addNewSession` once it's ready to be used.
    func userSession(for client: ClientProtocol, sessionDirectories: SessionDirectories, passphrase: Data) async -> Result<UserSessionProtocol, UserSessionStoreError>
    /// Registers the session of an account that has just signed in, making a new account the active one.
    /// The session is resumed if the services are running.
    func addNewSession(_ userSession: UserSessionProtocol)
    /// AGENT-PLATFORM (1.0.4, lane U): registers the session of an account signed in by a flow a route left, behind
    /// `userID`, which stays the active account, or as the active account when `userID` is `nil` (the account in front
    /// is signing out). Either way it isn't shown yet, so it reports away before its sync starts.
    func addSessionBehind(_ userSession: UserSessionProtocol, keepingInFront userID: String?)
    /// AGENT-PLATFORM (1.0.4, lane U): reserves an account's sign-in from its already-signed-in check to its
    /// registration, so two flows can't both sign in the same account. `false` when the account is signed in, or its
    /// sign-in is reserved already.
    func reserveSignIn(userID: String) -> Bool
    /// AGENT-PLATFORM (1.0.4, lane U): ends a reservation whose sign-in won't be registered (a failed setup).
    func releaseSignIn(userID: String)
    /// AGENT-PLATFORM (1.0.4, lane U): a completed sign-in nothing will register (its flow gone, or in a state that takes
    /// no sign-in): logged out of the server, its stored credentials and data deleted, then its reservation ended.
    func discardSignIn(_ userSession: UserSessionProtocol) async
    /// Makes an account with a live session the active one, reported with `didSelectAccount`.
    ///
    /// Callers must check the account has a live session first, wait for `didRestoreSession` when it doesn't.
    func selectAccount(userID: String, animated: Bool)
    /// Logs an account out of the server, then removes it.
    func logout(userID: String) async
    /// AGENT-PLATFORM (1.0.5): signs out an account as the person asked. When the server doesn't answer, `leavesAnyway` asks
    /// them before anything is stopped or deleted: `true` goes on as `logout(userID:)`, `false` keeps the account as it is.
    func signOut(userID: String, leavesAnyway: @escaping @MainActor @Sendable () async -> Bool) async
    /// AGENT-PLATFORM (1.0.5, Q9 review): marks an account whose removal the person asked for and is on its way (the
    /// deletion of the account, before its request), or clears the mark when it failed. The server ends the session
    /// first, so an auth error meanwhile removes the account as asked for (`error: nil`), not as a remote logout.
    func setRemovalExpected(_ expected: Bool, userID: String)
    /// Logs out every account.
    func logoutAll() async
    /// Deletes every account's credentials and data.
    func reset()
    
    // MARK: - Services
    
    /// Whether any live session is still running a search backfill.
    var isSearchBackfillRunning: Bool { get }
    
    /// Resumes every live session's services, and those of the sessions restored while they're running.
    func resumeServices() async
    /// Pauses every live session's services.
    func pauseServices() async
    func configurePresence(_ presence: ClientProxyPresence, sendImmediately: Bool) async
    func startSearchBackfill(strategy: SearchBackfillStrategy)
    func stopSearchBackfill()
}

extension UserSessionManagerProtocol {
    /// AGENT-PLATFORM (1.0.5): the app comes to the foreground, so the accounts behind the shown one sync as away again
    /// after a background refresh made every sync say offline. Queued, not waited for, as a presence still on its way would
    /// hold up the resume: a sync that starts first may say offline once more. The shown one's `PresenceService` sends its own.
    func restoreHiddenAccountsSyncPresence() {
        for userSession in sessionsPublisher.value where userSession.clientProxy.userID != activeSession?.clientProxy.userID {
            let away = PresenceService.awayPresence(sharePresence: userSession.userSettings.account.sharePresence)
            userSession.presenceLane.restoreSyncPresence(orElse: away)
        }
    }
}
