//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SwiftUI

/// The accounts signed in on this phone as list rows, then «Add account» (1.0.4, multi-account iOS-5): each account
/// with its avatar, its name and its Matrix ID, an unread count on those not shown. Settings' card and the accounts
/// sheet on the Settings tab draw these same rows, so they look and order alike. The sheet lists every account and
/// ticks the shown one; Settings lists only the others, as buttons (operator 2026-11-30, concept A «Others only»).
struct AccountSwitcherRows: View {
    /// Where the rows are drawn, for their kind and their accessibility identifiers.
    enum Placement { case settings, sheet }
    
    let placement: Placement
    /// The accounts to list, most recently shown first: every one in the sheet, the others in Settings.
    let accounts: [UserSessionDetails]
    /// The shown account's own profile, fresher than the list's copy made when the sessions last changed.
    let shownProfile: UserProfile
    let onSelect: (String) -> Void
    let onAddAccount: () -> Void

    var body: some View {
        ForEach(accounts, id: \.userID) { account in
            row(account)
        }

        ListRow(label: .default(title: L10n.commonAddAnotherAccount,
                                icon: \.plus),
                kind: .navigationLink(action: onAddAccount))
            .accessibilityIdentifier(placement == .settings ? A11yIdentifiers.settingsScreen.addAccount : A11yIdentifiers.accountSwitcherScreen.addAccount)
    }

    private func row(_ account: UserSessionDetails) -> some View {
        let isShown = account.userID == shownProfile.id
        let profile = isShown ? shownProfile : account.userProfile
        return ListRow(label: .avatar(title: profile.displayName ?? profile.id,
                                      description: profile.displayName != nil ? profile.id : nil,
                                      icon: LoadableAvatarImage(url: profile.avatarURL,
                                                                name: profile.displayName,
                                                                contentID: profile.id,
                                                                avatarSize: .user(on: .settingsOtherAccount),
                                                                mediaProvider: account.mediaProvider)),
                       details: !isShown && account.unreadCount > 0 ? .icon(NotificationCountBadge(count: account.unreadCount)) : nil,
                       // A choice with a tick in the sheet; in Settings, which never lists the shown account, a button.
                       kind: placement == .sheet ? .selection(isSelected: isShown) { onSelect(account.userID) } : .button { onSelect(account.userID) })
                       .accessibilityIdentifier(placement == .settings
                           ? A11yIdentifiers.settingsScreen.otherAccount(account.userID)
                           : A11yIdentifiers.accountSwitcherScreen.account(account.userID))
    }
}

extension UserSessionDetails {
    /// The unread count the Settings tab shows: the other accounts' (each as its own Chats tab counts it), summed.
    static func otherAccountsUnreadCount(_ accounts: [UserSessionDetails], shownUserID: String) -> Int {
        accounts.filter { $0.userID != shownUserID }.map(\.unreadCount).reduce(0, +)
    }
}
