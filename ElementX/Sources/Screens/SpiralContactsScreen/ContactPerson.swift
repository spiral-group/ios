//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK

/// A row of Contacts: somebody of the phone book, of the chats, or one's own agent.
nonisolated struct ContactPerson: Identifiable, Equatable {
    enum Kind {
        case person
        /// The personal assistant.
        case assistant
        /// Another agent of one's own. Its row says so, or it looks like a person.
        case agent
    }
    
    let userID: String
    /// The phone book's for its people, else what they call themselves; nil without one, and their handle shows.
    let name: String?
    /// What they call themselves, for the search, also when `name` is the book's.
    let ownName: String?
    /// Their picture on Spiral, not the phone book's.
    let avatarURL: URL?
    var kind = Kind.person
    
    var id: String {
        userID
    }
    
    /// `@olena` for `@olena:spiral.md`, as there is one server.
    var handle: String {
        "@" + userID.drop { $0 == "@" }.prefix { $0 != ":" }
    }
    
    var title: String {
        name ?? handle
    }
    
    /// By what the phone book calls them, by what they call themselves, and by their handle, compared as the calls' names are.
    func answers(to query: String) -> Bool {
        spiralNameAnswers(query: query, names: [name, ownName, handle].compactMap(\.self))
    }
}

/// Everyone Contacts can show. A person is in one list only: the phone book's, or else the chats'.
nonisolated struct ContactLists: Equatable {
    /// The phone book's people on Spiral; nil until their names are read, and empty only when nobody is matched.
    var found: [ContactPerson]?
    /// Who the person has a direct chat with.
    var chats = [ContactPerson]()
    /// One's own; empty also while they aren't read.
    var assistants = [ContactPerson]()
    /// The chats were read, so that none is none.
    var areChatsKnown = false
}

nonisolated extension [ContactPerson] {
    /// As the person's language sorts names. The ID settles two of one name, so that rows keep their places.
    func sortedByName() -> [ContactPerson] {
        map { (person: $0, key: $0.name ?? String($0.handle.dropFirst())) }
            .sorted {
                switch $0.key.localizedStandardCompare($1.key) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: $0.person.userID < $1.person.userID
                }
            }
            .map(\.person)
    }
}

// Whom one knows is private.
nonisolated extension ContactPerson: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "ContactPerson(…)"
    }
    
    var debugDescription: String {
        description
    }
}

nonisolated extension ContactLists: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "ContactLists(\(found?.count ?? 0) found, \(chats.count) chats, \(assistants.count) assistants)"
    }
    
    var debugDescription: String {
        description
    }
}
