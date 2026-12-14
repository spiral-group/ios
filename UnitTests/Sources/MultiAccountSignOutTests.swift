//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-2, row 23 of DESIGNS/multi-account-ios.md): signing out of one account
// clears only what is that account's. Its CallKit Recents routing goes; the other account's stays, so a Recents
// redial of the other account's call still finds its room. (Its push row and its lock-screen attempts are per account
// already: `UserSessionManagerTests.logoutOneAccount`, `ApprovalAttemptStoreTests.signingOutForgetsOnlyThatAccountsAttempts`.)

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
struct MultiAccountSignOutTests {
    private static let alice = "@alice:spiral.md"
    private static let bob = "@bob:spiral.md"
    private static let carol = "@carol:spiral.md"
    private static let unownedKey = "callKitRoomIDsByHandle"

    private let userSessionStore = UserSessionStoreMock()
    private let appSettings = AppSettings.volatile()
    private let recents = IsolatedRecents()
    private let defaults: UserDefaults
    private var roomRouting: CallKitRoomRouting {
        recents.routing
    }

    init() throws {
        defaults = try #require(recents.defaults)
    }

    @Test("Signing out of one account forgets its Recents routing and keeps the other account's")
    func signingOutOfOneAccountKeepsTheOtherAccountsRecents() async {
        let aliceHandle = "@caller-a:spiral.md"
        let bobHandle = "@caller-b:spiral.md"
        let manager = makeManager()
        manager.addNewSession(UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.alice)))))
        manager.addNewSession(UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.bob)))))
        roomRouting.store(roomID: "!alice-call:spiral.md", for: aliceHandle, userID: Self.alice)
        roomRouting.store(roomID: "!bob-call:spiral.md", for: bobHandle, userID: Self.bob)

        await manager.logout(userID: Self.alice)

        #expect(roomRouting.entries(for: aliceHandle).isEmpty)
        #expect(roomRouting.entries(for: bobHandle).map(\.roomID) == ["!bob-call:spiral.md"])
        #expect(manager.userIDs == [Self.bob])
    }

    // MARK: - The table before 1.0.4

    @Test("The Recents routing 1.0.3 kept becomes its writer's when that account restores")
    func theTableBeforeAccountsBecomesTheRestoredAccounts() {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        roomRouting.assignUnownedEntries(toWriter: Self.alice)
        
        roomRouting.adoptUnownedEntries(userID: Self.alice)
        
        #expect(roomRouting.entries(for: "@caller:spiral.md").map(\.roomID) == ["!old-call:spiral.md"])
        #expect(defaults.object(forKey: Self.unownedKey) == nil, "rewritten, never read again")
        roomRouting.clear(userID: Self.alice)
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty, "it went with the account")
    }
    
    @Test("The table before is adopted once: again, or by a second account restoring, it adds nothing")
    func theTableBeforeIsAdoptedOnce() {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        roomRouting.assignUnownedEntries(toWriter: Self.alice)
        roomRouting.adoptUnownedEntries(userID: Self.alice)
        
        roomRouting.adoptUnownedEntries(userID: Self.alice)
        roomRouting.adoptUnownedEntries(userID: Self.bob)
        
        roomRouting.clear(userID: Self.alice)
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty, "Bob got none of it")
    }
    
    @Test("An entry the account already has wins over the table before")
    func anExistingEntryWinsOverTheTableBefore() {
        roomRouting.store(roomID: "!new-call:spiral.md", for: "@caller:spiral.md", userID: Self.alice)
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md", "@other:spiral.md": "!other-call:spiral.md"], forKey: Self.unownedKey)
        roomRouting.assignUnownedEntries(toWriter: Self.alice)
        
        roomRouting.adoptUnownedEntries(userID: Self.alice)
        
        #expect(roomRouting.entries(for: "@caller:spiral.md").map(\.roomID) == ["!new-call:spiral.md"])
        #expect(roomRouting.entries(for: "@other:spiral.md").map(\.roomID) == ["!other-call:spiral.md"])
    }
    
    @Test("The writer is the account 1.0.3 had live: the only one, or the one selected last when no other shares its date")
    func theWriterIsTheAccountLiveBefore() {
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UserSessionManager.accountLiveBeforeAccounts([(Self.alice, nil)]) == Self.alice)
        #expect(UserSessionManager.accountLiveBeforeAccounts([(Self.bob, earlier), (Self.alice, later)]) == Self.alice)
        #expect(UserSessionManager.accountLiveBeforeAccounts([(Self.bob, nil), (Self.alice, later)]) == Self.alice)
        #expect(UserSessionManager.accountLiveBeforeAccounts([(Self.bob, later), (Self.alice, later)]) == nil, "a tie")
        #expect(UserSessionManager.accountLiveBeforeAccounts([(Self.bob, nil), (Self.alice, nil)]) == nil, "no dates")
        #expect(UserSessionManager.accountLiveBeforeAccounts([]) == nil)
    }
    
    @Test("The writer's restore fails: another account restoring adopts none of the table before, which goes")
    func theWritersFailedRestoreLeavesTheTableToNoOne() async {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        selectAliceLast()
        userSessionStore.restoreUserSessionUserIDClosure = { userID in
            userID == Self.alice
                ? .failure(.failedRestoringLogin)
                : .success(UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: userID)))))
        }
        let manager = makeManager(userIDs: [Self.alice, Self.bob])
        let adoption = adoptingOnRestore(manager)
        
        await manager.restoreSessions()
        adoption.cancel()
        
        #expect(manager.userIDs == [Self.bob])
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty, "Bob may not be in Alice's rooms")
        #expect(defaults.object(forKey: Self.unownedKey) == nil)
    }
    
    @Test("Another account restoring first adopts nothing; the writer restoring later adopts the table before")
    func theWriterRestoringLaterAdoptsTheTableBefore() {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        selectAliceLast()
        _ = makeManager(userIDs: [Self.alice, Self.bob])
        
        roomRouting.adoptUnownedEntries(userID: Self.bob)
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty)
        #expect(defaults.object(forKey: Self.unownedKey) != nil, "kept for Alice")
        roomRouting.adoptUnownedEntries(userID: Self.alice)
        
        #expect(roomRouting.entries(for: "@caller:spiral.md").map(\.userID) == [Self.alice])
        #expect(defaults.object(forKey: Self.unownedKey) == nil)
    }
    
    @Test("The writer is named once: a later launch, after another account was selected, keeps it")
    func aLaterLaunchKeepsTheNamedWriter() {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        selectAliceLast()
        _ = makeManager(userIDs: [Self.alice, Self.bob])
        appSettings.userSettings(for: Self.bob).account.lastSelectedDate = Date(timeIntervalSince1970: 1_900_000_000)
        
        _ = makeManager(userIDs: [Self.alice, Self.bob])
        roomRouting.adoptUnownedEntries(userID: Self.bob)
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty, "Bob, selected last now, didn't write it")
        roomRouting.adoptUnownedEntries(userID: Self.alice)
        
        #expect(roomRouting.entries(for: "@caller:spiral.md").map(\.userID) == [Self.alice])
    }
    
    @Test("The writer signing out before adopting it takes the table before with it")
    func theWriterSigningOutForgetsTheTableBefore() async {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        selectAliceLast()
        let manager = makeManager(userIDs: [Self.alice, Self.bob])
        manager.addNewSession(UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.alice)))))
        
        await manager.logout(userID: Self.alice)
        roomRouting.adoptUnownedEntries(userID: Self.bob)
        
        #expect(defaults.object(forKey: Self.unownedKey) == nil)
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty)
    }
    
    @Test("A writer that can't be told (several accounts, no dates) leaves the table to no one")
    func anUnknownWriterForgetsTheTableBefore() {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        
        _ = makeManager(userIDs: [Self.alice, Self.bob])
        roomRouting.adoptUnownedEntries(userID: Self.alice)
        
        #expect(defaults.object(forKey: Self.unownedKey) == nil)
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty)
    }
    
    @Test("The only account failing to restore takes the table before with it, so no account signing in later adopts it")
    func aFailedRestoreForgetsTheTableBefore() async {
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        userSessionStore.restoreUserSessionUserIDReturnValue = .failure(.failedRestoringLogin)
        let manager = makeManager(userIDs: [Self.alice])
        
        await manager.restoreSessions()
        roomRouting.adoptUnownedEntries(userID: Self.carol)
        
        #expect(manager.userIDs.isEmpty)
        #expect(defaults.object(forKey: Self.unownedKey) == nil)
        #expect(roomRouting.entries(for: "@caller:spiral.md").isEmpty, "Carol, signing in next, got none of it")
    }
    
    @Test("Clearing every account also forgets the table before")
    func clearingAllForgetsTheTableBefore() {
        roomRouting.store(roomID: "!alice-call:spiral.md", for: "@caller-a:spiral.md", userID: Self.alice)
        defaults.set(["@caller:spiral.md": "!old-call:spiral.md"], forKey: Self.unownedKey)
        
        roomRouting.clearAll()
        
        #expect(roomRouting.entries(for: "@caller-a:spiral.md").isEmpty)
        #expect(defaults.object(forKey: Self.unownedKey) == nil)
    }
    
    /// Alice was the account selected last before 1.0.4, so 1.0.3 had her live.
    private func selectAliceLast() {
        appSettings.userSettings(for: Self.bob).account.lastSelectedDate = Date(timeIntervalSince1970: 1_700_000_000)
        appSettings.userSettings(for: Self.alice).account.lastSelectedDate = Date(timeIntervalSince1970: 1_800_000_000)
    }
    
    /// As the app does: an account restored adopts the table (`AppCoordinator.observeUserSessionChanges`).
    private func adoptingOnRestore(_ manager: UserSessionManager) -> AnyCancellable {
        let routing = roomRouting
        return manager.callbacksPublisher.sink { callback in
            if case .didRestoreSession(let userID) = callback {
                routing.adoptUnownedEntries(userID: userID)
            }
        }
    }
    
    // MARK: - Helpers

    private func makeManager(userIDs: [String] = []) -> UserSessionManager {
        userSessionStore.userIDs = userIDs
        return UserSessionManager(userSessionStore: userSessionStore,
                                  appSettings: appSettings,
                                  notificationManager: NotificationManagerMock(),
                                  liveLocationManager: LiveLocationManagerMock(),
                                  userSessionMigrator: UserSessionMigratorMock(.init()),
                                  signposter: Signposter(),
                                  // AGENT-PLATFORM (1.0.4): the test's own, so a logout never deletes the test host's
                                  // file nor keeps an account from writing for the rest of the run.
                                  spiralAppPrivateStore: SpiralAppPrivateStore(directory: FileManager.default.temporaryDirectory
                                      .appending(path: "spiral-private-\(UUID().uuidString)", directoryHint: .isDirectory)),
                                  callKitRoomRouting: roomRouting)
    }
}
