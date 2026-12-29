//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

enum ContactsScreenViewModelAction: Equatable {
    /// Calls the direct chat they are both in. `name` is the person's as the row has it, for the question before a second call.
    case call(roomID: String, isVoiceCall: Bool, name: String)
    case openChat(roomID: String)
    case openProfile(userID: String)
    /// To Settings → Phone number.
    case addNumber
    /// To the app's page in the system's Settings, where alone a «no» changes, and where more contacts are chosen.
    case openSystemSettings
    /// To «Invite to Spiral».
    case invite
}

struct ContactsScreenViewState: BindableState {
    var content = ContactsScreenContent.loading
    /// Whose profile is open beside the list; nobody's in one column.
    var openProfileUserID: String?
    /// The person asked for the contacts to be checked, and it goes on.
    var isRefreshing = false
    /// A call button is on its way to the chat, and it takes a moment.
    var isStartingChat = false
    var bindings = ContactsScreenViewStateBindings()
    
    var sections: ContactsSections? {
        if case .people(let sections) = content { sections } else { nil }
    }
}

struct ContactsScreenViewStateBindings {
    /// Whom to ask about before a new chat with them is made.
    var personToInvite: UserToInvite?
    var alertInfo: AlertInfo<ContactsScreenAlertType>?
}

enum ContactsScreenAlertType: Hashable {
    case chatNotStarted
}

enum ContactsScreenViewAction {
    /// Contacts is the half shown.
    case appeared
    case disappeared
    /// The card's one button.
    case useCard(ContactsCard)
    /// Pulled down, or «Retry».
    case refresh
    /// More contacts for the app to read, in the system's Settings.
    case chooseContacts
    case invite
    /// Their row is in sight.
    case seen(userID: String)
    case openProfile(userID: String)
    /// `byFinger` is false for one chosen by its name with VoiceOver: no finger to miss.
    case call(userID: String, isVoiceCall: Bool, byFinger: Bool)
    /// Yes to a new chat.
    case createChat
    /// Cancel, while a chat is being found or made.
    case cancelCall
}
