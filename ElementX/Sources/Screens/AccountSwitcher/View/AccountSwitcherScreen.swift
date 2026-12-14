//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SwiftUI

/// The accounts on this phone, as a half-height sheet over the tabs (1.0.4, multi-account iOS-5): the long press on the
/// Settings tab opens it. The rows are Settings' own.
struct AccountSwitcherScreen: View {
    @Bindable var context: AccountSwitcherScreenViewModelType.Context

    var body: some View {
        ElementNavigationStack {
            Form {
                Section {
                    AccountSwitcherRows(placement: .sheet,
                                        accounts: context.viewState.accounts,
                                        shownProfile: context.viewState.shownProfile) { userID in
                        context.send(viewAction: .select(userID: userID))
                    } onAddAccount: {
                        context.send(viewAction: .addAccount)
                    }
                }
            }
            .compoundList()
            .navigationTitle(UntranslatedL10n.screenAccountSwitcherTitle)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Previews

struct AccountSwitcherScreen_Previews: PreviewProvider, TestablePreview {
    static let twoAccountsViewModel = makeViewModel(otherAccounts: [studioAccount])
    static let threeAccountsViewModel = makeViewModel(otherAccounts: [studioAccount, bobAccount])

    static var previews: some View {
        AccountSwitcherScreen(context: twoAccountsViewModel.context)
            .previewDisplayName("Two accounts")

        AccountSwitcherScreen(context: threeAccountsViewModel.context)
            .previewDisplayName("Three accounts")
    }

    static func makeViewModel(otherAccounts: [UserSessionDetails]) -> AccountSwitcherScreenViewModel {
        let shown = UserSessionDetails(userProfile: UserProfile(userID: "@alice:\(SpiralLink.serverName)", displayName: "Alice Liddell"),
                                       unreadCount: 0,
                                       mediaProvider: MediaProviderMock(.init()))
        return AccountSwitcherScreenViewModel(shownProfilePublisher: .init(shown.userProfile),
                                              availableSessionsPublisher: .init([shown] + otherAccounts))
    }

    static let studioAccount = UserSessionDetails(userProfile: UserProfile(userID: "@alice.studio:\(SpiralLink.serverName)", displayName: "Alice — Studio"),
                                                  unreadCount: 3,
                                                  mediaProvider: MediaProviderMock(.init()))
    static let bobAccount = UserSessionDetails(userProfile: UserProfile(userID: "@bob:\(SpiralLink.serverName)", displayName: "Bob"),
                                               unreadCount: 0,
                                               mediaProvider: MediaProviderMock(.init()))
}
