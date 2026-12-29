//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDK
import os
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0085, backend ADR-0094 rows 1–2 and 14): the catalog's exact codes and "As on the phone", the
// catalog kept for a day, and the chat's personal tool on the wire and on the device.

@MainActor
struct CallTranslationLanguageAndToolTests {
    private let roomID = "!room:example.org"
    private let catalog = ["en", "uk", "pt-BR", "pt-PT", "zh-Hans", "zh-Hant"]

    // MARK: - Codes (rows 1–2)

    @Test
    func myLanguageIsTheChosenCodeElseThePhonesClosest() {
        let store = NativeCallMyLanguageStore(defaults: defaults()) { "pt_BR" }
        #expect(store.resolved(catalog: catalog) == "pt-BR")
        // No catalog read yet: no code at all (D1); the screens name the app's language meanwhile.
        #expect(store.resolved(catalog: []) == nil)
        #expect(store.displayLanguage == "pt")

        store.setChosen("zh-Hans")
        #expect(store.resolved(catalog: catalog) == "zh-Hans")
    }

    /// ADR-0094 D1: the app's language if the catalog has it, else the phone's, else absent — never a code outside
    /// the catalog, and never a chosen code the catalog no longer has.
    @Test
    func myLanguageIsAbsentWhenTheCatalogHasNoneOfThePhonesLanguages() {
        let unknown = NativeCallMyLanguageStore(defaults: defaults(), deviceLanguages: { ["ka-GE"] }, phoneLanguage: { "ka_GE" })
        #expect(unknown.resolved(catalog: catalog) == nil)
        #expect(unknown.phoneCode(catalog: catalog) == nil)

        let fallsBack = NativeCallMyLanguageStore(defaults: defaults(), deviceLanguages: { ["ka-GE", "uk-UA"] }, phoneLanguage: { "ka_GE" })
        #expect(fallsBack.resolved(catalog: catalog) == "uk")

        fallsBack.setChosen("ka")
        #expect(fallsBack.resolved(catalog: catalog) == "uk")
    }

    // MARK: - The account's part
    
    /// Chats and other people's languages go with the account; one's own language is this iPhone's.
    @Test
    func whatNamesChatsAndPeopleIsTheAccounts() {
        let device = defaults()
        let appSettings = AppSettings.volatile()
        let alice = NativeCallMyLanguageStore(defaults: device, account: appSettings.userSettings(for: "@alice:example.org").account) { "uk" }
        alice.setNeighbourLanguage("pt-BR")
        alice.setAssistant("agent-1", roomID: roomID)
        alice.setListenLanguage("en", roomID: roomID)
        alice.setChosen("zh-Hans")
        
        let bob = NativeCallMyLanguageStore(defaults: device, account: appSettings.userSettings(for: "@bob:example.org").account) { "uk" }
        #expect(bob.neighbourLanguage == nil && bob.assistant(roomID: roomID) == nil && bob.listenLanguage(roomID: roomID) == nil)
        #expect(bob.chosen == "zh-Hans")
        
        // The sign-out; then the same person again, and a store of the old session that ends late.
        appSettings.userSettings(for: "@alice:example.org").account.reset()
        alice.setListenLanguage("en", roomID: roomID)
        alice.setNeighbourLanguage("pt-BR")
        alice.setAssistant("agent-1", roomID: roomID)
        let again = NativeCallMyLanguageStore(defaults: device, account: appSettings.userSettings(for: "@alice:example.org").account) { "uk" }
        #expect(again.neighbourLanguage == nil && again.assistant(roomID: roomID) == nil && again.listenLanguage(roomID: roomID) == nil)
    }
    
    /// What 1.0.4 kept on the device, and the accounts signed in on it: at the update no account's rooms are known, 1.0.4 kept none.
    @MainActor
    private final class Update {
        let device: UserDefaults
        let appSettings = AppSettings.volatile()
        let sessions = CurrentValueSubject<[UserSessionProtocol], Never>([])
        var userIDs: [String]
        private var languages: DeviceCallLanguages?

        init(_ device: UserDefaults, userIDs: [String]) {
            (self.device, self.userIDs) = (device, userIDs)
            device.set("pt-BR", forKey: "spiralCallNeighbourLanguage")
            device.set("en", forKey: "spiralCallListenLanguage.!shared:example.org")
            device.set("uk", forKey: "spiralCallListenLanguage.!bobs:example.org")
            device.set("de", forKey: "spiralCallListenLanguage.!nobodys:example.org")
            device.set("agent-1", forKey: "spiralCallAssistant.!shared:example.org")
            device.set("zh-Hans", forKey: "spiralCallMyLanguage")
        }

        func launch() {
            languages = nil
            sessions.value = []
            languages = DeviceCallLanguages(defaults: device, sessions: sessions.eraseToAnyPublisher()) { [weak self] in self?.userIDs ?? [] }
        }

        func account(_ userID: String) -> AccountSettings {
            appSettings.userSettings(for: userID).account
        }

        func signIn(_ userID: String, rooms: [String]) {
            userIDs.insert(userID, at: 0)
            restore(userID, rooms: rooms)
        }

        /// The session comes; its rooms are read then, or not before `rooms.send`.
        @discardableResult
        func restore(_ userID: String, rooms: [String]?) -> (RoomSummaryProviderMock, CurrentValueSubject<[RoomSummary], Never>) {
            let provider = RoomSummaryProviderMock(.init(state: rooms.map { .loaded($0.map { .mock(id: $0, name: $0) }) } ?? .loading))
            let list = CurrentValueSubject<[RoomSummary], Never>(provider.roomListPublisher.value)
            provider.roomListPublisher = list.asCurrentValuePublisher()
            let client = ClientProxyMock(.init(userID: userID))
            client.staticRoomSummaryProvider = provider
            sessions.value.append(UserSessionMock(.init(clientProxy: client, userSettings: appSettings.userSettings(for: userID))))
            return (provider, list)
        }

        func signOut(_ userID: String) {
            userIDs.removeAll { $0 == userID }
            appSettings.userSettings(for: userID).account.reset()
            sessions.value.removeAll { $0.clientProxy.userID == userID }
        }

        var kept: Set<String> {
            Set(device.dictionaryRepresentation().keys.filter { $0.hasPrefix("spiralCall") && $0 != "spiralCallMyLanguage" })
        }
    }

    @Test("The update with two accounts: each chat's language and assistant go to whoever is in it, once both have read their rooms")
    func theUpdateWithTwoAccounts() async throws {
        let update = Update(defaults(), userIDs: ["@alice:example.org", "@bob:example.org"])
        let (alice, bob) = (update.account("@alice:example.org"), update.account("@bob:example.org"))
        update.launch()
        update.restore("@alice:example.org", rooms: ["!shared:example.org"])
        let (bobsRooms, bobsList) = update.restore("@bob:example.org", rooms: nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(update.kept.count == 5, "Bob may be in any of the chats")
        // Meanwhile Alice picks another one: hers wins.
        alice.callAssistants["!shared:example.org"] = "agent-2"

        bobsRooms.hasReadRooms = true
        bobsList.send(["!shared:example.org", "!bobs:example.org"].map { .mock(id: $0, name: $0) })
        try await Self.waitUntil { update.kept.isEmpty }

        #expect(alice.callListenLanguages == ["!shared:example.org": "en"])
        #expect(alice.callAssistants == ["!shared:example.org": "agent-2"])
        #expect(alice.callNeighbourLanguage == "pt-BR")
        #expect(bob.callListenLanguages == ["!shared:example.org": "en", "!bobs:example.org": "uk"])
        #expect(bob.callAssistants == ["!shared:example.org": "agent-1"])
        #expect(bob.callNeighbourLanguage == nil)
        #expect(NativeCallMyLanguageStore(defaults: update.device, account: alice) { "uk" }.chosen == "zh-Hans", "one's own language stays the device's")

        // Whoever signs in later gets nothing of the chat that none of them was in.
        update.signIn("@carol:example.org", rooms: ["!nobodys:example.org", "!shared:example.org"])
        try await Task.sleep(for: .milliseconds(50))
        let carol = update.account("@carol:example.org")
        #expect(carol.callListenLanguages.isEmpty && carol.callAssistants.isEmpty && carol.callNeighbourLanguage == nil)
    }

    @Test("The update with one account: it gets what its chats had, not what an account before it left")
    func theUpdateWithOneAccount() async throws {
        let update = Update(defaults(), userIDs: ["@bob:example.org"])
        let bob = update.account("@bob:example.org")
        update.launch()
        #expect(update.kept.count == 5)
        update.restore("@bob:example.org", rooms: ["!shared:example.org", "!bobs:example.org"])
        try await Self.waitUntil { update.kept.isEmpty }

        #expect(bob.callListenLanguages == ["!shared:example.org": "en", "!bobs:example.org": "uk"])
        #expect(bob.callAssistants == ["!shared:example.org": "agent-1"])
        #expect(bob.callNeighbourLanguage == "pt-BR")

        // The next launch changes nothing of what the account has chosen since.
        bob.callListenLanguages["!bobs:example.org"] = nil
        update.launch()
        update.restore("@bob:example.org", rooms: ["!shared:example.org", "!bobs:example.org"])
        try await Task.sleep(for: .milliseconds(50))
        #expect(bob.callListenLanguages == ["!shared:example.org": "en"])
    }

    @Test("A launch that can't read the accounts yet, before the phone's first unlock, touches nothing; the next one moves it")
    func theUpdateWithNoAccountYet() async throws {
        let update = Update(defaults(), userIDs: [])
        update.launch()
        update.sessions.send([])
        #expect(update.kept.count == 5)

        update.userIDs = ["@bob:example.org"]
        update.launch()
        update.restore("@bob:example.org", rooms: ["!shared:example.org", "!bobs:example.org"])
        try await Self.waitUntil { update.kept.isEmpty }
        #expect(update.account("@bob:example.org").callListenLanguages == ["!shared:example.org": "en", "!bobs:example.org": "uk"])
    }

    @Test("Somebody signing in on a phone nobody was signed in on gets nothing of whoever was before them")
    func aSignInAfterEverybodySignedOut() async throws {
        let update = Update(defaults(), userIDs: [])
        update.launch()
        update.signIn("@carol:example.org", rooms: ["!shared:example.org"])
        try await Task.sleep(for: .milliseconds(50))
        let carol = update.account("@carol:example.org")
        #expect(carol.callListenLanguages.isEmpty && carol.callAssistants.isEmpty && carol.callNeighbourLanguage == nil)
        #expect(update.kept.isEmpty)
    }

    @Test("An account that goes before its rooms were read keeps nobody else waiting")
    func anAccountThatDoesNotCome() async throws {
        let update = Update(defaults(), userIDs: ["@alice:example.org", "@bob:example.org"])
        update.launch()
        update.restore("@alice:example.org", rooms: ["!shared:example.org"])
        try await Task.sleep(for: .milliseconds(50))
        #expect(update.kept.count == 5)
        update.signOut("@bob:example.org")
        #expect(update.account("@alice:example.org").callListenLanguages == ["!shared:example.org": "en"])
        #expect(update.kept.isEmpty)
    }

    #if DEBUG || SPIRAL_STAGING
    /// D1 in the call: with no catalog yet, the join carries no language and nothing is published; the catalog
    /// arriving publishes the closest code.
    @Test
    func myLanguageIsPublishedOnceTheCatalogIsKnown() async throws {
        let port = LateCatalogPort()
        let backend = NativeCallAssistantsLabBackend(cast: .onePerson, role: .moderator, latency: .none)
        let controller = NativeAgentCenterController(agentPlatformService: backend.makeService(),
                                                     roomID: NativeCallAssistantsLabBackend.roomID,
                                                     room: .none,
                                                     translationPort: port)
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "@me:example.org:DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .success(())
        // Still connecting: a call that ended reads nothing anymore.
        let connecting = AsyncStream<Void>.makeStream()
        defer { connecting.continuation.finish() }
        rtcSession.transportCredentialsClosure = {
            for await _ in connecting.stream { }
            return .failure(.roomInvalid)
        }
        rtcSession.leaveReturnValue = .success(())
        rtcSession.membershipsReturnValue = .success([])
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@me:example.org:DEVICE"
        transport.remoteParticipants = []
        transport.remoteTracks = []
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = false
        transport.underlyingIsCameraEnabled = false
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedReturnValue = true
        let viewModel = NativeCallScreenViewModel(session: NativeCallSession(rtcSession: rtcSession,
                                                                             isRoomEncrypted: false,
                                                                             notifyRoom: false,
                                                                             configuration: .init(media: .audio, scope: .direct),
                                                                             transport: transport,
                                                                             endToneDuration: .zero),
                                                  callKitService: CallKitServiceMock(.init()),
                                                  agentCenter: controller,
                                                  appMediator: AppMediatorMock(.init()),
                                                  isVideoCall: false,
                                                  roomID: NativeCallAssistantsLabBackend.roomID,
                                                  roomName: "John",
                                                  myLanguageStore: NativeCallMyLanguageStore(defaults: defaults(), deviceLanguages: { ["uk-UA"] }, phoneLanguage: { "ka_GE" }),
                                                  languageCatalog: NativeCallLanguageCatalogCache(defaults: defaults(), now: Date.init))
        #expect(viewModel.context.viewState.myLanguageCode == nil)

        viewModel.start()
        for _ in 0..<300 where rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.language == nil)
        #expect(port.published.isEmpty)

        port.catalog = NativeCallAssistantsLabBackend.catalog
        await controller.reloaded()
        for _ in 0..<300 where port.published.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(viewModel.context.viewState.myLanguageCode == "uk")
        #expect(port.published == ["uk"])
    }
    #endif

    // MARK: - Search (question 403, L10)

    /// One rule for every language list: the row's name, the language's own name, the start of its code; case and
    /// diacritics don't count.
    @Test(arguments: [("нем", "de", "Немецкий"), ("НІМ", "de", "Німецька"), ("нім", "de", "Німецька"),
                      ("deutsch", "de", "German"), ("francais", "fr", "French"), ("FRANÇ", "fr", "Французский"),
                      ("de", "de", "Немецкий"), ("pt-br", "pt-BR", "Portuguese"), ("pt_BR", "pt-BR", "Portuguese"),
                      ("zh-h", "zh-Hans", "Chinese"), (" нім ", "de", "Німецька"), ("", "de", "German")])
    func aSearchFindsALanguage(query: String, code: String, shownName: String) {
        #expect(TranslationLanguageDisplayName.matches(query, code: code, shownName: shownName))
    }

    @Test(arguments: [("xyz", "de", "German"), ("ans", "zh-Hans", "Chinese"), ("французский", "de", "Немецкий")])
    func aSearchLeavesOtherLanguagesOut(query: String, code: String, shownName: String) {
        #expect(!TranslationLanguageDisplayName.matches(query, code: code, shownName: shownName))
    }

    @Test
    func theSheetsListKeepsItsOrderWhileSearching() {
        let codes = ["uk", "de", "fr", "en"]
        #expect(NativeCallTranslationCopy.languages(codes, matching: "deutsch") == ["de"])
        #expect(NativeCallTranslationCopy.languages(codes, matching: "") == codes)
        #expect(NativeCallTranslationCopy.languages(codes, matching: "qqq").isEmpty)
    }

    // MARK: - The catalog, kept for a day (row 2)

    @Test
    func theCatalogIsReadOnceADayAndAFailedReadKeepsTheLastOne() async {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let cache = NativeCallLanguageCatalogCache(defaults: defaults()) { now }
        var reads = 0
        let languages: [SpiralCatalogLanguage] = [.init(code: "uk", displayName: "Ukrainian"), .init(code: "zh-Hans", displayName: "Chinese")]

        #expect(await cache.load { reads += 1; return .success(languages) } == languages)
        #expect(await cache.load { reads += 1; return .success([]) } == languages)
        #expect(reads == 1, "fresh for a day: not read again")

        now.addTimeInterval(NativeCallLanguageCatalogCache.lifetime + 1)
        #expect(await cache.load { reads += 1; return .failure(.notFound) } == languages)
        #expect(reads == 2)
    }

    // MARK: - The chat's tool (row 14, A.5)

    @Test
    func turningTheFallbackOnArmsTheToolWithItsConcreteLanguage() async throws {
        let service = toolService(tools: [])
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        #expect(await store.write(.init(isEnabled: true, language: "pt-BR", translatesIfNobodyDoes: true, agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .stored(blocked: nil))

        let arm = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(arm.params == .liveTranslate(language: "pt-BR"))
        #expect(arm.trigger == .onVoiceCall(speakerScope: .anyone))
        #expect(arm.replacesToolID == nil)
        #expect(store.myLanguageStore.listenLanguage(roomID: roomID) == "pt-BR")
    }

    /// Off removes the Tool; the listening language stays on the device only.
    @Test
    func turningTheFallbackOffRemovesTheToolAndKeepsListeningOnTheDevice() async throws {
        let service = toolService(tools: [Self.armed("uk")])
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        #expect(await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: false, agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .stored(blocked: nil))

        #expect(service.disableToolAnswerAgentIDRoomIDToolIDReceivedArguments?.toolID == "tool-1")
        #expect(!service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCalled)
        #expect(store.myLanguageStore.listenLanguage(roomID: roomID) == "uk")
        let read = try await store.read(roomID: roomID, agentID: "agent-1").get()
        #expect(read?.isEnabled == true)
        #expect(read?.translatesIfNobodyDoes == false)

        #expect(await store.write(.init(isEnabled: false, language: "uk", agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .stored(blocked: nil))
        #expect(store.myLanguageStore.listenLanguage(roomID: roomID) == nil)
    }

    /// A.5: a second arm is `tool-duplicate`; the store edits the one there with `replaces_tool_id`.
    @Test
    func aDuplicateIsAnEditOfTheToolAlreadyThere() async {
        let service = toolService(tools: [])
        var reads = 0
        service.fetchRoomToolsRoomIDClosure = { [roomID] _ in
            reads += 1
            return .success(RoomToolsView(roomID: roomID, agents: [Self.ownAgent(tools: reads > 1 ? [Self.armed("en")] : [])]))
        }
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, replaces in
            replaces == nil ? .failure(.duplicate) : .success(())
        }
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        #expect(await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .stored(blocked: nil))

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedInvocations.map(\.replacesToolID) == [nil, "tool-1"])
    }

    /// Operator, 2026-12-22: listening needs no assistant and no AI. A server that certainly won't have the assistant
    /// translate leaves the tool on to listen, and says why; anything unclear stores nothing.
    @Test(arguments: [(SpiralToolWriteError.capReached, SpiralCallTranslationBlock?.some (.capReached)), (.doesNotFireHere, .notHere),
                      (.agentDoesNotJoinCalls, .notHere), (.aiConsentRequired, .aiNotAllowed), (.forbidden, nil), (.server, nil)])
    func aRefusedAssistantLeavesTheListening(error: SpiralToolWriteError, block: SpiralCallTranslationBlock?) async {
        let service = toolService(tools: [])
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .failure(error)
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        // `neverAnswered` false: nobody may be asked.
        let written = await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, agentID: "agent-1"),
                                        gesture: .turnedOn(neverAnswered: false), roomID: roomID)

        #expect(written == (block == nil ? .failed : .stored(blocked: block)))
        #expect(store.myLanguageStore.listenLanguage(roomID: roomID) == (block == nil ? nil : "uk"))
    }

    /// The call stores it by the same rule, asks nobody, and hears the reason.
    @Test
    func theCallsStoreCarriesTheReason() async {
        let service = toolService(tools: [])
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .failure(.aiConsentRequired)
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        let port = NativeCallTranslationPort(service: service, memberships: MembershipsStub(),
                                             catalog: NativeCallLanguageCatalogCache(defaults: defaults(), now: Date.init), myLanguageStore: listen)

        let written = await port.setTool(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true), isLanguage: false, roomID: roomID)

        #expect(written == .stored(blocked: .aiNotAllowed))
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        #expect(listen.listenLanguage(roomID: roomID) == "uk")
    }

    /// The 409 asks, once a store; «Not now» arms nothing, keeps the listening and is remembered. A «Not now» to the
    /// assistant's row isn't: a tap there may always ask.
    @Test(arguments: [(SpiralCallTranslationGesture.turnedOn(neverAnswered: true), true), (.assistantRow, false)])
    func notNowKeepsTheListening(gesture: SpiralCallTranslationGesture, isRemembered: Bool) async {
        let service = toolService(tools: [])
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: false, currentVersion: "v1", decidedVersion: nil))
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .failure(.aiConsentRequired)
        let asker = ToolAIConsentAskerStub(answer: .notNow)
        let account = UserSettings.mock().account
        let consent = await consent(service, asker: asker, account: account)
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        let written = await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, agentID: "agent-1"),
                                        gesture: gesture, roomID: roomID, consent: consent)

        #expect(written == .stored(blocked: .aiNotAllowed))
        #expect(asker.asked == [UntranslatedL10n.screenNativeCallTranslationToolTitle])
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        #expect(store.myLanguageStore.listenLanguage(roomID: roomID) == "uk")
        #expect(account.callTranslationNotNowVersion == (isRemembered ? "v1" : nil))
    }

    /// Turning it on may ask only somebody who never answered: neither the server has a decision of theirs on this text,
    /// nor this device a «Not now» to it. When that isn't known, nobody is asked.
    @Test(arguments: [(String?.none, String?.none, true), ("v1", nil, false), ("v0", nil, true), (nil, "v1", false), (nil, "v0", true)])
    func onlySomebodyWhoNeverAnsweredIsAsked(decided: String?, notNow: String?, isNeverAnswered: Bool) async {
        let service = toolService(tools: [])
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: false, currentVersion: "v1", decidedVersion: decided))
        let account = UserSettings.mock().account
        account.callTranslationNotNowVersion = notNow
        let consent = await consent(service, asker: ToolAIConsentAskerStub(answer: .notNow), account: account)

        #expect(await consent.neverAnswered() == isNeverAnswered)

        // Read again before anybody is asked, and that read failed: not known.
        service.fetchAIConsentReturnValue = .failure(.serverError(status: 503))
        #expect(await consent.neverAnswered() == false)
    }

    /// An answer that comes after the account was signed out writes nothing back for it.
    @Test
    func aNotNowAfterTheSignOutIsNotKept() async {
        let service = toolService(tools: [])
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: false, currentVersion: "v1", decidedVersion: nil))
        let account = UserSettings.mock().account
        let consent = await consent(service, asker: ToolAIConsentAskerStub(answer: .notNow), account: account)

        account.reset()
        consent.rememberNotNow()

        #expect(account.callTranslationNotNowVersion == nil)
    }

    /// «Allow» arms once more, and a duplicate's edit after it doesn't ask again.
    @Test
    func allowArmsAgainAndTheEditAfterADuplicateDoesNotAskAgain() async {
        let service = toolService(tools: [])
        var reads = 0
        service.fetchRoomToolsRoomIDClosure = { [roomID] _ in
            reads += 1
            return .success(RoomToolsView(roomID: roomID, agents: [Self.ownAgent(tools: reads > 1 ? [Self.armed("en")] : [])]))
        }
        // The arm is refused for consent, then (allowed) as a duplicate; the edit of that one for consent again.
        var answers: [Result<Void, SpiralToolWriteError>] = [.failure(.aiConsentRequired), .failure(.duplicate), .failure(.aiConsentRequired)]
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in answers.count > 1 ? answers.removeFirst() : answers[0] }
        let asker = ToolAIConsentAskerStub(answer: .allowed)
        let consent = await consent(service, asker: asker)
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        let written = await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, agentID: "agent-1"),
                                        gesture: .assistantRow, roomID: roomID, consent: consent)

        #expect(written == .failed)
        #expect(asker.asked.count == 1)
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedInvocations.map(\.replacesToolID) == [nil, nil, "tool-1"])
    }

    /// The screen's own wiring, with the real service and store: the arm's 409 brings up the sheet on this screen, and
    /// «Allow» stores the tool.
    @Test
    func theScreenAsksOnTheArmsConsentRefusalAndAllowStoresTheTool() async throws {
        let service = toolService(tools: [])
        service.voiceLanguagesReturnValue = .success(catalog.map { .init(code: $0, displayName: $0) })
        var arms: [Result<Void, SpiralToolWriteError>] = [.failure(.aiConsentRequired), .success(())]
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in arms.count > 1 ? arms.removeFirst() : arms[0] }
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: false, currentVersion: "v1", decidedVersion: nil))
        service.setAIConsentGrantedClosure = { granted in .success(AIConsent(isGranted: granted, currentVersion: "v1", decidedVersion: "v1")) }
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        let toolService = CallTranslationToolService(roomID: roomID, agentID: "agent-1", service: service,
                                                     catalog: NativeCallLanguageCatalogCache(defaults: defaults(), now: Date.init),
                                                     myLanguageStore: listen)
        let viewModel = CallTranslationToolScreenViewModel(service: toolService, agentsStore: AgentsStore.standalone(service: service),
                                                           accountSettings: UserSettings.mock().account, myLanguageStore: listen, cachedCatalog: catalog.map { .init(code: $0, displayName: $0) })
        try await deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }.fulfill()

        let sheet = deferFulfillment(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt)) { $0 != nil }
        viewModel.context.send(viewAction: .setEnabled(true))
        try await sheet.fulfill()
        let prompt = try #require(viewModel.context.viewState.bindings.aiConsentPrompt)
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)

        let saved = deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }
        prompt.viewModel.context.send(viewAction: .allow)
        try await saved.fulfill()

        #expect(service.setAIConsentGrantedReceivedInvocations == [true])
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 2)
        #expect(viewModel.context.viewState.tool.isEnabled)
        #expect(!viewModel.context.viewState.isSaveFailed)
        #expect(listen.listenLanguage(roomID: roomID) != nil)
    }

    /// AGENT-PLATFORM (1.0.4 hardening): the screen closed while its save was out. The 409 that lands after asks
    /// nobody; the person keeps the listening they turned on, and nothing is armed or said.
    @Test("A screen closed before the 409 lands asks nobody")
    func aScreenClosedBeforeThe409AsksNobody() async throws {
        let service = toolService(tools: [])
        service.voiceLanguagesReturnValue = .success(catalog.map { .init(code: $0, displayName: $0) })
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: false, currentVersion: "v1", decidedVersion: nil))
        let isHeld = OSAllocatedUnfairLock(initialState: true)
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in
            while isHeld.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return .failure(.aiConsentRequired)
        }
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        let toolService = CallTranslationToolService(roomID: roomID, agentID: "agent-1", service: service,
                                                     catalog: NativeCallLanguageCatalogCache(defaults: defaults(), now: Date.init),
                                                     myLanguageStore: listen)
        let viewModel = CallTranslationToolScreenViewModel(service: toolService, agentsStore: AgentsStore.standalone(service: service),
                                                           accountSettings: UserSettings.mock().account, myLanguageStore: listen, cachedCatalog: catalog.map { .init(code: $0, displayName: $0) })
        try await deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }.fulfill()

        let noSheet = deferFailure(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt), timeout: .milliseconds(500)) { $0 != nil }
        viewModel.context.send(viewAction: .setEnabled(true))
        try await Self.waitUntil { service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1 }
        viewModel.stop()
        isHeld.withLock { $0 = false }
        try await noSheet.fulfill()
        try await Self.waitUntil { !viewModel.context.viewState.isSaving }

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        #expect(!service.setAIConsentGrantedCalled)
        #expect(!viewModel.context.viewState.isSaveFailed)
        #expect(viewModel.context.viewState.tool.isEnabled)
        #expect(!viewModel.context.viewState.tool.translatesIfNobodyDoes)
        #expect(listen.listenLanguage(roomID: roomID) != nil)
    }

    /// A failed room read is no answer: nothing is written.
    @Test
    func anUnreadableRoomWritesNothing() async {
        let service = toolService(tools: [])
        service.fetchRoomToolsRoomIDClosure = { _ in .failure(.transport(underlying: URLError(.notConnectedToInternet))) }
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        #expect(await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .failed)
        #expect(!service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCalled)
    }

    /// AGENT-PLATFORM (1.0.4, Rust's `SpiralCallTranslationWrite`, vector callTranslation-16): the recovery after a
    /// vanished or duplicate tool is bounded at three arms, then it is a failure.
    @Test
    func theRecoveryStopsAfterThreeArms() async {
        let service = toolService(tools: [])
        var reads = 0
        service.fetchRoomToolsRoomIDClosure = { [roomID] _ in
            reads += 1
            return .success(RoomToolsView(roomID: roomID, agents: [Self.ownAgent(tools: [Self.armed("en", id: reads > 1 ? "t2" : "t1")])]))
        }
        var answers: [Result<Void, SpiralToolWriteError>] = [.failure(.replacedGone), .failure(.duplicate), .failure(.replacedGone)]
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in answers.count > 1 ? answers.removeFirst() : answers[0] }
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        let written = await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, agentID: "agent-1"), gesture: .assistantRow, roomID: roomID)

        #expect(written == .failed)
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedInvocations.map(\.replacesToolID) == ["t1", nil, "t2"])
        #expect(store.myLanguageStore.listenLanguage(roomID: roomID) == nil)
    }

    /// Vector callTranslation-17: a live translation for some speakers only is shown as it is and never re-armed for
    /// everyone; the screen's language row can't change it.
    @Test
    func aTranslationForSomeSpeakersIsNotWidened() async throws {
        let tool = RoomToolView(toolID: "t1", toolKind: "live_translate", triggerKind: "on_voice_call", targetLanguage: "en",
                                params: .liveTranslate(language: "en"), trigger: .onVoiceCall(speakerScope: .specificSenders(members: ["@b:h"])),
                                appliesToViewer: .notApplicable)
        let service = toolService(tools: [tool])
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        let read = try #require(try await store.read(roomID: roomID, agentID: "agent-1").get())
        #expect(read.isEnabled)
        #expect(!read.isEditable)

        #expect(await store.write(.init(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .failed)
        #expect(!service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCalled)
        #expect(!service.disableToolAnswerAgentIDRoomIDToolIDCalled)
    }

    /// Rust's read and off (SDK spiral.13, vectors callTranslation-30–50): the assistant stored for the chat has left
    /// and another own agent has a live translation. The call shows that one, never hidden, and off turns it off, reads
    /// the room again, and only then stores off.
    @Test
    func theCallShowsAnotherOwnAgentsToolAndOffTurnsItOff() async throws {
        let room = RoomToolsState(roomID: roomID,
                                  agents: [RoomToolAgentEntry(agentID: "agent-b", matrixUserID: "@assistant-b:example.org", displayName: "B",
                                                              ownerUserID: "@me:example.org", isMine: true, tools: [Self.armed("en", id: "t-b")])])
        let service = AgentPlatformServiceMock()
        room.serve(service)
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        listen.setAssistant("agent-a", roomID: roomID)
        listen.setListenLanguage("en", roomID: roomID)
        let port = NativeCallTranslationPort(service: service, memberships: MembershipsStub(),
                                             catalog: NativeCallLanguageCatalogCache(defaults: defaults(), now: Date.init),
                                             myLanguageStore: listen)

        let shown = try #require(try await port.tool(roomID: roomID).get())
        #expect(shown.isEnabled)
        #expect(shown.toolID == "t-b")
        #expect(shown.agentID == "agent-b")

        #expect(await port.setTool(NativeCallTranslationTool(isEnabled: false, language: "", agentID: "agent-b"), isLanguage: false, roomID: roomID) == .stored(blocked: nil))

        #expect(service.disableToolAnswerAgentIDRoomIDToolIDReceivedInvocations.map(\.toolID) == ["t-b"])
        #expect(service.disableToolAnswerAgentIDRoomIDToolIDReceivedInvocations.map(\.agentID) == ["agent-b"])
        #expect(service.fetchRoomToolsRoomIDCallsCount == 3, "the read, the store's read and the read before storing off")
        #expect(!service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCalled)
        #expect(listen.listenLanguage(roomID: roomID) == nil)
    }

    /// Off means every own agent's live translation: both go, in room order, the room is read again, and only then is
    /// off stored on the device.
    @Test
    func offTurnsOffBothOwnToolsThenReadsTheRoomAgain() async {
        let service = AgentPlatformServiceMock()
        RoomToolsState(roomID: roomID, agents: [Self.ownAgent(tools: [Self.armed("en", id: "t1")]),
                                                Self.otherOwnAgent(tools: [Self.armed("uk", id: "t2")])]).serve(service)
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        listen.setListenLanguage("en", roomID: roomID)
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: listen)

        #expect(await store.write(.init(isEnabled: false, language: "", agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .stored(blocked: nil))

        let disables = service.disableToolAnswerAgentIDRoomIDToolIDReceivedInvocations
        #expect(disables.map(\.toolID) == ["t1", "t2"])
        #expect(disables.map(\.agentID) == ["agent-1", "agent-2"])
        #expect(service.fetchRoomToolsRoomIDCallsCount == 2, "the store's read and the read before storing off")
        #expect(listen.listenLanguage(roomID: roomID) == nil)
    }

    /// The read before storing off finds one armed meanwhile (another device of the person): it goes too, and one
    /// more read must show none before off is stored.
    @Test
    func offTurnsOffOneArmedMeanwhileOnTheSecondPass() async {
        let service = AgentPlatformServiceMock()
        var reads = 0
        service.fetchRoomToolsRoomIDClosure = { [roomID] _ in
            reads += 1
            let tools = switch reads {
            case 1: [Self.armed("en", id: "t1")]
            case 2: [Self.armed("uk", id: "t3")]
            default: [RoomToolView]()
            }
            return .success(RoomToolsView(roomID: roomID, agents: [Self.ownAgent(tools: tools)]))
        }
        service.disableToolAnswerAgentIDRoomIDToolIDReturnValue = PlatformAnswer(status: 200, body: #"{"status":"applied","action_log_id":"l1"}"#)
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        listen.setListenLanguage("en", roomID: roomID)
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: listen)

        #expect(await store.write(.init(isEnabled: false, language: "", agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .stored(blocked: nil))

        #expect(service.disableToolAnswerAgentIDRoomIDToolIDReceivedInvocations.map(\.toolID) == ["t1", "t3"])
        #expect(reads == 3)
        #expect(listen.listenLanguage(roomID: roomID) == nil)
    }

    /// Review (lane BW): off failed on the second own tool, the first already gone. The Tools screen reads the room
    /// again and shows what is left, the other agent's tool, named as that agent's, and says the save failed.
    @Test
    func offFailingOnTheSecondToolShowsWhatIsLeft() async throws {
        let service = AgentPlatformServiceMock()
        let room = RoomToolsState(roomID: roomID, agents: [Self.ownAgent(tools: [Self.armed("en", id: "t1")]),
                                                           Self.otherOwnAgent(tools: [Self.armed("uk", id: "t2")])])
        room.failing = ["t2"]
        room.serve(service)
        let viewModel = try await toolsScreen(service, agentID: "agent-1", agentName: "My assistant")
        #expect(viewModel.context.viewState.tool.toolID == "t1")

        viewModel.context.send(viewAction: .setEnabled(false))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.disableToolAnswerAgentIDRoomIDToolIDReceivedInvocations.map(\.toolID) == ["t1", "t2"])
        #expect(viewModel.context.viewState.isSaveFailed)
        #expect(viewModel.context.viewState.tool.isEnabled, "the tool left on is shown, not the one put back")
        #expect(viewModel.context.viewState.tool.toolID == "t2")
        #expect(viewModel.context.viewState.agentDisplayName == "Other assistant")
    }

    /// Review (lane BW): the chat's Tools opened for one assistant, while another own assistant holds the chat's
    /// translation. The screen shows that tool under that assistant's name, and a change edits it on that assistant:
    /// it never names one and acts on another.
    @Test
    func theToolsScreenNamesAndEditsTheAgentTheReadChose() async throws {
        let service = AgentPlatformServiceMock()
        RoomToolsState(roomID: roomID, agents: [Self.ownAgent(tools: []),
                                                Self.otherOwnAgent(tools: [Self.armed("en", id: "t2")])]).serve(service)
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())
        let viewModel = try await toolsScreen(service, agentID: "agent-1", agentName: "My assistant")
        #expect(viewModel.context.viewState.tool.agentID == "agent-2")
        #expect(viewModel.context.viewState.agentDisplayName == "Other assistant")

        viewModel.context.send(viewAction: .setLanguage("uk"))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        let arm = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(arm.agentID == "agent-2")
        #expect(arm.replacesToolID == "t2")
        #expect(viewModel.context.viewState.agentDisplayName == "Other assistant")
    }

    /// With no tool anywhere the screen names the assistant it was opened for, and arms on it.
    @Test
    func theToolsScreenWithNoToolNamesAndArmsItsOwnAgent() async throws {
        let service = AgentPlatformServiceMock()
        RoomToolsState(roomID: roomID, agents: [Self.otherOwnAgent(tools: []), Self.ownAgent(tools: [])]).serve(service)
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())
        let viewModel = try await toolsScreen(service, agentID: "agent-1", agentName: "My assistant")
        #expect(viewModel.context.viewState.agentDisplayName == "My assistant")

        viewModel.context.send(viewAction: .setEnabled(true))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments?.agentID == "agent-1")
    }

    /// Review (lane BW): a store refused after the room changed elsewhere (another device moved the translation to
    /// Portuguese). The Tools screen reads the room again and shows that, not the language it had before, and says the
    /// save failed.
    @Test
    func aFailedStoreOnTheToolsScreenShowsTheRoomReadAgain() async throws {
        let service = AgentPlatformServiceMock()
        var language = "en"
        service.fetchRoomToolsRoomIDClosure = { [roomID] _ in
            .success(RoomToolsView(roomID: roomID, agents: [Self.ownAgent(tools: [Self.armed(language, id: "t1")])]))
        }
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in
            language = "pt-BR"
            return .failure(.forbidden)
        }
        let viewModel = try await toolsScreen(service, agentID: "agent-1", agentName: "My assistant")
        let readsBefore = service.fetchRoomToolsRoomIDCallsCount

        viewModel.context.send(viewAction: .setLanguage("uk"))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.fetchRoomToolsRoomIDCallsCount == readsBefore + 2, "the store's read and the read after it failed")
        #expect(viewModel.context.viewState.isSaveFailed)
        #expect(viewModel.context.viewState.tool.language == "pt-BR")
        #expect(viewModel.context.viewState.tool.isEnabled)
    }

    /// Review (lane BW): the screen named another own assistant, whose tool it showed; the store failed and that tool
    /// is gone meanwhile. The read again finds none, so the screen names the assistant it was opened for again.
    @Test
    func aFailedStoreWhoseReadFindsNoToolNamesTheScreensOwnAgentAgain() async throws {
        let service = AgentPlatformServiceMock()
        var otherTools = [Self.armed("en", id: "t2")]
        service.fetchRoomToolsRoomIDClosure = { [roomID] _ in
            .success(RoomToolsView(roomID: roomID, agents: [Self.ownAgent(tools: []), Self.otherOwnAgent(tools: otherTools)]))
        }
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in
            otherTools = []
            return .failure(.forbidden)
        }
        let viewModel = try await toolsScreen(service, agentID: "agent-1", agentName: "My assistant")
        #expect(viewModel.context.viewState.agentDisplayName == "Other assistant")

        viewModel.context.send(viewAction: .setLanguage("uk"))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(viewModel.context.viewState.isSaveFailed)
        #expect(!viewModel.context.viewState.tool.isEnabled)
        #expect(viewModel.context.viewState.agentDisplayName == "My assistant")
    }

    /// Review (lane BW): a change made while the screen reads the room again after a failed store wins over the read,
    /// as it does after a save: it is stored once, shown, and the next change is stored once too.
    @Test
    func aChangeDuringTheReadAfterAFailedStoreIsStoredOnce() async throws {
        let service = AgentPlatformServiceMock()
        var language = "en"
        var hasFailed = false
        var viewModel: CallTranslationToolScreenViewModel?
        service.fetchRoomToolsRoomIDClosure = { [roomID] _ in
            if hasFailed, let screen = viewModel {
                hasFailed = false
                // The person's tap, while the read is out.
                screen.context.send(viewAction: .setLanguage("zh-Hans"))
            }
            return .success(RoomToolsView(roomID: roomID, agents: [Self.ownAgent(tools: [Self.armed(language, id: "t1")])]))
        }
        var arms = 0
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, params, _, _ in
            arms += 1
            guard arms > 1 else {
                hasFailed = true
                return .failure(.forbidden)
            }
            if case .liveTranslate(let armed) = params { language = armed }
            return .success(())
        }
        viewModel = try await toolsScreen(service, agentID: "agent-1", agentName: "My assistant")
        let screen = try #require(viewModel)

        screen.context.send(viewAction: .setLanguage("uk"))
        try await deferFulfillment(screen.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(arms == 2, "the refused store, then the change made during the read")
        #expect(language == "zh-Hans")
        #expect(screen.context.viewState.tool.language == "zh-Hans", "the read didn't put the change back")
        #expect(!screen.context.viewState.isSaveFailed)

        screen.context.send(viewAction: .setLanguage("en"))
        try await deferFulfillment(screen.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(arms == 3, "no change was left waiting to be stored again")
        #expect(screen.context.viewState.tool.language == "en")
    }

    /// The turn-off's answer goes to Rust as it came: a `202 awaiting_consent` is not off, so off fails and nothing is
    /// stored on the device.
    @Test
    func aTurnOffAwaitingConsentIsNotOff() async {
        let service = toolService(tools: [Self.armed("uk")])
        service.disableToolAnswerAgentIDRoomIDToolIDClosure = { _, _, _ in
            PlatformAnswer(status: 202, body: #"{"status":"awaiting_consent","action_log_id":"l1"}"#)
        }
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        listen.setListenLanguage("uk", roomID: roomID)
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: listen)

        #expect(await store.write(.init(isEnabled: false, language: "", agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .failed)

        #expect(service.disableToolAnswerAgentIDRoomIDToolIDCallsCount == 1)
        #expect(listen.listenLanguage(roomID: roomID) == "uk")
    }

    /// No answer at all reaches Rust as status `0` with no body: not off.
    @Test
    func aTurnOffWithNoAnswerIsNotOff() async {
        let service = toolService(tools: [Self.armed("uk")])
        service.disableToolAnswerAgentIDRoomIDToolIDClosure = { _, _, _ in PlatformAnswer(status: 0, body: "") }
        let store = NativeCallTranslationToolStore(service: service, myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" })

        #expect(await store.write(.init(isEnabled: false, language: "", agentID: "agent-1"), gesture: .assistantRow, roomID: roomID) == .failed)
        #expect(service.fetchRoomToolsRoomIDCallsCount == 1, "no read again after a failed turn-off")
    }

    /// The screen: never set up, it shows my language, explicitly; switching on stores that concrete code and arms.
    @Test
    func theScreenStoresMyLanguageAsAConcreteCode() async throws {
        let service = ToolServiceStub()
        let viewModel = CallTranslationToolScreenViewModel(service: service,
                                                           myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "pt_BR" },
                                                           cachedCatalog: catalog.map { .init(code: $0, displayName: $0) })
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }
        try await loaded.fulfill()
        #expect(viewModel.context.viewState.tool == NativeCallTranslationTool(language: "pt-BR"))

        let saved = deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }
        viewModel.context.send(viewAction: .setEnabled(true))
        try await saved.fulfill()

        #expect(service.stored.last == NativeCallTranslationTool(isEnabled: true, language: "pt-BR", translatesIfNobodyDoes: true))
        #expect(viewModel.context.viewState.tool.translatesIfNobodyDoes)
    }

    /// A refused change is put back and said.
    @Test
    func aRefusedChangeIsPutBack() async throws {
        let service = ToolServiceStub()
        service.isStoring = false
        let viewModel = CallTranslationToolScreenViewModel(service: service,
                                                           myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" },
                                                           cachedCatalog: catalog.map { .init(code: $0, displayName: $0) })
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }
        try await loaded.fulfill()

        let failed = deferFulfillment(viewModel.context.observe(\.viewState.isSaveFailed)) { $0 }
        viewModel.context.send(viewAction: .setEnabled(true))
        try await failed.fulfill()

        #expect(!viewModel.context.viewState.tool.isEnabled)
    }

    /// Operator, 2026-12-22: with no assistant to translate, the first switch-on wants one all the same and the tool stays
    /// on to listen, the assistant's row off with the reason. A tap on the row asks again, and the reason stands until Rust
    /// has another word.
    @Test
    func aToolOnOnlyToListenSaysWhyAtTheAssistantsRow() async throws {
        let service = ToolServiceStub()
        service.nextAnswer = .stored(blocked: .noAssistant)
        let viewModel = try await loadedToolScreen(service)

        viewModel.context.send(viewAction: .setEnabled(true))
        #expect(viewModel.context.viewState.tool.translatesIfNobodyDoes, "asked for the assistant too")
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(viewModel.context.viewState.tool.isEnabled)
        #expect(!viewModel.context.viewState.tool.translatesIfNobodyDoes)
        #expect(viewModel.context.viewState.blocked == .noAssistant)
        #expect(viewModel.context.viewState.blocked?.reason == UntranslatedL10n.screenNativeCallTranslationToolNoAssistant)
        #expect(!viewModel.context.viewState.isSaveFailed)
        #expect(viewModel.context.viewState.reasonsGiven == 1, "VoiceOver says it")

        // Another language says nothing new about the assistant.
        viewModel.context.send(viewAction: .setLanguage("en"))
        #expect(viewModel.context.viewState.blocked == .noAssistant)
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()
        #expect(viewModel.context.viewState.blocked == .noAssistant)
        #expect(viewModel.context.viewState.reasonsGiven == 1)

        // A tap that comes to the same says so again.
        service.nextAnswer = .stored(blocked: .noAssistant)
        viewModel.context.send(viewAction: .setTranslatesIfNobodyDoes(true))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()
        #expect(viewModel.context.viewState.blocked == .noAssistant)
        #expect(viewModel.context.viewState.reasonsGiven == 2)

        viewModel.context.send(viewAction: .setTranslatesIfNobodyDoes(true))
        #expect(viewModel.context.viewState.blocked == .noAssistant)
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()
        #expect(viewModel.context.viewState.tool.translatesIfNobodyDoes)
        #expect(viewModel.context.viewState.blocked == nil)
        #expect(service.changes == [.main, .language, .assistantRow, .assistantRow])
    }

    /// A read says by itself that no assistant of theirs is in the chat; off, it says no reason.
    @Test
    func aReadSaysThatThereIsNoAssistant() async throws {
        let service = ToolServiceStub()
        service.tool = NativeCallTranslationTool(isEnabled: true, language: "uk", blocked: .noAssistant)
        let viewModel = try await loadedToolScreen(service)
        #expect(viewModel.context.viewState.blocked == .noAssistant)

        viewModel.context.send(viewAction: .setEnabled(false))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()
        #expect(!viewModel.context.viewState.tool.isEnabled)
        #expect(viewModel.context.viewState.blocked == nil)
    }

    /// The armed tool refused another language: it runs as it did and is shown so, with the reason and no failure.
    @Test
    func aRefusedLanguageLeavesTheToolAsItWas() async throws {
        let service = ToolServiceStub()
        let armed = NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, toolID: "t1", agentID: "agent-1")
        service.tool = armed
        service.nextAnswer = .refused(.aiNotAllowed)
        let viewModel = try await loadedToolScreen(service)

        viewModel.context.send(viewAction: .setLanguage("en"))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(viewModel.context.viewState.tool == armed)
        #expect(viewModel.context.viewState.blocked == .aiNotAllowed)
        #expect(!viewModel.context.viewState.isSaveFailed)
    }

    /// A language picked while the switch-on is being stored is a store of its own, for the language alone, and goes on
    /// from what the switch-on came to.
    @Test
    func aLanguagePickedDuringTheSwitchOnIsALanguageAlone() async throws {
        let service = ToolServiceStub()
        service.nextAnswer = .stored(blocked: .capReached)
        let viewModel = try await loadedToolScreen(service)

        viewModel.context.send(viewAction: .setEnabled(true))
        viewModel.context.send(viewAction: .setLanguage("en"))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.changes == [.main, .language])
        #expect(service.stored.last?.translatesIfNobodyDoes == false)
        #expect(viewModel.context.viewState.tool.language == "en")
        #expect(viewModel.context.viewState.blocked == .capReached)
    }

    /// A second change while the first is being stored isn't dropped: it shows at once and is stored right after.
    @Test
    func aChangeDuringASaveIsStoredAfterIt() async throws {
        let service = ToolServiceStub()
        let viewModel = CallTranslationToolScreenViewModel(service: service,
                                                           myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" },
                                                           cachedCatalog: catalog.map { .init(code: $0, displayName: $0) })
        try await deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }.fulfill()

        // Both on the main actor before the first store runs: the second meets the save under way.
        viewModel.context.send(viewAction: .setEnabled(true))
        #expect(viewModel.context.viewState.isSaving)
        viewModel.context.send(viewAction: .setTranslatesIfNobodyDoes(false))
        #expect(viewModel.context.viewState.tool.translatesIfNobodyDoes == false, "the second switch doesn't snap back")

        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.stored.count == 2)
        #expect(service.stored.last?.isEnabled == true)
        #expect(service.stored.last?.translatesIfNobodyDoes == false)
        #expect(viewModel.context.viewState.tool.translatesIfNobodyDoes == false)
        #expect(!viewModel.context.viewState.isSaveFailed)
    }

    /// A change made while the save reads the tool back isn't lost to that read: it is stored next, once.
    @Test
    func aChangeDuringTheReadBackIsStored() async throws {
        let service = ToolServiceStub()
        let viewModel = try await loadedToolScreen(service)

        service.holdsNextRead = true
        viewModel.context.send(viewAction: .setEnabled(true))
        try await Self.waitUntil { service.isReadHeld }
        #expect(service.stored.count == 1)
        viewModel.context.send(viewAction: .setTranslatesIfNobodyDoes(false))
        service.releaseRead()
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.stored.count == 2)
        #expect(service.stored.last?.translatesIfNobodyDoes == false)
        #expect(viewModel.context.viewState.tool.translatesIfNobodyDoes == false, "the switch doesn't snap back")

        // Nothing stale waits: the next change is written once.
        viewModel.context.send(viewAction: .setTranslatesIfNobodyDoes(true))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()
        #expect(service.stored.count == 3)
    }

    /// A refused save puts back the tool before it, with the change that waited on it, and says so; nothing waits on.
    @Test
    func aRefusedSaveTakesTheWaitingChangeWithIt() async throws {
        let service = ToolServiceStub()
        service.isStoring = false
        let viewModel = try await loadedToolScreen(service)

        viewModel.context.send(viewAction: .setEnabled(true))
        viewModel.context.send(viewAction: .setTranslatesIfNobodyDoes(false))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(viewModel.context.viewState.isSaveFailed)
        #expect(viewModel.context.viewState.tool == NativeCallTranslationTool(language: "uk"))

        service.isStoring = true
        viewModel.context.send(viewAction: .setLanguage("en"))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()
        #expect(service.stored.count == 1, "the refused change didn't come back to be written")
    }

    /// Only the first switch-on chooses «translate if nobody does»: switched off and on again before the first save
    /// lands, the person's own choice since stays.
    @Test
    func aSecondSwitchOnKeepsThePersonsChoice() async throws {
        let service = ToolServiceStub()
        let viewModel = try await loadedToolScreen(service)

        viewModel.context.send(viewAction: .setEnabled(true))
        viewModel.context.send(viewAction: .setTranslatesIfNobodyDoes(false))
        viewModel.context.send(viewAction: .setEnabled(false))
        viewModel.context.send(viewAction: .setEnabled(true))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.stored.last == NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: false))
    }

    /// A first switch-on that was refused (offline) leaves nothing stored: the next switch-on is the first again and
    /// keeps the promise of the tool's name.
    @Test
    func aRefusedFirstSwitchOnLeavesTheNextOneFirst() async throws {
        let service = ToolServiceStub()
        service.isStoring = false
        let viewModel = try await loadedToolScreen(service)

        viewModel.context.send(viewAction: .setEnabled(true))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()
        #expect(viewModel.context.viewState.isSaveFailed)

        service.isStoring = true
        viewModel.context.send(viewAction: .setEnabled(true))
        try await deferFulfillment(viewModel.context.observe(\.viewState.isSaving)) { !$0 }.fulfill()

        #expect(service.stored.last == NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true))
    }

    // MARK: - Helpers

    private func loadedToolScreen(_ service: ToolServiceStub) async throws -> CallTranslationToolScreenViewModel {
        let viewModel = CallTranslationToolScreenViewModel(service: service,
                                                           myLanguageStore: NativeCallMyLanguageStore(defaults: defaults()) { "uk" },
                                                           cachedCatalog: catalog.map { .init(code: $0, displayName: $0) })
        try await deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }.fulfill()
        return viewModel
    }

    /// The person's AI consent as the store's question needs it, read once as a screen would have.
    private func consent(_ service: AgentPlatformServiceMock,
                         asker: ToolAIConsentAskerStub,
                         account: AccountSettings = UserSettings.mock().account) async -> CallTranslationAIConsent {
        let agents = AgentsStore.standalone(service: service)
        if service.fetchAIConsentReturnValue != nil {
            await agents.reread(.aiConsent)
        }
        return CallTranslationAIConsent(store: agents, asker: asker, accountSettings: account)
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    private func defaults() -> UserDefaults {
        let suite = "CallTranslationLanguageAndToolTests.\(UUID().uuidString)"
        return UserDefaults(suiteName: suite) ?? .standard
    }

    /// The room's tools as the backend holds them: a turn-off takes the tool out, so the read after it shows it gone.
    private func toolService(tools: [RoomToolView]) -> AgentPlatformServiceMock {
        let service = AgentPlatformServiceMock()
        RoomToolsState(roomID: roomID, agents: [Self.ownAgent(tools: tools)]).serve(service)
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())
        return service
    }

    /// The chat's Tools screen for `agentID`, with the real store over `service`, loaded.
    private func toolsScreen(_ service: AgentPlatformServiceMock, agentID: String, agentName: String) async throws -> CallTranslationToolScreenViewModel {
        service.voiceLanguagesReturnValue = .success(catalog.map { .init(code: $0, displayName: $0) })
        let listen = NativeCallMyLanguageStore(defaults: defaults()) { "uk" }
        let toolService = CallTranslationToolService(roomID: roomID, agentID: agentID, service: service,
                                                     catalog: NativeCallLanguageCatalogCache(defaults: defaults(), now: Date.init),
                                                     myLanguageStore: listen)
        let viewModel = CallTranslationToolScreenViewModel(service: toolService, myLanguageStore: listen,
                                                           cachedCatalog: catalog.map { .init(code: $0, displayName: $0) },
                                                           agentDisplayName: agentName)
        try await deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }.fulfill()
        return viewModel
    }

    private static func otherOwnAgent(tools: [RoomToolView]) -> RoomToolAgentEntry {
        RoomToolAgentEntry(agentID: "agent-2", matrixUserID: "@assistant-me-2:example.org", displayName: "Other assistant",
                           ownerUserID: "@me:example.org", isMine: true, tools: tools)
    }

    private static func ownAgent(tools: [RoomToolView]) -> RoomToolAgentEntry {
        RoomToolAgentEntry(agentID: "agent-1", matrixUserID: "@assistant-me:example.org", displayName: "My assistant",
                           ownerUserID: "@me:example.org", isMine: true, tools: tools)
    }

    private static func armed(_ language: String, id: String = "tool-1") -> RoomToolView {
        RoomToolView(toolID: id, toolKind: "live_translate", triggerKind: "on_voice_call", targetLanguage: language,
                     params: .liveTranslate(language: language), trigger: .onVoiceCall(speakerScope: .anyone),
                     safeSliceSalt: "0", appliesToViewer: .notApplicable)
    }
}

/// A room's tools that a turn-off changes, answered as the backend answers: `200 applied`, or `500` for a tool in
/// `failing`, which stays.
private final class RoomToolsState {
    private let roomID: String
    private var agents: [RoomToolAgentEntry]
    var failing: Set<String> = []

    init(roomID: String, agents: [RoomToolAgentEntry]) {
        self.roomID = roomID
        self.agents = agents
    }

    func serve(_ service: AgentPlatformServiceMock) {
        service.fetchRoomToolsRoomIDClosure = { [self] _ in .success(RoomToolsView(roomID: roomID, agents: agents)) }
        service.disableToolAnswerAgentIDRoomIDToolIDClosure = { [self] agentID, _, toolID in
            guard !failing.contains(toolID) else {
                return PlatformAnswer(status: 500, body: #"{"type":"/errors/internal","title":"t","status":500}"#)
            }
            agents = agents.map { agent in
                guard agent.agentID == agentID else { return agent }
                return RoomToolAgentEntry(agentID: agent.agentID, matrixUserID: agent.matrixUserID, displayName: agent.displayName,
                                          ownerUserID: agent.ownerUserID, isMine: agent.isMine,
                                          tools: agent.tools.filter { $0.toolID != toolID })
            }
            return PlatformAnswer(status: 200, body: #"{"status":"applied","action_log_id":"l1"}"#)
        }
    }
}

/// Call memberships that say nothing.
private final class MembershipsStub: NativeCallMembershipLanguagesProtocol {
    func languages() async -> [String: String]? {
        [:]
    }

    func publish(_ language: String) async -> Bool {
        true
    }
}

private final class ToolServiceStub: CallTranslationToolServiceProtocol {
    var tool: NativeCallTranslationTool?
    var isStoring = true
    /// Answers the next store with this instead of storing.
    var nextAnswer: NativeCallTranslationToolWrite?
    /// Holds the next read until `releaseRead()`: a change can then land during a save's read-back.
    var holdsNextRead = false
    private(set) var stored: [NativeCallTranslationTool] = []
    private(set) var changes: [NativeCallTranslationToolChange] = []
    private var heldRead: CheckedContinuation<Void, Never>?

    var isReadHeld: Bool {
        heldRead != nil
    }

    func releaseRead() {
        heldRead?.resume()
        heldRead = nil
    }

    func languages() async -> [SpiralCatalogLanguage]? {
        nil
    }

    func translationTool() async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        if holdsNextRead {
            holdsNextRead = false
            await withCheckedContinuation { heldRead = $0 }
        }
        return .success(tool)
    }

    func storeTranslationTool(_ tool: NativeCallTranslationTool,
                              change: NativeCallTranslationToolChange,
                              consent: CallTranslationAIConsent?) async -> NativeCallTranslationToolWrite {
        changes.append(change)
        var tool = tool
        tool.blocked = nil // A read's word, not what is wanted.
        if let answer = nextAnswer {
            nextAnswer = nil
            // Only listening is stored, as the platform's read then says.
            if case .stored(let blocked) = answer {
                stored.append(tool)
                self.tool = NativeCallTranslationTool(isEnabled: true, language: tool.language, blocked: blocked == .noAssistant ? blocked : nil)
            }
            return answer
        }
        guard isStoring else { return .failed }
        stored.append(tool)
        self.tool = tool.isEnabled ? tool : nil
        return .stored(blocked: nil)
    }
}

#if DEBUG || SPIRAL_STAGING
/// The platform's catalog, read only once the test says it arrived.
@MainActor
private final class LateCatalogPort: NativeCallTranslationPortProtocol {
    var catalog: [SpiralCatalogLanguage]?
    private(set) var published: [String] = []

    func languages() async -> [SpiralCatalogLanguage]? {
        catalog
    }

    func publishMyLanguage(_ language: String, roomID: String) async -> Bool {
        published.append(language)
        return true
    }

    func tool(roomID: String) async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        .success(nil)
    }

    func setTool(_ tool: NativeCallTranslationTool, isLanguage: Bool, roomID: String) async -> NativeCallTranslationToolWrite {
        .failed
    }
}
#endif
