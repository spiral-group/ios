//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): a session's contacts: the account's own number and its page, and who of the phone book
// is on Spiral.
//

import Foundation
import MatrixRustSDK

final class SpiralContacts {
    let number: OwnPhoneNumberServiceProtocol
    /// Adding and changing the number.
    let links: PhoneLinkServiceProtocol
    let lookup: ContactsLookupServiceProtocol
    
    private let store: ContactMatchStore
    private let endServices: () -> Void
    private var hasReadNumber = false
    
    convenience init(clientProxy: ClientProxyProtocol,
                     agentPlatformService: AgentPlatformServiceProtocol,
                     phoneBook: PhoneBookProtocol = SystemPhoneBook.shared,
                     files: ContactMatchFiles = .shared) {
        let store = ContactMatchStore(userID: clientProxy.userID, files: files)
        let number = OwnPhoneNumberService(store: store) { await agentPlatformService.phoneLookupAnswer(to: $0) }
        let lookup = ContactsLookupService(number: number,
                                           phoneBook: phoneBook,
                                           normalizer: PhoneNumberNormalizer(),
                                           store: store,
                                           lookUp: { await agentPlatformService.phoneLookupAnswer(to: .lookup(hashes: $0)) },
                                           readProfile: { await clientProxy.spiralContactProfile(for: $0) })
        let links = PhoneLinkService(number: number,
                                     store: store,
                                     createLink: { await agentPlatformService.createPhoneLink() },
                                     complete: { await agentPlatformService.completePhone(code: $0) })
        self.init(number: number, links: links, lookup: lookup, store: store) {
            number.end()
            links.end()
            lookup.end()
        }
    }
    
    init(number: OwnPhoneNumberServiceProtocol,
         links: PhoneLinkServiceProtocol,
         lookup: ContactsLookupServiceProtocol,
         store: ContactMatchStore,
         endServices: @escaping () -> Void) {
        self.number = number
        self.links = links
        self.lookup = lookup
        self.store = store
        self.endServices = endServices
    }
    
    /// The session is on screen: its number is read once, so that its row is in Settings before the person first looks there.
    func sessionShown() {
        guard !hasReadNumber else { return }
        hasReadNumber = true
        Task { hasReadNumber = await number.refresh() }
    }
    
    /// The account is being signed out, or its token was refused: everything kept goes at once, and nothing is written after.
    func signOut() {
        endServices()
        store.end(removing: true)
    }
    
    /// The account's caches are cleared and its session replaced: who was found is one of them, and is found again when
    /// Contacts is opened. What the person agreed to stays.
    func clearCache() {
        endServices()
        store.forgetThePhoneBook()
        store.end(removing: false)
    }
}
