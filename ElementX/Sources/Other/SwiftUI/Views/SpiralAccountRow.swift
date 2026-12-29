//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SwiftUI

/// The account a sheet is about to delete or sign out, as the account switcher draws it: its avatar, its name and its
/// Matrix ID. Always two lines, so the name arriving after the sheet opens moves nothing: without a name (or before it
/// loads) the handle stands in its place, never a blank line over the ID.
struct SpiralAccountRow: View {
    let account: UserProfile
    let mediaProvider: MediaProviderProtocol?

    /// `nil` without one, or with only spaces.
    var name: String? {
        DeactivateAccountScreenViewState.normalisedName(account.displayName)
    }

    var body: some View {
        ListRow(label: .avatar(title: name ?? DeactivateAccountScreenViewModel.handle(of: account.id),
                               description: account.id,
                               icon: LoadableAvatarImage(url: account.avatarURL,
                                                         name: name,
                                                         contentID: account.id,
                                                         avatarSize: .user(on: .settingsOtherAccount),
                                                         mediaProvider: mediaProvider)),
                kind: .label)
            .environment(\.listRowDescriptionIsIdentifier, true)
    }
}

extension UserProfile {
    /// The message of an alert about to sign this account out. With several accounts on the phone its first line names
    /// the account, as the delete confirmation does; with one, the message stays as it is.
    func signOutAlertMessage(_ message: String, namesAccount: Bool) -> String {
        guard namesAccount else { return message }
        return DeactivateAccountScreenViewModel.accountName(displayName: displayName, userID: id) + "\n\n" + message
    }
}
