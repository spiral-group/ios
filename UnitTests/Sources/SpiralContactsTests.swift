//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): the session's contacts go with its account, and what goes over the wire.
//

import AgentPlatformClient
import Contacts
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct SpiralContactsTests {
    private let storage = TemporaryContactMatchFiles()
    private let userSessionStore = UserSessionStoreMock()
    private let recents = IsolatedRecents()
    private let platform = FakePhonePlatform()
    private static let alice = "@alice:matrix.org"
    private static let bob = "@bob:matrix.org"
    
    // MARK: - The account goes
    
    @Test
    func signingOutTakesTheAccountsMatchesAndNoOther() async throws {
        let manager = makeManager()
        manager.addNewSession(makeSession(Self.alice))
        manager.addNewSession(makeSession(Self.bob))
        keepAMatch(of: Self.alice)
        keepAMatch(of: Self.bob)
        recents.routing.matchedCalls.note("called-by-alice", userID: Self.alice)
        recents.routing.matchedCalls.note("called-by-bob", userID: Self.bob)
        
        await manager.logout(userID: Self.alice)
        
        #expect(try matches(of: Self.alice).isEmpty)
        #expect(try matches(of: Self.bob).count == 1)
        #expect(storage.names.count == 1)
        #expect(recents.routing.matchedCalls.donationsToDelete == ["called-by-alice"], "the calls donated under the book's numbers go too")
        #expect(recents.routing.matchedCalls.matchIDs(of: Self.bob) == ["called-by-bob"])
    }
    
    /// A refused token ends in a sign-out whose requests can take long; the matches don't wait for them.
    @Test
    func aRefusedTokenTakesTheMatchesBeforeAnythingIsWaitedFor() async throws {
        let manager = makeManager()
        let clientProxy = ClientProxyMock(.init(userID: Self.alice))
        let session = makeSession(clientProxy)
        manager.addNewSession(session)
        keepAMatch(of: Self.alice)
        var keptAtLogout: Int?
        clientProxy.pauseServicesClosure = { [storage] in keptAtLogout = keptAtLogout ?? storage.names.count }
        
        session.callbacks.send(.didReceiveAuthError)
        for _ in 0..<300 where manager.userIDs.contains(Self.alice) {
            try await Task.sleep(for: .milliseconds(10))
        }
        
        #expect(keptAtLogout == 0)
        #expect(storage.names.isEmpty)
    }
    
    @Test
    func anAccountThatCannotBeRestoredTakesItsMatches() async {
        keepAMatch(of: Self.alice)
        userSessionStore.restoreUserSessionUserIDReturnValue = .failure(.failedRestoringLogin)
        await makeManager(userIDs: [Self.alice]).restoreSessions()
        #expect(storage.names.isEmpty)
    }
    
    @Test
    func aLaunchRemovesWhatASignOutCutShortLeft() throws {
        keepAMatch(of: Self.alice)
        keepAMatch(of: Self.bob)
        _ = makeManager(userIDs: [Self.bob])
        #expect(try matches(of: Self.alice).isEmpty)
        #expect(try matches(of: Self.bob).count == 1)
    }
    
    /// A forgotten PIN: the app's data are wiped.
    @Test
    func aResetTakesEveryAccountsFileAndKey() {
        let manager = makeManager()
        let session = makeSession(Self.alice)
        manager.addNewSession(session)
        keepAMatch(of: Self.alice)
        keepAMatch(of: Self.bob)
        recents.routing.matchedCalls.note("1", userID: Self.alice)
        #expect(storage.keyAccessibilities.count == 2)
        
        manager.reset()
        
        #expect(storage.names.isEmpty)
        #expect(storage.keyAccessibilities.isEmpty)
        #expect(session.contacts?.lookup.statePublisher.value.matches.isEmpty == true)
        #expect(recents.routing.matchedCalls.donationsToDelete == ["1"])
    }
    
    @Test
    func clearingTheCacheTakesTheMatchesAndKeepsTheConsent() async throws {
        let manager = makeManager()
        let clientProxy = ClientProxyMock(.init(userID: Self.alice))
        clientProxy.clearCachesReturnValue = .success(())
        keepAMatch(of: Self.alice)
        let session = makeSession(clientProxy)
        manager.addNewSession(session)
        #expect(session.contacts?.lookup.statePublisher.value.matches.count == 1)
        recents.routing.matchedCalls.note("1", userID: Self.alice)
        let callKitService = CallKitService(callProvider: CXProviderMock(.init()), roomRouting: recents.routing)
        callKitService.observeSessions(manager.sessionsPublisher) { [manager] in manager.userIDs }
        #expect(recents.routing.matchedCalls.donationsToDelete.isEmpty)
        userSessionStore.restoreUserSessionUserIDClosure = { _ in .success(makeSession(Self.alice)) }
        
        await manager.clearCaches(userID: Self.alice)
        
        #expect(try matches(of: Self.alice).isEmpty)
        #expect(manager.session(for: Self.alice)?.contacts?.lookup.statePublisher.value.isPrivacyNoteAccepted == true)
        #expect(manager.session(for: Self.alice)?.contacts?.lookup.statePublisher.value.matches.isEmpty == true)
        #expect(recents.routing.matchedCalls.donationsToDelete == ["1"], "the calls donated under the book's numbers go with the matches")
        _ = callKitService
    }
    
    @Test
    func theNumberIsReadOnceWhenTheSessionIsShown() async throws {
        let contacts = makeContacts(ClientProxyMock(.init(userID: Self.alice)))
        #expect(platform.requests.isEmpty, "not for an account that isn't shown")
        platform.statusAnswer = .noAnswer(mayHaveBeenSent: false)
        contacts.sessionShown()
        try await eventually { platform.statusReads == 1 }
        try await Task.sleep(for: .milliseconds(50))
        platform.statusAnswer = nil
        contacts.sessionShown()
        try await eventually { contacts.number.statePublisher.value != .unknown }
        contacts.sessionShown()
        try await Task.sleep(for: .milliseconds(50))
        #expect(platform.statusReads == 2, "again only while it couldn't be read")
    }
    
    // MARK: - Over the wire
    
    @Test
    func theRequestsAreTheContracts() async throws {
        let testID = UUID().uuidString
        let service = try makeService(testID)
        PhoneURLProtocol.answers.withLock { $0[testID] = .init(status: 200, body: "{}", failure: nil) }
        
        for request in [PhoneLookupRequest.readNumber, .setFindable(false), .removeNumber, .lookup(hashes: ["a-_", "b"])] {
            #expect(await service.phoneLookupAnswer(to: request) == .http(status: 200, body: "{}"))
        }
        
        let sent = try #require(PhoneURLProtocol.requests.withLock { $0[testID] })
        #expect(sent.map(\.line) == ["GET /api/v1/me/phone", "PATCH /api/v1/me/phone", "DELETE /api/v1/me/phone", "POST /api/v1/contacts/lookup"])
        #expect(sent.map(\.body) == ["", #"{"discoverable":false}"#, "", #"{"hashes":["a-_","b"]}"#])
        #expect(sent.allSatisfy { $0.authorization == "Bearer mat_test" })
    }
    
    /// The server may have counted it, and it counts again.
    @Test
    func nothingIsSentTwice() async throws {
        for (failure, mayHaveBeenSent) in [(URLError.Code.networkConnectionLost, true), (.timedOut, true), (.notConnectedToInternet, false), (.cannotConnectToHost, false)] {
            let testID = UUID().uuidString
            let service = try makeService(testID)
            PhoneURLProtocol.answers.withLock { $0[testID] = .init(status: 0, body: "", failure: failure) }
            #expect(await service.phoneLookupAnswer(to: .lookup(hashes: ["a"])) == .noAnswer(mayHaveBeenSent: mayHaveBeenSent))
            #expect(PhoneURLProtocol.requests.withLock { $0[testID]?.count } == 1)
        }
        let testID = UUID().uuidString
        let service = try makeService(testID)
        PhoneURLProtocol.answers.withLock { $0[testID] = .init(status: 503, body: "busy", failure: nil) }
        #expect(await service.phoneLookupAnswer(to: .lookup(hashes: ["a"])) == .http(status: 503, body: "busy"))
        #expect(PhoneURLProtocol.requests.withLock { $0[testID]?.count } == 1)
        
        // How long the server asks to wait goes to Rust with the answer; a date counts as none.
        for (header, seconds) in [("120", UInt32(120)), ("Wed, 23 Dec 2026 00:00:00 GMT", nil)] {
            PhoneURLProtocol.answers.withLock { $0[testID] = .init(status: 503, body: "busy", failure: nil, retryAfter: header) }
            #expect(await service.phoneLookupAnswer(to: .lookup(hashes: ["a"])) == .http(status: 503, body: "busy", retryAfterS: seconds))
        }
    }
    
    /// Only the homeserver's own «not found» takes a match away, so its code has to come through.
    @Test
    func aProfilesRefusalKeepsItsCodeAndAnyOtherErrorIsNoAnswer() async throws {
        let client = ClientSDKMock(.init(userID: Self.alice))
        let clientProxy = try await ClientProxy(client: client,
                                                networkMonitor: NetworkMonitorMock(.init()),
                                                userSettings: AppSettings.volatile().userSettings(for: Self.alice),
                                                analyticsService: AnalyticsServiceMock(.init()))
        for code in ["M_NOT_FOUND", "M_FORBIDDEN"] {
            client.getProfileUserIdThrowableError = ClientError.MatrixApi(kind: .notFound, code: code, msg: "", details: nil)
            #expect(await clientProxy.spiralContactProfile(for: "@olena:spiral.md") == .refused(errcode: code))
        }
        client.getProfileUserIdThrowableError = ClientError.Generic(msg: "M_NOT_FOUND", details: nil)
        #expect(await clientProxy.spiralContactProfile(for: "@olena:spiral.md") == .noAnswer)
        client.getProfileUserIdThrowableError = nil
        client.getProfileUserIdReturnValue = .init(userId: "@olena:spiral.md", displayName: nil, avatarUrl: nil, status: nil, call: nil)
        #expect(await clientProxy.spiralContactProfile(for: "@olena:spiral.md") == .found)
    }
    
    // MARK: - Contacts
    
    @Test
    func everyAnswerOfTheSystemsIsRead() {
        #expect(SystemPhoneBook.access(for: .notDetermined) == .notAsked)
        #expect(SystemPhoneBook.access(for: .denied) == .denied)
        #expect(SystemPhoneBook.access(for: .restricted) == .denied)
        #expect(SystemPhoneBook.access(for: .limited) == .limited)
        #expect(SystemPhoneBook.access(for: .authorized) == .full)
        #expect([PhoneBookAccess.notAsked, .denied, .limited, .full].map(\.canRead) == [false, false, true, true])
    }
    
    /// Without it in the app's own Info.plist iOS ends the app at the question; the languages only translate it.
    @Test
    func theQuestionHasItsPurposeInEveryLanguage() throws {
        let bundle = Bundle.main
        #expect((bundle.infoDictionary?["NSContactsUsageDescription"] as? String)?.isEmpty == false)
        for language in ["en", "uk"] {
            let url = try #require(bundle.url(forResource: "InfoPlist", withExtension: "strings", subdirectory: nil, localization: language))
            #expect((NSDictionary(contentsOf: url)?["NSContactsUsageDescription"] as? String)?.isEmpty == false)
        }
    }
    
    // MARK: - Helpers
    
    private func makeManager(userIDs: [String] = []) -> UserSessionManager {
        userSessionStore.userIDs = userIDs
        return UserSessionManager(userSessionStore: userSessionStore,
                                  appSettings: .volatile(),
                                  notificationManager: NotificationManagerMock(),
                                  liveLocationManager: LiveLocationManagerMock(),
                                  userSessionMigrator: UserSessionMigratorMock(.init()),
                                  signposter: Signposter(),
                                  spiralAppPrivateStore: SpiralAppPrivateStore(directory: storage.directory.appending(path: "posts")),
                                  contactMatchFiles: storage.files,
                                  callKitRoomRouting: recents.routing)
    }
    
    private func makeSession(_ userID: String) -> UserSessionMock {
        makeSession(ClientProxyMock(.init(userID: userID)))
    }
    
    private func makeSession(_ clientProxy: ClientProxyMock) -> UserSessionMock {
        let session = UserSessionMock(.init(clientProxy: clientProxy))
        session.contacts = makeContacts(clientProxy)
        return session
    }
    
    private func makeContacts(_ clientProxy: ClientProxyMock) -> SpiralContacts {
        let service = AgentPlatformServiceMock()
        service.phoneLookupAnswerToClosure = { [platform] in await platform.answer(to: $0) }
        return SpiralContacts(clientProxy: clientProxy, agentPlatformService: service, phoneBook: FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]), files: storage.files)
    }
    
    private func keepAMatch(of userID: String) {
        ContactMatchStore(userID: userID, files: storage.files).update {
            $0.matches = [ContactMatch(id: "1", contactID: "olena", number: "+380501234567", userID: "@olena:spiral.md")]
            $0.isPrivacyNoteAccepted = true
        }
    }
    
    private func matches(of userID: String) throws -> [ContactMatch] {
        try ContactMatchStore(userID: userID, files: storage.files).contacts().matches
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
    
    private func makeService(_ testID: String) throws -> AgentPlatformService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PhoneURLProtocol.self]
        configuration.httpAdditionalHeaders = [PhoneURLProtocol.testIDHeader: testID]
        return try AgentPlatformService(client: AgentPlatformClient(serverURL: "https://platform.test",
                                                                    authProvider: StaticAuthTokenProvider(token: "mat_test"),
                                                                    urlSession: URLSession(configuration: configuration)))
    }
}

private nonisolated class PhoneURLProtocol: URLProtocol {
    struct Answer {
        let status: Int
        let body: String
        let failure: URLError.Code?
        var retryAfter: String?
    }
    
    struct Sent {
        let line: String
        let body: String
        let authorization: String?
    }
    
    static let testIDHeader = "X-Test-ID"
    static let answers = Mutex<[String: Answer]>([:])
    static let requests = Mutex<[String: [Sent]]>([:])
    
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }
    
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }
    
    override func startLoading() {
        let testID = request.value(forHTTPHeaderField: Self.testIDHeader) ?? ""
        let sent = Sent(line: "\(request.httpMethod ?? "") \(request.url?.path() ?? "")", body: String(decoding: body(), as: UTF8.self),
                        authorization: request.value(forHTTPHeaderField: "Authorization"))
        Self.requests.withLock { $0[testID, default: []].append(sent) }
        guard let url = request.url, let answer = Self.answers.withLock({ $0[testID] }), answer.failure == nil,
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json", "Retry-After": answer.retryAfter].compactMapValues(\.self)) else {
            let failure = Self.answers.withLock { $0[testID]?.failure } ?? .badURL
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    
    override func stopLoading() { }
    
    private func body() -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { return data }
            data.append(buffer, count: read)
        }
    }
}
