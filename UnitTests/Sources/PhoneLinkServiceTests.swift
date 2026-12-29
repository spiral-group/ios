//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 1): a confirmed number on its way to the account.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
struct PhoneLinkServiceTests {
    private let storage = TemporaryContactMatchFiles()
    private let number = OwnPhoneNumberServiceMock()
    private let server = Server()
    private let store: ContactMatchStore
    private let service: PhoneLinkService
    private static let first = PhoneLinkCode(String(repeating: "a", count: 43))
    private static let second = PhoneLinkCode(String(repeating: "b", count: 43))
    
    init() {
        number.refreshReturnValue = true
        store = ContactMatchStore(userID: "@alice:spiral.md", files: storage.files)
        service = PhoneLinkService(number: number, store: store,
                                   createLink: { [server] in server.link },
                                   complete: { [server] in await server.answer(to: $0) },
                                   wait: { [server] in server.waits.append($0) },
                                   now: { [server] in server.now })
    }
    
    // MARK: - The page
    
    @Test
    func whosePageItIsIsKeptBeforeItOpensAndThroughARelaunch() async {
        #expect(!service.hasAsked(forPageOf: "Q2"))
        #expect(await service.start() == "https://id.spiral.md/phone/link?ticket=t")
        #expect(service.hasAsked(forPageOf: "Q2"))
        
        let relaunched = makeService(store: ContactMatchStore(userID: "@alice:spiral.md", files: storage.files))
        #expect(relaunched.hasAsked(forPageOf: "Q2"))
        #expect(!relaunched.hasAsked(forPageOf: "another"))
        #expect(!makeService(store: ContactMatchStore(userID: "@bob:spiral.md", files: storage.files)).hasAsked(forPageOf: "Q2"))
        
        service.pageClosed(canContinue: false)
        server.link = .success(.init(url: "https://id.spiral.md/phone/link?ticket=u", returnNonce: "Q3"))
        _ = await service.start()
        #expect(service.hasAsked(forPageOf: "Q3"))
        #expect(!service.hasAsked(forPageOf: "Q2"), "asking for a page ends the one before")
    }
    
    @Test
    func whosePageItIsOutlivesThePhoneBookAndGoesWithTheAccount() async {
        _ = await service.start()
        store.forgetThePhoneBook()
        #expect(service.hasAsked(forPageOf: "Q2"))
        store.end(removing: true)
        #expect(!makeService(store: ContactMatchStore(userID: "@alice:spiral.md", files: storage.files)).hasAsked(forPageOf: "Q2"))
    }
    
    /// Its link is spent once the code is sent: the page takes up its step, and a new one would start over.
    @Test
    func aPageLeftBeforeItWasOverIsTheSamePageAgain() async {
        #expect(!service.hasPageToContinue)
        let page = await service.start()
        service.pageClosed(canContinue: true)
        #expect(service.hasPageToContinue)
        server.link = .success(.init(url: "https://id.spiral.md/phone/link?ticket=u", returnNonce: "Q3"))
        #expect(await service.start() == page)
        #expect(service.hasAsked(forPageOf: "Q2"))
        
        service.pageClosed(canContinue: true)
        server.now += 12 * 60 - 1
        #expect(service.hasPageToContinue)
        server.now += 1
        #expect(!service.hasPageToContinue)
        #expect(await service.start() == "https://id.spiral.md/phone/link?ticket=u")
        service.pageClosed(canContinue: false)
        #expect(!service.hasPageToContinue, "the person left the page itself")
    }
    
    /// Loaded again at its last step the page has another code, and the one before is dead: its button is in front of the person.
    @Test
    func aDeadCodeIsNotTooLateWhileItsPageIsOpen() async throws {
        _ = await service.start()
        server.answers = [.expired, .expired]
        #expect(try service.finish(#require(Self.first)))
        try await ended(.idle)
        #expect(service.hasPageToContinue)
        
        service.pageClosed(canContinue: true)
        #expect(try service.finish(#require(Self.first)))
        try await ended(.ended(.expired))
        #expect(!service.hasPageToContinue)
    }
    
    @Test
    func aPageIsOverOnceItsNumberHasItsAnswer() async throws {
        let code = try #require(Self.first)
        _ = await service.start()
        service.pageClosed(canContinue: true)
        server.answers = [.noAnswer]
        #expect(service.finish(code))
        try await ended(.ended(.notSent))
        #expect(service.hasPageToContinue, "it can still give another code")
        service.sendAgain()
        try await ended(.idle)
        #expect(!service.hasPageToContinue)
    }
    
    /// Anybody can make a dead link: it is sent and refused, and the person's own page stays, open or left.
    @Test(arguments: [true, false])
    func aRefusalOfALinkNobodyHereAskedForTouchesNothingOfOnesOwn(isPageOpen: Bool) async throws {
        _ = await service.start()
        if !isPageOpen {
            service.pageClosed(canContinue: true)
        }
        let refusals = Refusals()
        server.answers = [.expired, .otherAccount]
        for code in try [#require(Self.first), #require(Self.second)] {
            #expect(service.finishUnasked(code) { refusals.all.append($0) })
            #expect(service.statePublisher.value == .idle)
        }
        try await eventually { refusals.all.count == 2 }
        #expect(refusals.all == [.expired, .otherAccount])
        #expect(server.codes.count == 2)
        #expect(service.statePublisher.value == .idle)
        #expect(service.hasPageToContinue)
    }
    
    /// It may be the person's own after all: from a page before the newest one, or from before a sign-out.
    @Test
    func aNumberOfAPageThatWasNotAskedForMayStillBeAdded() async throws {
        let refusals = Refusals()
        #expect(try service.finishUnasked(#require(Self.first)) { refusals.all.append($0) })
        try await eventually { number.refreshCallsCount == 1 }
        #expect(refusals.all.isEmpty)
        #expect(service.statePublisher.value == .idle)
    }
    
    /// It is said once, and is sent once more with the next one, which is all the page tells of.
    @Test
    func aLinkNobodyAskedForThatCouldNotGoIsSentWithTheNextOne() async throws {
        let first = try #require(Self.first)
        let second = try #require(Self.second)
        let refusals = Refusals()
        server.answers = [.noAnswer, .expired, .taken]
        #expect(service.finishUnasked(first) { refusals.all.append($0) })
        try await eventually { refusals.all == [.notSent] }
        #expect(service.finish(second))
        try await ended(.ended(.taken))
        #expect(server.codes == [first, first, second])
        #expect(refusals.all == [.notSent])
    }
    
    /// The person's own one waits for them to try again, whatever comes meanwhile.
    @Test
    func aLinkNobodyAskedForLeavesOnesOwnThatCouldNotGo() async throws {
        let own = try #require(Self.first)
        let refusals = Refusals()
        server.answers = [.noAnswer, .expired]
        #expect(service.finish(own))
        try await ended(.ended(.notSent))
        #expect(try service.finishUnasked(#require(Self.second)) { refusals.all.append($0) })
        try await eventually { refusals.all == [.expired] }
        #expect(service.statePublisher.value == .ended(.notSent))
        service.sendAgain()
        try await ended(.idle)
        #expect(server.codes.last == own)
        #expect(server.codes.count == 3)
    }
    
    /// The feature may be off by now, and then its screens go.
    @Test
    func withoutAPageTheNumberIsReadAgain() async {
        server.link = .failure(.serverError(status: 503))
        #expect(await service.start() == nil)
        #expect(number.refreshCallsCount == 1)
    }
    
    // MARK: - The finish
    
    @Test
    func aConfirmedNumberIsOnTheAccountAndItselfSaysSo() async throws {
        let code = try #require(Self.first)
        #expect(service.finish(code))
        #expect(service.statePublisher.value == .finishing)
        try await ended(.idle)
        #expect(server.codes == [code])
        #expect(number.refreshCallsCount == 1)
    }
    
    @Test(arguments: [(PhoneLinkAnswer.taken, PhoneLinkEnd.taken), (.otherAccount, .otherAccount), (.expired, .expired), (.tooManyTries, .tooManyTries),
                      (.unauthorized, .expired), (.unavailable, .failed), (.refused(status: 422), .failed)])
    func eachRefusalIsItsOwnEndAndIsSentOnce(answer: PhoneLinkAnswer, end: PhoneLinkEnd) async throws {
        server.answers = [answer]
        #expect(try service.finish(#require(Self.first)))
        try await ended(.ended(end))
        #expect(server.codes.count == 1)
        
        service.sendAgain()
        #expect(service.statePublisher.value == .ended(end), "no retry could work")
        service.dismiss()
        #expect(service.statePublisher.value == .idle)
    }
    
    @Test
    func anAnswerOfANewerServerIsNoFailure() async throws {
        server.answers = [.unknown]
        #expect(try service.finish(#require(Self.first)))
        try await ended(.idle)
        #expect(number.refreshCallsCount == 1)
    }
    
    @Test
    func aLostNetworkKeepsTheCodeForThePersonsRetry() async throws {
        let code = try #require(Self.first)
        server.answers = [.noAnswer]
        #expect(service.finish(code))
        try await ended(.ended(.notSent))
        #expect(server.waits.isEmpty)
        
        service.sendAgain()
        #expect(service.statePublisher.value == .finishing)
        try await ended(.idle)
        #expect(server.codes == [code, code])
    }
    
    /// Added and not to be seen isn't a success to show.
    @Test
    func anAddedNumberThatCannotBeReadCanBeTriedAgain() async throws {
        number.refreshReturnValue = false
        #expect(try service.finish(#require(Self.first)))
        try await ended(.ended(.notSent))
        number.refreshReturnValue = true
        service.sendAgain()
        try await ended(.idle)
    }
    
    @Test
    func aServerThatCannotTellIsAskedTwiceMoreAndThenThePersonIs() async throws {
        let code = try #require(Self.first)
        server.answers = [.notNow(retryAfter: nil), .notNow(retryAfter: .seconds(9)), .notNow(retryAfter: .seconds(1))]
        #expect(service.finish(code))
        try await ended(.ended(.notSent))
        #expect(server.codes == [code, code, code])
        #expect(server.waits == [.seconds(5), .seconds(9)])
    }
    
    @Test
    func aLongWaitIsThePersonsToChoose() async throws {
        server.answers = [.notNow(retryAfter: .seconds(10))]
        #expect(try service.finish(#require(Self.first)))
        try await ended(.ended(.notSent))
        #expect(server.waits.isEmpty)
        #expect(server.codes.count == 1)
    }
    
    // MARK: - Several codes
    
    @Test
    func theSameLinkTappedTwiceIsSentOnce() async throws {
        let code = try #require(Self.first)
        server.isHeld = true
        #expect(service.finish(code))
        #expect(service.finish(code))
        try await eventually { server.codes.count == 1 }
        server.release()
        try await ended(.idle)
        #expect(server.codes == [code])
    }
    
    /// A code dropped for a newer one could be finished by whoever made its link.
    @Test
    func noCodeIsDroppedForANewerOne() async throws {
        let first = try #require(Self.first)
        let second = try #require(Self.second)
        server.isHeld = true
        #expect(service.finish(first))
        try await eventually { server.codes.count == 1 }
        #expect(service.finish(second))
        server.answers = [.otherAccount]
        server.release()
        try await ended(.idle)
        #expect(server.codes == [first, second])
        
        server.answers = [.noAnswer]
        #expect(service.finish(first))
        try await ended(.ended(.notSent))
        #expect(service.finish(second))
        try await ended(.idle)
        #expect(server.codes == [first, second, first, first, second], "the one that couldn't go goes first, so the newest number stays")
    }
    
    // MARK: - The sign-out
    
    @Test(arguments: [PhoneLinkAnswer.notNow(retryAfter: nil), .linked])
    func aSignOutInTheMiddleSendsAndSaysNothingMore(answer: PhoneLinkAnswer) async throws {
        server.isHeld = true
        server.answers = [answer]
        #expect(try service.finish(#require(Self.first)))
        try await eventually { server.codes.count == 1 }
        service.end()
        store.end(removing: true)
        server.release()
        try await Task.sleep(for: .milliseconds(50))
        
        #expect(server.codes.count == 1)
        #expect(service.statePublisher.value == .finishing, "whoever still looks hears nothing of it")
        #expect(!number.refreshCalled)
        #expect(try !service.finish(#require(Self.second)), "the caller keeps it")
        #expect(await service.start() == nil)
        #expect(storage.names.isEmpty)
    }
    
    // MARK: - Helpers
    
    private func makeService(store: ContactMatchStore) -> PhoneLinkService {
        PhoneLinkService(number: number, store: store, createLink: { [server] in server.link }, complete: { [server] in await server.answer(to: $0) })
    }
    
    private func ended(_ state: PhoneLinkState) async throws {
        try await eventually { service.statePublisher.value == state }
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
    
    private final class Refusals {
        var all: [PhoneLinkEnd] = []
    }
    
    private final class Server {
        var link: Result<IdentityPageLink, AgentPlatformError> = .success(.init(url: "https://id.spiral.md/phone/link?ticket=t", returnNonce: "Q2"))
        /// Then `.linked`.
        var answers: [PhoneLinkAnswer] = []
        var waits: [Duration] = []
        var now = Date(timeIntervalSince1970: 1_790_000_000)
        var isHeld = false
        private(set) var codes: [PhoneLinkCode] = []
        private var held: CheckedContinuation<Void, Never>?
        
        func answer(to code: PhoneLinkCode) async -> PhoneLinkAnswer {
            codes.append(code)
            if isHeld {
                await withCheckedContinuation { held = $0 }
            }
            return answers.isEmpty ? .linked : answers.removeFirst()
        }
        
        func release() {
            isHeld = false
            held?.resume()
            held = nil
        }
    }
}
