//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine

/// Contacts' part in the tab's one search (`CallsScreenViewModel`).
protocol ContactsSearching: AnyObject {
    /// - Parameter query: What is looked for, empty until a letter is typed; nil once the search is closed.
    func search(_ query: String?)
    /// Who answers it now; nil with nothing asked.
    var foundPublisher: CurrentValuePublisher<ContactsFound?, Never> { get }
}

nonisolated struct ContactsFound: Equatable {
    /// From the top, as in Contacts: of the phone book, of the chats, one's own agents.
    var people: [ContactPerson]
    /// The contacts are read, so that nobody is nobody.
    var isKnown: Bool
}

protocol ContactsScreenViewModelProtocol: ContactsSearching {
    var actionsPublisher: AnyPublisher<ContactsScreenViewModelAction, Never> { get }
    var context: ContactsScreenViewModelType.Context { get }
    
    func setTabShown(_ isShown: Bool)
    func setAppInFront(_ isInFront: Bool)
    func setOpenProfile(userID: String?)
    /// Its account goes from the screen.
    func stop()
}
