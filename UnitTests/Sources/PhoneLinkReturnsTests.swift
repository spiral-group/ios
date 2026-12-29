//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 1): which account a confirmed number goes to, and when.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
struct PhoneLinkReturnsTests {
    private let storage = TemporaryContactMatchFiles()
    private let world = World()
    private let manager = UserSessionManagerMock(.init())
    private let sessions = CurrentValueSubject<[UserSessionProtocol], Never>([])
    private let lock = PassthroughSubject<AppLockFlowCoordinatorAction, Never>()
    private let returns: PhoneLinkReturns
    
    init() {
        manager.sessionsPublisher = sessions.asCurrentValuePublisher()
        manager.sessionForClosure = { [sessions] userID in sessions.value.first { $0.clientProxy.userID == userID } }
        returns = PhoneLinkReturns(userSessionManager: manager,
                                   isAppLockEnabled: { [world] in world.hasLock },
                                   isAppClosed: { [world] in world.isClosed },
                                   files: storage.files,
                                   now: { [world] in world.now },
                                   showNumber: { [world] in world.shown.append($0) },
                                   sayRefusal: { [world] in world.refusals.append($0) })
        returns.follow(appLock: lock.eraseToAnyPublisher())
    }
    
    // MARK: - Whose it is
    
    @Test
    func theAccountThatAskedFinishesAndComesOnScreen() throws {
        let alice = signIn("@alice:spiral.md", nonce: "alice")
        let bob = signIn("@bob:spiral.md", nonce: "bob")
        try returns.receive(confirmed("bob"))
        #expect(bob.codes.count == 1)
        #expect(alice.codes.isEmpty)
        #expect(world.shown == ["@bob:spiral.md"])
    }
    
    /// The request is what kills a link somebody else made. Anybody can make one, so nothing is opened or left for it.
    @Test(arguments: ["somebody", nil], [false, true])
    func aPageNobodyHereAskedForGoesWithTheAccountOnScreen(nonce: String?, isPageShown: Bool) throws {
        let alice = signIn("@alice:spiral.md", nonce: "alice")
        let bob = signIn("@bob:spiral.md", nonce: "bob")
        try returns.receive(confirmed(nonce), isPageShown: isPageShown)
        #expect(alice.unasked.count == 1)
        #expect(alice.codes.isEmpty)
        #expect(bob.codes.isEmpty && bob.unasked.isEmpty)
        #expect(world.shown.isEmpty)
        #expect(world.refusals.isEmpty)
        alice.refused?(.expired)
        #expect(world.refusals == [.expired])
    }
    
    /// A link tapped in a chat or a post was written by somebody: ten taps would use up the reader's tries.
    @Test(arguments: ["alice", "somebody"])
    func onlyALinkFromOutsideTheAppIsAPageComingBack(nonce: String) throws {
        let alice = signIn("@alice:spiral.md", nonce: "alice")
        let host = SpiralEnvironment.current.serverName
        let link = try #require(URL(string: "https://\(host)/phone/linked#code=\(String(repeating: "a", count: 43))&nonce=\(nonce)"))
        #expect(returns.receive(link, isExternalURL: false) == false, "the browser gets it")
        #expect(alice.codes.isEmpty && alice.unasked.isEmpty && world.shown.isEmpty)
        #expect(returns.receive(link, isExternalURL: true) == true)
        #expect(alice.codes.count + alice.unasked.count == 1)
        for isExternalURL in [false, true] {
            #expect(try returns.receive(#require(URL(string: "https://\(host)/invite/abc")), isExternalURL: isExternalURL) == nil, "another link is for the routes")
        }
    }
    
    /// The web session's own way back: the person is on that page.
    @Test
    func theNumbersPageThatIsShownIsNotOpenedAgain() throws {
        let alice = signIn("@alice:spiral.md", nonce: "alice")
        signIn("@bob:spiral.md", nonce: "bob")
        try returns.receive(confirmed("alice"), isPageShown: true)
        #expect(alice.codes.count == 1)
        #expect(world.shown.isEmpty)
        try returns.receive(confirmed("bob"), isPageShown: true)
        #expect(world.shown == ["@bob:spiral.md"], "it is another account's page that is shown")
    }
    
    @Test
    func nothingToFinishOnlyReadsTheNumberOfTheAccountThatAsked() async throws {
        let alice = signIn("@alice:spiral.md", nonce: "alice")
        let bob = signIn("@bob:spiral.md", nonce: "bob")
        returns.receive(.nothing(nonce: "bob"))
        try await eventually { bob.number.refreshCallsCount == 1 }
        returns.receive(.nothing(nonce: nil))
        try await eventually { alice.number.refreshCallsCount == 1 }
        #expect(bob.number.refreshCallsCount == 1)
        #expect(alice.codes.isEmpty && bob.codes.isEmpty && world.shown.isEmpty)
    }
    
    // MARK: - A cold start
    
    /// Its session comes after the account's on screen, which mustn't take the code meanwhile: that would end the link.
    @Test
    func anAccountStillBeingRestoredIsWaitedFor() throws {
        ContactMatchStore(userID: "@bob:spiral.md", files: storage.files).update { $0.phoneLinkNonce = "bob" }
        manager.userIDs = ["@alice:spiral.md", "@bob:spiral.md"]
        try returns.receive(confirmed("bob"))
        let alice = signIn("@alice:spiral.md", nonce: nil)
        #expect(alice.codes.isEmpty)
        #expect(world.shown.isEmpty)
        let bob = signIn("@bob:spiral.md", nonce: "bob")
        #expect(bob.codes.count == 1)
        #expect(alice.codes.isEmpty)
        #expect(world.shown == ["@bob:spiral.md"])
    }
    
    @Test
    func aPageNobodyAskedForWaitsForTheAccountInFrontAndNoOther() throws {
        manager.userIDs = ["@alice:spiral.md", "@bob:spiral.md"]
        try returns.receive(confirmed("somebody"))
        let bob = signIn("@bob:spiral.md", nonce: nil)
        #expect(bob.unasked.isEmpty)
        let alice = signIn("@alice:spiral.md", nonce: nil)
        #expect(alice.unasked.count == 1)
        #expect(bob.unasked.isEmpty)
    }
    
    /// Clearing the cache replaces the session: the one that ends takes no code.
    @Test
    func aSessionBeingReplacedLeavesTheCodeToTheNextOne() throws {
        let old = signIn("@alice:spiral.md", nonce: "alice")
        old.isOver = true
        try returns.receive(confirmed("alice"))
        #expect(world.shown.isEmpty)
        sessions.value = []
        let new = signIn("@alice:spiral.md", nonce: "alice")
        #expect(new.codes.count == 1)
        #expect(world.shown == ["@alice:spiral.md"])
    }
    
    // MARK: - The lock
    
    @Test
    func nothingIsSentWhileTheAppIsLocked() throws {
        world.hasLock = true
        let alice = signIn("@alice:spiral.md", nonce: "alice")
        try returns.receive(confirmed("alice", "a"))
        try returns.receive(confirmed("alice", "b"))
        #expect(alice.codes.isEmpty, "a process starts locked")
        #expect(world.shown.isEmpty)
        
        lock.send(.unlockApp)
        #expect(alice.codes.map(\.value.first) == ["a", "b"], "each, in the order they came")
        
        lock.send(.lockApp)
        try returns.receive(confirmed("alice"))
        #expect(alice.codes.count == 2)
        world.hasLock = false
        try returns.receive(confirmed("alice"))
        #expect(alice.codes.count == 4, "a lock taken off locks nothing")
    }
    
    // MARK: - Nobody is signed in
    
    @Test
    func withNobodySignedInACodeWaitsForWhoeverDoes() throws {
        try returns.receive(confirmed("alice"))
        world.now += 9 * 60
        let alice = signIn("@alice:spiral.md", nonce: nil)
        #expect(alice.unasked.count == 1, "its nonce went with the sign-out")
        #expect(world.shown.isEmpty)
    }
    
    @Test
    func whoeverSignsInOnceACodeIsDeadHearsNothingOfIt() throws {
        try returns.receive(confirmed("alice"))
        world.now += 10 * 60
        let alice = signIn("@alice:spiral.md", nonce: nil)
        #expect(alice.unasked.isEmpty)
        #expect(world.shown.isEmpty)
        world.now -= 5 * 60
        sessions.send(sessions.value)
        #expect(alice.unasked.isEmpty, "it is gone, not hidden")
    }
    
    // MARK: - A sign-out, and a closed app
    
    @Test
    func aCodeGoesWithTheAccountThatAskedForIt() throws {
        world.hasLock = true
        signIn("@alice:spiral.md", nonce: "alice")
        let bob = signIn("@bob:spiral.md", nonce: "bob")
        try returns.receive(confirmed("alice"))
        manager.userIDs = ["@bob:spiral.md"]
        sessions.value.removeFirst()
        lock.send(.unlockApp)
        #expect(bob.codes.isEmpty && bob.unasked.isEmpty, "it would tell Bob of a number that isn't his to hear of")
        #expect(world.shown.isEmpty)
    }
    
    @Test
    func aCodeOfTheLastAccountSignedOutIsNotTheNextOnes() throws {
        world.hasLock = true
        signIn("@alice:spiral.md", nonce: "alice")
        try returns.receive(confirmed("alice"))
        manager.userIDs = []
        sessions.value = []
        let bob = signIn("@bob:spiral.md", nonce: nil)
        lock.send(.unlockApp)
        #expect(bob.codes.isEmpty && bob.unasked.isEmpty)
    }
    
    @Test
    func aClosedAppTakesNothingNowOrAfter() throws {
        world.isClosed = true
        let alice = signIn("@alice:spiral.md", nonce: "alice")
        try returns.receive(confirmed("alice"))
        world.isClosed = false
        sessions.send(sessions.value)
        #expect(alice.codes.isEmpty)
        #expect(world.shown.isEmpty)
    }
    
    @Test
    func neitherTheCodeNorTheNonceIsInTheLog() async throws {
        signIn("@alice:spiral.md", nonce: "alices-nonce")
        let phoneReturn = try confirmed("alices-nonce", "z")
        let log = try await LogCapture.text { returns.receive(phoneReturn) }
        #expect(log.contains("Back from the page"))
        #expect(!log.contains("zzzz") && !log.contains("alices-nonce"))
    }
    
    // MARK: - Helpers
    
    private func confirmed(_ nonce: String?, _ letter: Character = "a") throws -> PhoneLinkReturn {
        try .confirmed(#require(PhoneLinkCode(String(repeating: letter, count: 43))), nonce: nonce)
    }
    
    /// Behind those signed in already, or in its place among `userIDs`.
    @discardableResult
    private func signIn(_ userID: String, nonce: String?) -> Account {
        let account = Account(nonce: nonce)
        world.accounts.append(account)
        let session = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: userID))))
        session.contacts = SpiralContacts(number: account.number, links: account.links, lookup: ContactsLookupServiceMock(),
                                          store: ContactMatchStore(userID: userID, files: storage.files)) { }
        if !manager.userIDs.contains(userID) {
            manager.userIDs.append(userID)
        }
        if manager.userIDs.first == userID {
            manager.activeSession = session
        }
        sessions.value.append(session)
        return account
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
    
    private final class World {
        var hasLock = false
        var isClosed = false
        var now = Date(timeIntervalSince1970: 1_790_000_000)
        var shown: [String] = []
        var refusals: [PhoneLinkEnd] = []
        /// Kept, also by a test that looks at one of them only.
        var accounts: [Account] = []
    }
    
    private final class Account {
        let number = OwnPhoneNumberServiceMock()
        let links = PhoneLinkServiceMock()
        var isOver = false
        private(set) var codes: [PhoneLinkCode] = []
        private(set) var unasked: [PhoneLinkCode] = []
        private(set) var refused: ((PhoneLinkEnd) -> Void)?
        
        init(nonce: String?) {
            number.refreshReturnValue = true
            links.hasAskedForPageOfClosure = { $0 == nonce }
            links.finishClosure = { [weak self] code in
                guard let self, !isOver else { return false }
                codes.append(code)
                return true
            }
            links.finishUnaskedRefusedClosure = { [weak self] code, refused in
                guard let self, !isOver else { return false }
                unasked.append(code)
                self.refused = refused
                return true
            }
        }
    }
}
