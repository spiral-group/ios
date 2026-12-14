//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-5, DECISIONS 2026-11-30 «The account switcher moves to the Settings tab»):
// the accounts sheet lists every signed-in account with the shown one marked, from its first state, and asks to switch
// only to another account; picking the shown one just closes it.

import Combine
@testable import Spiral
import Testing

@MainActor
struct AccountSwitcherScreenViewModelTests {
    private static let alice = "@alice:spiral.md"
    private static let studio = "@alice.studio:spiral.md"
    private static let bob = "@bob:spiral.md"

    private let shownProfile = CurrentValueSubject<UserProfile, Never>(UserProfile(userID: Self.alice, displayName: "Alice"))
    private let sessions = CurrentValueSubject<[UserSessionDetails], Never>([Self.account(Self.alice, "Alice"),
                                                                             Self.account(Self.studio, "Alice — Studio", unreadCount: 3),
                                                                             Self.account(Self.bob, "Bob")])
    private let viewModel: AccountSwitcherScreenViewModel

    init() {
        viewModel = AccountSwitcherScreenViewModel(shownProfilePublisher: shownProfile.asCurrentValuePublisher(),
                                                   availableSessionsPublisher: sessions.asCurrentValuePublisher())
    }

    @Test("The first state lists every account, most recently shown first, and marks the shown one")
    func listsTheAccounts() {
        let state = viewModel.context.viewState
        #expect(state.accounts.map(\.userID) == [Self.alice, Self.studio, Self.bob])
        #expect(state.shownProfile.id == Self.alice)
        #expect(state.accounts.map(\.unreadCount) == [0, 3, 0])
    }

    @Test("An account signed out leaves the sheet")
    func followsTheAccounts() async throws {
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.accounts)) { $0.map(\.userID) == [Self.alice, Self.bob] }
        sessions.send([Self.account(Self.alice, "Alice"), Self.account(Self.bob, "Bob")])
        try await deferred.fulfill()
    }

    @Test("Picking another account asks to switch to it")
    func pickingAnotherAccountSwitches() async throws {
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .switchAccount(userID: Self.studio) }
        viewModel.context.send(viewAction: .select(userID: Self.studio))
        try await deferred.fulfill()
    }

    @Test("Picking the shown account asks for no switch, only to close")
    func pickingTheShownAccountCloses() async throws {
        let noSwitch = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(300)) {
            if case .switchAccount = $0 { true } else { false }
        }
        let dismiss = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        viewModel.context.send(viewAction: .select(userID: Self.alice))
        try await dismiss.fulfill()
        try await noSwitch.fulfill()
    }

    @Test("Add account starts adding an account")
    func addAccount() async throws {
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .addAccount }
        viewModel.context.send(viewAction: .addAccount)
        try await deferred.fulfill()
    }

    @Test("The Settings tab counts the other accounts' unread messages, not the shown one's")
    func otherAccountsUnreadCount() {
        let accounts = [Self.account(Self.alice, "Alice", unreadCount: 7),
                        Self.account(Self.studio, "Alice — Studio", unreadCount: 3),
                        Self.account(Self.bob, "Bob", unreadCount: 2)]
        #expect(UserSessionDetails.otherAccountsUnreadCount(accounts, shownUserID: Self.alice) == 5)
        #expect(UserSessionDetails.otherAccountsUnreadCount(accounts, shownUserID: Self.bob) == 10)
        #expect(UserSessionDetails.otherAccountsUnreadCount([accounts[0]], shownUserID: Self.alice) == 0)
    }

    private static func account(_ userID: String, _ displayName: String, unreadCount: Int = 0) -> UserSessionDetails {
        UserSessionDetails(userProfile: UserProfile(userID: userID, displayName: displayName),
                           unreadCount: unreadCount,
                           mediaProvider: MediaProviderMock(.init()))
    }
}
