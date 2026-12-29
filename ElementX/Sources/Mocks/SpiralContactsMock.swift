//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation

extension SpiralContacts {
    /// Contacts of an account whose own number stands as given. Nothing is asked of a server or kept.
    static func mock(number state: OwnPhoneNumberState) -> SpiralContacts {
        mock(number: state, lookup: .init(access: .notAsked))
    }
    
    /// - Parameters:
    ///   - state: The account's number.
    ///   - lookup: Who was found, for a screen that shows them.
    ///   - names: The phone book's, by the contact.
    static func mock(number state: OwnPhoneNumberState,
                     lookup lookupState: ContactsLookupState,
                     names: [String: String] = [:]) -> SpiralContacts {
        let number = OwnPhoneNumberServiceMock()
        number.statePublisher = CurrentValueSubject(state).asCurrentValuePublisher()
        number.refreshReturnValue = true
        let links = PhoneLinkServiceMock()
        links.statePublisher = CurrentValueSubject(.idle).asCurrentValuePublisher()
        links.hasPageToContinue = false
        let lookup = ContactsLookupServiceMock()
        lookup.statePublisher = CurrentValueSubject(lookupState).asCurrentValuePublisher()
        lookup.phoneBookChangesPublisher = Empty().eraseToAnyPublisher()
        lookup.namesOfContactsClosure = { contactIDs in names.filter { contactIDs.contains($0.key) } }
        lookup.allowContactsReturnValue = lookupState.access
        return SpiralContacts(number: number, links: links, lookup: lookup, store: ContactMatchStore(userID: "@alice:spiral.md")) { }
    }
}
