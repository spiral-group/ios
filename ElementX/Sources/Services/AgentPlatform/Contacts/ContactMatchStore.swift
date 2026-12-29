//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100): who of the phone book is on Spiral, kept on this phone only.
//
// One sealed file per account in the app's own container, not the group's: the notification extension has no use for it. Its
// key is the account's own in the keychain, so an account that goes takes both. Never in a backup. The key lies in the app's
// only access group, which the extension shares: it could read the key, but not the file the key opens.
//

import Combine
import CryptoKit
import Foundation
@preconcurrency import KeychainAccess
import Synchronization

/// Somebody of the phone book found on Spiral. The number is the book's own, never one the server sent.
nonisolated struct ContactMatch: Codable, Equatable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible {
    /// This phone's id of the match, random, the same as long as the contact, the number and the person still match.
    let id: String
    /// The contact in the phone book; the name is read from there when it is shown.
    let contactID: String
    /// In E.164.
    let number: String
    let userID: String
    /// The number in the form iOS finds the contact by, for a ring, which has no time to try more than one: in E.164 where the book
    /// has it with its country's code, else as it is written there. `nil` until a round has read the book.
    var foundAs: String?
    
    var description: String {
        "ContactMatch(…)"
    }

    var debugDescription: String {
        description
    }
}

nonisolated extension ContactMatch {
    /// The form iOS finds a contact by whose `number`, in E.164, is `written` in the book. As it is written it always does; in E.164,
    /// whatever the phone's own country, only what has its country's code with a plus and nothing after it (seen on iOS 27.2).
    static func form(of number: String, writtenAs written: String) -> String {
        let isInternational = written.first { $0.isWholeNumber || $0 == "+" || $0 == "\u{FF0B}" }.map { !$0.isWholeNumber } == true
        let digits = written.compactMap(\.wholeNumberValue).map(String.init).joined()
        return isInternational && number == "+\(digits)" ? number : written
    }
}

/// How the last round of matching ended, as the person is told of it.
nonisolated enum ContactsRoundEnd: Codable, Equatable {
    /// The whole book was asked about: only then is «Nobody from your contacts yet» true.
    case askedAboutAll
    /// The day's limit came first: the rest is asked about after `restAt`.
    case askedAboutPart(restAt: Date)
    /// It couldn't be checked. Nothing it says of the contacts.
    case failed
}

/// What is kept of an account.
nonisolated struct StoredContacts: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// What is known of the account's own number, so that the next launch draws its screens as they will be. No digit of it.
    struct OwnNumber: Codable, Equatable {
        let isAvailable: Bool
        let isAdded: Bool
        let canLookUp: Bool
        let isReconfirmNeeded: Bool
    }
    
    var matches: [ContactMatch] = []
    /// Where the next round goes on (`SpiralContactStoreChange.write`): the hash of a contact's number, so it is nowhere else.
    var cursor: String?
    /// What a round leaves for the next one (`SpiralPhoneLookupStart.memory`), opaque. Made from the phone book: beside its secret,
    /// its marks let whoever opens this file test whether a number they have is in the book. So it is nowhere else either.
    var memory: String?
    /// How the last good round ended, for a launch in which none is due. A failed one only where none was good: its pause outlives the app.
    var lastRoundEnd: ContactsRoundEnd?
    /// The account was told what is sent of its contacts and went on. The system's permission is the phone's and stays when
    /// another account signs in, so it can't stand for that.
    var isPrivacyNoteAccepted = false
    var ownNumber: OwnNumber?
    /// The nonce of the newest page the account asked for to confirm a number, by which the way back finds it. Kept until the
    /// sign-out, not for a time: whose page it was stays true, and a code sent with another account is refused for good.
    var phoneLinkNonce: String?
    
    var description: String {
        "StoredContacts(\(matches.count) matches)"
    }

    var debugDescription: String {
        description
    }
    
    /// Everything that comes from the phone book.
    mutating func forgetThePhoneBook() {
        matches = []
        cursor = nil
        memory = nil
        lastRoundEnd = nil
    }
}

// MARK: - Files

/// The accounts' sealed files and their keys.
final nonisolated class ContactMatchFiles: Sendable {
    enum Failure: Error {
        /// It can't be read now, before the phone's first unlock say. It says nothing of what is kept.
        case notNow
    }
    
    static let shared = ContactMatchFiles(directory: .applicationSupportDirectory.appending(path: "SpiralContacts", directoryHint: .isDirectory),
                                          keychainService: InfoPlistReader.main.baseBundleIdentifier + ".spiralContacts")
    
    /// Not «while unlocked»: a call that comes to a locked phone may ask who is calling.
    static let writingOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    
    private let directory: URL
    private let keys: Keychain
    
    init(directory: URL, keychainService: String) {
        self.directory = directory
        // As the file's `writingOptions`.
        keys = Keychain(service: keychainService).accessibility(.afterFirstUnlockThisDeviceOnly)
    }
    
    /// What is kept; nothing for an account without a file. What can't be opened by its key can't ever be: it is removed, and
    /// the next round fills it again.
    func read(userID: String) throws -> StoredContacts {
        let name = Self.name(of: userID)
        let sealed: Data
        let key: Data?
        do {
            sealed = try Data(contentsOf: file(name))
        } catch CocoaError.fileReadNoSuchFile {
            return StoredContacts()
        } catch {
            MXLog.warning("Contact matches can't be read now: \(PhoneLookupLog.kind(of: error))")
            throw Failure.notNow
        }
        do {
            key = try keys.getData(name)
        } catch {
            MXLog.warning("The contact matches' key can't be read now: \(PhoneLookupLog.kind(of: error))")
            throw Failure.notNow
        }
        guard let key, let contacts = Self.open(sealed, key: key, name: name) else {
            MXLog.error("Contact matches can't be opened, removing them")
            remove(userID: userID)
            return StoredContacts()
        }
        return contacts
    }
    
    func write(_ contacts: StoredContacts, userID: String) throws {
        let name = Self.name(of: userID)
        let key: SymmetricKey
        if let data = try keys.getData(name) {
            key = SymmetricKey(data: data)
        } else {
            key = SymmetricKey(size: .bits256)
            try keys.set(key.withUnsafeBytes { Data($0) }, key: name)
        }
        let box = try AES.GCM.seal(JSONEncoder().encode(contacts), using: key, authenticating: Data(name.utf8))
        guard let sealed = box.combined else { throw CocoaError(.coderInvalidValue) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try sealed.write(to: file(name), options: Self.writingOptions)
    }
    
    /// Everything of the account, its key too.
    func remove(userID: String) {
        remove(name: Self.name(of: userID))
    }
    
    /// Everything of every account but these: a sign-out cut short leaves nothing for longer than until the next launch.
    func retainOnly(userIDs: some Sequence<String>) {
        let kept = Set(userIDs.map(Self.name))
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).filter { !kept.contains($0) }
        for name in names {
            // Before the phone's first unlock the accounts can't be read either, and their list is empty.
            guard (try? Data(contentsOf: file(name))) != nil else { return }
            remove(name: name)
        }
    }
    
    func removeAll() {
        retainOnly(userIDs: [])
        try? keys.removeAll()
    }
    
    private func remove(name: String) {
        do {
            try FileManager.default.removeItem(at: file(name))
        } catch CocoaError.fileNoSuchFile {
            // Nothing was kept.
        } catch {
            MXLog.error("Contact matches couldn't be removed: \(PhoneLookupLog.kind(of: error))")
        }
        do {
            // Without it the file is noise, were it still there.
            try keys.remove(name)
        } catch {
            MXLog.error("The contact matches' key couldn't be removed: \(PhoneLookupLog.kind(of: error))")
        }
    }
    
    private func file(_ name: String) -> URL {
        directory.appending(path: name, directoryHint: .notDirectory)
    }
    
    /// A hash, so that neither the file nor the key names the account.
    private static func name(of userID: String) -> String {
        SHA256.hash(data: Data("spiral-contact-matches:v1:\(userID)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    
    /// A decoder's error quotes what it read, so none leaves here.
    private static func open(_ sealed: Data, key: Data, name: String) -> StoredContacts? {
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(name.utf8)) else { return nil }
        return try? JSONDecoder().decode(StoredContacts.self, from: plain)
    }
}

// MARK: - Store

/// What a session keeps of its account's contacts. Made with the session and ended with it: after that it writes nothing,
/// whoever still holds it, so nothing comes back after a sign-out.
///
/// Its calls read and write the file: a few kilobytes, but not for a scroll.
final nonisolated class ContactMatchStore: Sendable {
    private struct State {
        var contacts: StoredContacts?
        /// Changes when what comes from the phone book is forgotten: a round begun before writes nothing after.
        var generation = 0
        var isEnded = false
        /// The phone book's part was to be forgotten when it couldn't be read: it is once it can be.
        var owesForgetting = false
    }
    
    let userID: String
    private let files: ContactMatchFiles
    private let state = Mutex(State())
    private nonisolated(unsafe) let changesSubject = PassthroughSubject<Void, Never>()
    
    /// After every change, on the thread that made it.
    var changesPublisher: AnyPublisher<Void, Never> {
        changesSubject.eraseToAnyPublisher()
    }
    
    init(userID: String, files: ContactMatchFiles = .shared) {
        self.userID = userID
        self.files = files
    }
    
    /// Changes each time the phone book's part is forgotten.
    var generation: Int {
        state.withLock { $0.generation }
    }
    
    /// Throws when it can't be read now, which isn't «nothing is kept».
    func contacts() throws -> StoredContacts {
        try state.withLock { try contacts(in: &$0) }
    }
    
    /// Changes what is kept; `false` when it wasn't: the session ended, the write failed, or the phone book's part was
    /// forgotten since `generation` was read.
    @discardableResult
    func update(generation: Int? = nil, _ change: (inout StoredContacts) -> Void) -> Bool {
        let isWritten = state.withLock { state in
            guard !state.isEnded, generation == nil || generation == state.generation else { return false }
            return write(&state, change)
        }
        if isWritten {
            changesSubject.send()
        }
        return isWritten
    }
    
    /// The phone book's part goes: the permission or the account's own number is gone.
    func forgetThePhoneBook() {
        state.withLock { state in
            state.generation += 1
            guard !state.isEnded else { return }
            state.owesForgetting = true
            _ = try? contacts(in: &state)
        }
        changesSubject.send()
    }
    
    /// The session is over. `removing`: what is kept goes with it, the account being signed out.
    func end(removing: Bool) {
        state.withLock { state in
            state.generation += 1
            state.isEnded = true
            state.contacts = StoredContacts()
            if removing {
                files.remove(userID: userID)
            }
        }
        changesSubject.send()
    }
    
    private func write(_ state: inout State, _ change: (inout StoredContacts) -> Void) -> Bool {
        do {
            let before = try contacts(in: &state)
            var contacts = before
            change(&contacts)
            guard contacts != before else { return true }
            try files.write(contacts, userID: userID)
            state.contacts = contacts
            return true
        } catch {
            MXLog.error("Contact matches couldn't be written: \(PhoneLookupLog.kind(of: error))")
            return false
        }
    }
    
    private func contacts(in state: inout State) throws -> StoredContacts {
        let kept = try state.contacts ?? files.read(userID: userID)
        var contacts = kept
        if state.owesForgetting {
            contacts.forgetThePhoneBook()
            state.owesForgetting = false
        }
        state.contacts = contacts
        guard contacts != kept else { return contacts }
        do {
            try files.write(contacts, userID: userID)
        } catch {
            MXLog.error("Contact matches couldn't be written empty, removing them: \(PhoneLookupLog.kind(of: error))")
            files.remove(userID: userID)
        }
        return contacts
    }
}
