//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): the phone book as «Already on Spiral» reads it. Its names stay in the book: they are
// read to be shown, never kept and never sent.
//

import Combine
import Contacts
import SwiftUI

/// What the person lets the app read.
nonisolated enum PhoneBookAccess: Equatable {
    /// The system hasn't asked yet, and will.
    case notAsked
    /// A no, or a restriction: only Settings changes it.
    case denied
    /// The contacts the person chose (iOS 18).
    case limited
    case full
    
    var canRead: Bool {
        self == .limited || self == .full
    }
}

/// A number of a contact, as it is written in the book.
nonisolated struct PhoneBookNumber: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The book's identifier of the contact, this device's own.
    let contactID: String
    let number: String
    
    var description: String {
        "PhoneBookNumber(…)"
    }

    var debugDescription: String {
        description
    }
}

/// A contact, as a call with them needs it.
nonisolated struct PhoneBookContact: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let id: String
    /// `nil` for a contact without one.
    let name: String?
    /// All of them, as they are written.
    var numbers: [String] = []
    
    var description: String {
        "PhoneBookContact(…)"
    }

    var debugDescription: String {
        description
    }
}

nonisolated protocol PhoneBookProtocol: Sendable {
    /// Read each time: it changes in Settings.
    var access: PhoneBookAccess { get }
    
    /// The book, or what the app may read of it, may be another than before. Sent on any thread.
    var changesPublisher: AnyPublisher<Void, Never> { get }
    
    /// Shows the system's question, which it asks once; what came of it.
    func requestAccess() async -> PhoneBookAccess
    
    /// Every number of every contact the app may read.
    func numbers() async throws -> [PhoneBookNumber]
    
    /// The names of these contacts, by their identifier; one that is gone or has no name is left out.
    func names(ofContacts contactIDs: Set<String>) async throws -> [String: String]
    
    /// The contacts iOS finds by this number now, and shows a call with it under. A number written without a country code it reads
    /// as one of the phone's own country. Not async: a ring waits for it.
    func contacts(withNumber number: String) throws -> [PhoneBookContact]
    
    /// The contact's numbers as they are written now; none for one that is gone. Not async either.
    func numbers(ofContact contactID: String) throws -> [String]
}

/// The system's Contacts.
final nonisolated class SystemPhoneBook: PhoneBookProtocol {
    static let shared = SystemPhoneBook()
    
    /// «A thread safe class», by its header; it isn't marked so for Swift.
    private nonisolated(unsafe) let store = CNContactStore()
    
    var access: PhoneBookAccess {
        Self.access(for: CNContactStore.authorizationStatus(for: .contacts))
    }
    
    /// Coming back to the app is one too: the person may have been in Settings, or in Contacts.
    var changesPublisher: AnyPublisher<Void, Never> {
        Publishers.Merge(NotificationCenter.default.publisher(for: .CNContactStoreDidChange),
                         NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification))
            .map { _ in }
            .eraseToAnyPublisher()
    }
    
    func requestAccess() async -> PhoneBookAccess {
        do {
            _ = try await store.requestAccess(for: .contacts)
        } catch {
            // A no is an error here; the status says which.
            MXLog.info("Contacts access not given: \(PhoneLookupLog.kind(of: error))")
        }
        return access
    }
    
    @concurrent
    func numbers() async throws -> [PhoneBookNumber] {
        var numbers: [PhoneBookNumber] = []
        let request = CNContactFetchRequest(keysToFetch: [CNContactPhoneNumbersKey as CNKeyDescriptor])
        try store.enumerateContacts(with: request) { contact, stop in
            numbers += contact.phoneNumbers.map { PhoneBookNumber(contactID: contact.identifier, number: $0.value.stringValue) }
            if Task.isCancelled {
                stop.pointee = true
            }
        }
        try Task.checkCancellation()
        return numbers
    }
    
    @concurrent
    func names(ofContacts contactIDs: Set<String>) async throws -> [String: String] {
        guard !contactIDs.isEmpty else { return [:] }
        let contacts = try store.unifiedContacts(matching: CNContact.predicateForContacts(withIdentifiers: Array(contactIDs)),
                                                 keysToFetch: [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)])
        return contacts.reduce(into: [:]) { names, contact in
            names[contact.identifier] = CNContactFormatter.string(from: contact, style: .fullName)
        }
    }
    
    func contacts(withNumber number: String) throws -> [PhoneBookContact] {
        try store.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: number)),
                                  keysToFetch: [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactPhoneNumbersKey as CNKeyDescriptor])
            .map { PhoneBookContact(id: $0.identifier, name: CNContactFormatter.string(from: $0, style: .fullName), numbers: $0.phoneNumbers.map(\.value.stringValue)) }
    }
    
    func numbers(ofContact contactID: String) throws -> [String] {
        try store.unifiedContacts(matching: CNContact.predicateForContacts(withIdentifiers: [contactID]),
                                  keysToFetch: [CNContactPhoneNumbersKey as CNKeyDescriptor])
            .flatMap { $0.phoneNumbers.map(\.value.stringValue) }
    }
    
    /// An answer newer than this build is a no.
    static func access(for status: CNAuthorizationStatus) -> PhoneBookAccess {
        switch status {
        case .notDetermined: .notAsked
        case .authorized: .full
        case .limited: .limited
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }
}

/// What a log may say of phone lookup: kinds and counts, never a number, a hash, a name or a person.
nonisolated enum PhoneLookupLog {
    /// The error's type and code. Its own words can quote what was read.
    static func kind(of error: Error) -> String {
        "\(type(of: error)) \((error as NSError).code)"
    }
}
