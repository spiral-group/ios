//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0085, backend ADR-0094 A.8): one voice-translation catalog for both sides. Every language the
// call stores, publishes or compares is one of its codes in its exact form (`uk`, `zh-Hans`, `pt-BR`); the base subtag
// only says whether two codes are the same spoken language. Kept on the device for a day, so every list and "As on the
// phone" have it from the first frame.

import Combine
import MatrixRustSDK
import SwiftUI

/// The languages every language list puts first (operator, 2026-11-12): the selected one, then the phone's languages,
/// then the keyboards' — as the list's own catalog has them, one per spoken language, nothing added that the person
/// doesn't use. Read on the device when the list shows; nothing leaves it.
nonisolated enum SuggestedLanguages {
    /// The suggestions for a list over `catalog`, at most `limit`.
    static func codes(selected: String?, preferred: [String], keyboards: [String], catalog: [String], limit: Int) -> [String] {
        spiralLanguageSuggested(selected: selected, preferred: preferred, keyboards: keyboards, catalog: catalog, limit: UInt32(clamping: limit))
    }

    /// The phone's languages, most wanted first.
    static var phoneLanguages: [String] {
        Locale.preferredLanguages
    }

    /// The languages of the keyboards turned on in Settings.
    @MainActor
    static var keyboardLanguages: [String] {
        UITextInputMode.activeInputModes.compactMap(\.primaryLanguage)
    }

    /// The device's suggestions for a list over `catalog`.
    @MainActor
    static func onDevice(selected: String?, catalog: [String], limit: Int) -> [String] {
        codes(selected: selected, preferred: phoneLanguages, keyboards: keyboardLanguages, catalog: catalog, limit: limit)
    }
}

/// The catalog as the device keeps it.
struct NativeCallLanguageCatalogCache {
    static let lifetime: TimeInterval = 24 * 60 * 60

    let defaults: UserDefaults
    let now: () -> Date

    static let standard = NativeCallLanguageCatalogCache(defaults: .standard, now: Date.init)

    private static let languagesKey = "spiralVoiceLanguages"
    private static let fetchedAtKey = "spiralVoiceLanguagesFetchedAt"

    /// A language as the device keeps it.
    private struct KeptLanguage: Codable {
        let code: String
        let label: String
    }

    /// The last catalog read, however old: a stale list beats an empty one while the next read is out.
    var languages: [SpiralCatalogLanguage]? {
        guard let data = defaults.data(forKey: Self.languagesKey) else { return nil }
        return (try? JSONDecoder().decode([KeptLanguage].self, from: data))?.map { SpiralCatalogLanguage(code: $0.code, displayName: $0.label) }
    }

    /// The catalog is younger than a day.
    var isFresh: Bool {
        guard languages != nil, let fetchedAt = defaults.object(forKey: Self.fetchedAtKey) as? Date else { return false }
        return now().timeIntervalSince(fetchedAt) < Self.lifetime
    }

    func store(_ languages: [SpiralCatalogLanguage]) {
        guard let data = try? JSONEncoder().encode(languages.map { KeptLanguage(code: $0.code, label: $0.displayName) }) else { return }
        defaults.set(data, forKey: Self.languagesKey)
        defaults.set(now(), forKey: Self.fetchedAtKey)
    }

    /// Reads the catalog when the kept one is a day old or missing. A failed read keeps what is kept: it is not "no
    /// languages". Nil only when nothing was ever read.
    func load(_ read: () async -> Result<[SpiralCatalogLanguage], AgentPlatformError>) async -> [SpiralCatalogLanguage]? {
        if isFresh { return languages }
        switch await read() {
        case .success(let languages) where !languages.isEmpty:
            store(languages)
            return languages
        case .success:
            return languages
        case .failure(let error):
            MXLog.warning("Voice language catalog read failed: \(error)")
            return languages
        }
    }
}

/// "My language": the language a person hears and speaks (model point 2), the app's unless they chose another.
/// Stored on the device as a catalog code; published to the call with the membership.
///
/// The rest of what calls remember about languages names chats and other people, so it is the account's and goes with it: the
/// next account on this iPhone doesn't inherit it.
struct NativeCallMyLanguageStore {
    let defaults: UserDefaults
    private let account: AccountSettings
    /// The app's language (`Bundle.app`, or the per-app override), as the screens' strings use it: a locale identifier,
    /// not yet a catalog code.
    let phoneLanguage: () -> String
    /// The phone's own languages, tried after the app's (ADR-0094 D1).
    let deviceLanguages: () -> [String]

    /// - Parameter account: Nil for the call lab, previews and tests: what is an account's is then kept in memory, for as long as
    ///   this store lives.
    init(defaults: UserDefaults, account: AccountSettings? = nil, deviceLanguages: @escaping () -> [String] = { [] }, phoneLanguage: @escaping () -> String) {
        self.defaults = defaults
        self.account = account ?? AppSettings.volatile().userSettings(for: "").account
        self.deviceLanguages = deviceLanguages
        self.phoneLanguage = phoneLanguage
    }

    static func onDevice(of account: AccountSettings?) -> NativeCallMyLanguageStore {
        NativeCallMyLanguageStore(defaults: .standard,
                                  account: account,
                                  deviceLanguages: { Locale.preferredLanguages },
                                  phoneLanguage: { TranslationLanguageDisplayName.appLocale.identifier })
    }

    private static let languageKey = "spiralCallMyLanguage"
    private static let languageChosenKey = "spiralCallMyLanguageChosen"

    /// Nil: "As on the phone".
    var chosen: String? {
        defaults.string(forKey: Self.languageKey)
    }

    /// ADR-0094 D1, the only code ever published: the chosen one while the catalog has it, else the catalog's closest
    /// to the app's language, else to the phone's. Nil while no catalog was read, or when it has none of them — no
    /// language is published then.
    func resolved(catalog: [String]) -> String? {
        code(chosen: chosen, catalog: catalog)
    }

    /// "As on the phone", as a catalog code; nil when the catalog has neither the app's language nor the phone's.
    func phoneCode(catalog: [String]) -> String? {
        code(chosen: nil, catalog: catalog)
    }

    private func code(chosen: String?, catalog: [String]) -> String? {
        spiralLanguageResolved(chosen: chosen, appLanguage: phoneLanguage(), deviceLanguages: deviceLanguages(), catalog: catalog)
    }

    /// What the screens name before there is a code to publish: the chosen one, else the app's base language.
    var displayLanguage: String {
        chosen ?? spiralLanguageBase(identifier: phoneLanguage())
    }

    /// Question 409: the person picked their language — "As on the phone" too — rather than living with the default. A
    /// language stored is a pick whenever it was made.
    var isChosen: Bool {
        defaults.bool(forKey: Self.languageChosenKey) || chosen != nil
    }

    /// The person's pick: nil is "As on the phone", picked.
    func setChosen(_ language: String?) {
        defaults.set(language, forKey: Self.languageKey)
        defaults.set(true, forKey: Self.languageChosenKey)
    }

    /// Never picked: the default again, as the lab and the tests start.
    func clearChoice() {
        defaults.removeObject(forKey: Self.languageKey)
        defaults.removeObject(forKey: Self.languageChosenKey)
    }

    /// The own assistant picked in this chat when there are several (scenario 9.3).
    func assistant(roomID: String) -> String? {
        account.callAssistants[roomID]
    }

    func setAssistant(_ agentID: String, roomID: String) {
        guard !account.isReset else { return }
        account.callAssistants[roomID] = agentID
    }

    /// The pocket interpreter's other side: the language of the person next to you (scenario 8.2).
    var neighbourLanguage: String? {
        account.callNeighbourLanguage
    }

    func setNeighbourLanguage(_ language: String) {
        guard !account.isReset else { return }
        account.callNeighbourLanguage = language
    }

    /// "In calls here I listen in …" (ADR-0094 Appendix C row 14): kept on the device per chat, because listening is no
    /// agent action. Nil: the chat has no such preference.
    func listenLanguage(roomID: String) -> String? {
        account.callListenLanguages[roomID]
    }

    func setListenLanguage(_ language: String?, roomID: String) {
        guard !account.isReset else { return } // A store still out when the account signed out.
        account.callListenLanguages[roomID] = language
    }
}

/// Up to 1.0.4 what `NativeCallMyLanguageStore` keeps for an account was the device's. It goes to the accounts signed in at the
/// update, and off the device: a chat's to every account that is in the chat, the neighbour's language to the account last shown.
///
/// Who is in a chat only a session's own room list says, and an account can be waiting for its session, so nothing moves before
/// the list of every account has been read. What none of them is in goes at the same time, given to nobody.
/// No account on the phone may also mean that the keychain can't be read yet (before the first unlock): nothing is touched then.
@MainActor
final class DeviceCallLanguages {
    private static let assistantPrefix = "spiralCallAssistant.", listenPrefix = "spiralCallListenLanguage.", neighbourKey = "spiralCallNeighbourLanguage"

    private let defaults: UserDefaults
    private let userIDs: () -> [String]
    private let lastShown: String?
    private var signedIn: Set<String>
    /// The accounts whose room list has been read, with the rooms they are in.
    private var read: [String: (account: AccountSettings, rooms: Set<String>)] = [:]
    private var readers: [String: Task<Void, Never>] = [:]
    private var cancellable: AnyCancellable?

    /// - Parameter userIDs: Every signed-in account, with a session yet or not, the one last shown first.
    init(defaults: UserDefaults = .standard, sessions: AnyPublisher<[UserSessionProtocol], Never>, userIDs: @escaping () -> [String]) {
        self.defaults = defaults
        self.userIDs = userIDs
        let userIDsAtLaunch = userIDs()
        lastShown = userIDsAtLaunch.first
        signedIn = Set(userIDsAtLaunch)
        cancellable = sessions.sink { [weak self] in self?.sessionsChanged($0) }
    }

    private func sessionsChanged(_ sessions: [UserSessionProtocol]) {
        let (before, now) = (signedIn, Set(userIDs()))
        signedIn = now
        for userID in before.subtracting(now) {
            read[userID] = nil
            readers.removeValue(forKey: userID)?.cancel()
        }
        // The last one signed out, or somebody signs in on a phone that nobody was signed in on: it isn't theirs.
        if before.isEmpty != now.isEmpty {
            keys.forEach(defaults.removeObject)
        } else if before != now {
            move()
        }
        for session in sessions where readers[session.clientProxy.userID] == nil {
            let userID = session.clientProxy.userID
            let (rooms, account) = (session.clientProxy.staticRoomSummaryProvider, session.userSettings.account)
            readers[userID] = Task { [weak self] in
                for await summaries in rooms.roomListPublisher.values where rooms.hasReadRooms {
                    guard let self, signedIn.contains(userID) else { return }
                    read[userID] = (account, Set(summaries.filter(\.isJoined).map(\.id)))
                    return move()
                }
            }
        }
    }

    private var keys: [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Self.assistantPrefix) || $0.hasPrefix(Self.listenPrefix) || $0 == Self.neighbourKey }
    }

    private func move() {
        guard !signedIn.isEmpty, signedIn.allSatisfy({ read[$0] != nil }) else { return }
        for key in keys {
            // What none of them is in was somebody's who left, and goes too: whoever signs in later could be in that chat.
            defer { defaults.removeObject(forKey: key) }
            guard let value = defaults.string(forKey: key) else { continue }
            // What they have chosen since the update wins.
            func give(_ prefix: String, _ path: ReferenceWritableKeyPath<AccountSettings, [String: String]>) {
                let roomID = String(key.dropFirst(prefix.count))
                for (account, rooms) in read.values where rooms.contains(roomID) {
                    if account[keyPath: path][roomID] == nil { account[keyPath: path][roomID] = value }
                }
            }
            if key.hasPrefix(Self.assistantPrefix) {
                give(Self.assistantPrefix, \.callAssistants)
            } else if key.hasPrefix(Self.listenPrefix) {
                give(Self.listenPrefix, \.callListenLanguages)
            } else if let account = lastShown.flatMap({ read[$0]?.account }) {
                if account.callNeighbourLanguage == nil { account.callNeighbourLanguage = value }
            }
        }
    }
}
