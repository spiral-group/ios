//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): what is kept of an account's contacts, and when it goes.
//

import CryptoKit
import Foundation
@testable import Spiral
import Testing

struct ContactMatchStoreTests {
    private let storage = TemporaryContactMatchFiles()
    private let alice = "@alice:spiral.md"
    private let bob = "@bob:spiral.md"
    private let olena = ContactMatch(id: "1", contactID: "contact-olena", number: "+380501234567", userID: "@olena:spiral.md")
    
    @Test
    func whatIsKeptIsThereAfterARelaunch() throws {
        let store = ContactMatchStore(userID: alice, files: storage.files)
        #expect(try store.contacts() == StoredContacts())
        let isWritten = store.update { [olena] in
            $0.matches = [olena]
            $0.cursor = "cursor"
            $0.memory = "memory"
            $0.isPrivacyNoteAccepted = true
        }
        #expect(isWritten)
        
        let relaunched = try ContactMatchStore(userID: alice, files: storage.files).contacts()
        #expect(relaunched.matches == [olena])
        #expect(relaunched.cursor == "cursor")
        #expect(relaunched.memory == "memory")
        #expect(relaunched.isPrivacyNoteAccepted)
        #expect(try ContactMatchStore(userID: bob, files: storage.files).contacts() == StoredContacts(), "each account has its own")
    }
    
    @Test
    func theFileSaysNothingAndStaysOutOfBackups() throws {
        ContactMatchStore(userID: alice, files: storage.files).update { [olena] in
            $0.matches = [olena]
            $0.cursor = "PD9EcajCnThpdwiiNjxGkgkJyMIqwHd5U8ac2CqT8Wk"
        }
        
        let name = try #require(storage.names.first)
        #expect(storage.names.count == 1)
        #expect(!name.contains("alice"))
        let sealed = try String(decoding: Data(contentsOf: storage.directory.appending(path: name)), as: UTF8.self)
        for secret in ["380501234567", "olena", "PD9E", "matches"] {
            #expect(!sealed.contains(secret))
        }
        #expect(try storage.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // Readable for a call that comes to a locked phone, never before its first unlock nor on another device.
        #expect(storage.keyAccessibilities == [kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String])
        // The simulator reports no protection for a file, so what is asked for.
        #expect(ContactMatchFiles.writingOptions == [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    
    @Test
    func whatCannotBeOpenedIsRemovedAndFilledAgain() throws {
        ContactMatchStore(userID: alice, files: storage.files).update { [olena] in $0.matches = [olena] }
        let file = try storage.directory.appending(path: #require(storage.names.first))
        try Data("noise".utf8).write(to: file)
        
        let store = ContactMatchStore(userID: alice, files: storage.files)
        #expect(try store.contacts() == StoredContacts())
        #expect(storage.names.isEmpty)
        let isWritten = store.update { [olena] in $0.matches = [olena] }
        #expect(isWritten)
        #expect(try ContactMatchStore(userID: alice, files: storage.files).contacts().matches == [olena])
    }
    
    /// Before the phone's first unlock, say. A file without the right to read it stands for it.
    @Test
    func whatCannotBeReadNowStays() throws {
        ContactMatchStore(userID: alice, files: storage.files).update { [olena] in $0.matches = [olena] }
        let path = try storage.directory.appending(path: #require(storage.names.first)).path()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        
        let store = ContactMatchStore(userID: alice, files: storage.files)
        #expect(throws: ContactMatchFiles.Failure.self) { try store.contacts() }
        let isWritten = store.update { $0.matches = [] }
        #expect(!isWritten)
        storage.files.retainOnly(userIDs: [])
        #expect(storage.names.count == 1, "the accounts couldn't be read either")
        
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try store.contacts().matches == [olena])
    }
    
    @Test
    func whatWasToBeForgottenWhileItCouldNotBeReadIsForgottenOnceItCan() throws {
        ContactMatchStore(userID: alice, files: storage.files).update { [olena] in
            $0.matches = [olena]
            $0.isPrivacyNoteAccepted = true
        }
        let path = try storage.directory.appending(path: #require(storage.names.first)).path()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let store = ContactMatchStore(userID: alice, files: storage.files)
        store.forgetThePhoneBook()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        
        #expect(try store.contacts().matches.isEmpty)
        let relaunched = try ContactMatchStore(userID: alice, files: storage.files).contacts()
        #expect(relaunched.matches.isEmpty)
        #expect(relaunched.isPrivacyNoteAccepted)
    }
    
    @Test
    func forgettingThePhoneBookKeepsWhatIsTheAccounts() throws {
        let store = ContactMatchStore(userID: alice, files: storage.files)
        let number = StoredContacts.OwnNumber(isAvailable: true, isAdded: false, canLookUp: false, isReconfirmNeeded: true)
        store.update { [olena] in
            $0 = StoredContacts(matches: [olena], cursor: "cursor", memory: "memory", lastRoundEnd: .askedAboutAll, isPrivacyNoteAccepted: true, ownNumber: number)
        }
        let generation = store.generation
        
        store.forgetThePhoneBook()
        
        #expect(try ContactMatchStore(userID: alice, files: storage.files).contacts() == StoredContacts(isPrivacyNoteAccepted: true, ownNumber: number))
        let isWritten = store.update(generation: generation) { [olena] in $0.matches = [olena] }
        #expect(!isWritten, "a round begun before writes nothing")
        #expect(try store.contacts().matches.isEmpty)
    }
    
    @Test
    func aSignOutTakesTheFileAndTheKeyAndNothingComesBack() throws {
        let store = ContactMatchStore(userID: alice, files: storage.files)
        store.update { [olena] in $0.matches = [olena] }
        let file = try storage.directory.appending(path: #require(storage.names.first))
        let sealed = try Data(contentsOf: file)
        
        store.end(removing: true)
        
        #expect(storage.names.isEmpty)
        let isWritten = store.update { [olena] in $0.matches = [olena] }
        #expect(!isWritten)
        #expect(storage.names.isEmpty)
        #expect(try store.contacts() == StoredContacts())
        // The file as a copy would have it: its key is gone.
        try sealed.write(to: file)
        #expect(try ContactMatchStore(userID: alice, files: storage.files).contacts() == StoredContacts())
    }
    
    @Test
    func onlyTheAccountsSignedInAreKept() throws {
        for userID in [alice, bob] {
            ContactMatchStore(userID: userID, files: storage.files).update { [olena] in $0.matches = [olena] }
        }
        
        storage.files.retainOnly(userIDs: [bob])
        
        #expect(storage.names.count == 1)
        #expect(try ContactMatchStore(userID: alice, files: storage.files).contacts().matches.isEmpty)
        #expect(try ContactMatchStore(userID: bob, files: storage.files).contacts().matches == [olena])
    }
    
    @Test
    func nothingPersonalIsPrinted() {
        let state = ContactsLookupState(access: .full, matches: [olena])
        let printed = [String(describing: olena), "\([olena])", String(reflecting: olena), "\(StoredContacts(matches: [olena], cursor: "PD9E"))",
                       String(reflecting: StoredContacts(matches: [olena], cursor: "PD9E")), "\(state)", String(reflecting: state),
                       "\([PhoneBookNumber(contactID: "contact-olena", number: "050 123 45 67")])",
                       "\(OwnPhoneNumberState.added(OwnPhoneNumber(display: "+380 ••••••• 67", isFindable: true, isConfirmedInTelegram: true), canLookUp: true))",
                       "\([PhoneLookupRequest.lookup(hashes: ["PD9E"])])"]
        for text in printed {
            for secret in ["380", "olena", "PD9E", "67", "050"] {
                #expect(!text.contains(secret), "\(text)")
            }
        }
    }
}
