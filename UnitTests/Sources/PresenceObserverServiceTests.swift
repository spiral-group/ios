//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0072, ADR-0083, ADR-0084): whom the presence poll asks,
// when, and what it publishes.
//

import Combine
import Foundation
@testable import Spiral
import Testing
import UIKit

/// The mock's closure runs off the main actor; this keeps the answers and the
/// record of requests consistent across that boundary.
private final class PresenceAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: () -> Result<UserPresence, ClientProxyError>] = [:]
    private var requests: [String] = []
    
    func set(_ userID: String, _ result: Result<UserPresence, ClientProxyError>) {
        lock.withLock { answers[userID] = { result } }
    }
    
    /// A fresh answer per request, as the server gives: `receivedAt` moves.
    func set(_ userID: String, _ result: @escaping () -> Result<UserPresence, ClientProxyError>) {
        lock.withLock { answers[userID] = result }
    }
    
    func answer(_ userID: String) -> Result<UserPresence, ClientProxyError> {
        lock.withLock {
            requests.append(userID)
            return answers[userID]?() ?? .failure(.forbiddenAccess)
        }
    }
    
    var requested: [String] {
        lock.withLock { requests }
    }

    func requestCount(_ userID: String) -> Int {
        lock.withLock { requests.filter { $0 == userID }.count }
    }
}

@MainActor
struct PresenceObserverServiceTests {
    static let me = "@me:spiral.md"
    static let alice = "@alice:spiral.md"
    static let bob = "@bob:spiral.md"
    static let carol = "@carol:spiral.md"
    
    let clientProxy: ClientProxyMock
    let notificationCenter = NotificationCenter()
    fileprivate let answers = PresenceAnswers()
    let requestsSubject = PassthroughSubject<String, Never>()
    /// The screen that observes, unless a test needs two.
    private let screen = ObservingScreen()
    
    init() {
        clientProxy = ClientProxyMock(.init(userID: Self.me))
        clientProxy.userPresenceForClosure = { [answers, requestsSubject] userID in
            let result = answers.answer(userID)
            requestsSubject.send(userID)
            return result
        }
    }
    
    static func online(_ userID: String, active: Bool = true) -> UserPresence {
        UserPresence(userID: userID, state: .online, lastActiveAgo: 5, currentlyActive: active, receivedAt: Date())
    }
    
    static func offline(_ userID: String, ago: TimeInterval) -> UserPresence {
        UserPresence(userID: userID, state: .offline, lastActiveAgo: ago, currentlyActive: false, receivedAt: Date())
    }
    
    private func makeService(initialApplicationState: UIApplication.State = .active,
                             tickInterval: TimeInterval = 0.05,
                             focusedInterval: TimeInterval = 0.1,
                             listInterval: TimeInterval = 0.1) -> PresenceObserverService {
        PresenceObserverService(clientProxy: clientProxy,
                                notificationCenter: notificationCenter,
                                initialApplicationState: initialApplicationState,
                                tickInterval: tickInterval,
                                focusedInterval: focusedInterval,
                                listInterval: listInterval,
                                maxConcurrentRequests: 2,
                                forbiddenCooldown: 60)
    }
    
    private func nextRequest(_ userID: String? = nil) async throws -> String {
        try await deferFulfillment(requestsSubject) { userID == nil || $0 == userID }.fulfill()
    }
    
    // MARK: - Tests
    
    @Test("An observed user is polled and published")
    func anObservedUserIsPolledAndPublished() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        let service = makeService()
        
        let deferred = deferFulfillment(service.presencePublisher) { $0[Self.alice]?.isOnline == true }
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        let presences = try await deferred.fulfill()
        
        #expect(presences[Self.alice]?.state == .online)
        #expect(answers.requested.first == Self.alice)
        _ = service
    }
    
    @Test("Polling repeats, and stops when nobody observes")
    func pollingRepeatsAndStopsWhenNobodyObserves() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        let service = makeService()
        
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        _ = try await nextRequest(Self.alice)
        _ = try await nextRequest(Self.alice)
        #expect(answers.requestCount(Self.alice) >= 2, "polls repeat while observed")
        
        service.stopObserving(Self.alice, by: ObjectIdentifier(screen))
        let before = answers.requestCount(Self.alice)
        try await Task.sleep(for: .milliseconds(400))
        #expect(answers.requestCount(Self.alice) == before, "no poll after the last observer left")
        _ = service
    }
    
    @Test("A forbidden user is dropped and isn't asked again within the cooldown")
    func aForbiddenUserIsDroppedAndNotAskedAgainWithinTheCooldown() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        answers.set(Self.bob, .failure(.forbiddenAccess))
        let service = makeService()
        
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        service.observe(Self.bob, by: ObjectIdentifier(screen))
        _ = try await nextRequest(Self.bob)
        _ = try await nextRequest(Self.alice)
        _ = try await nextRequest(Self.alice)
        _ = try await nextRequest(Self.alice)
        
        #expect(answers.requestCount(Self.bob) == 1, "a 403 keeps the user out of the poll")
        #expect(answers.requestCount(Self.alice) >= 3, "the others keep being polled")
        #expect(service.presencePublisher.value[Self.bob] == nil)
        _ = service
    }
    
    @Test("Neither the user nor agents nor bridge contacts are polled")
    func neitherTheUserNorAgentsNorBridgeContactsArePolled() async throws {
        let nobodies = [Self.me,
                        "@telegram_123456:spiral.md", "@whatsapp_380501234567:spiral.md", "@instagram_17841400:spiral.md",
                        "@telegrambot:spiral.md", "@whatsappbot:spiral.md", "@instagrambot:spiral.md", "@instagram-login-bot:spiral.md"]
        for userID in nobodies + [Self.alice] {
            answers.set(userID, .success(Self.online(userID)))
        }
        let service = makeService()
        
        for userID in nobodies {
            service.observe(userID, by: ObjectIdentifier(screen))
        }
        service.setObserved(Set(nobodies), scope: "list")
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        _ = try await nextRequest(Self.alice)
        try await Task.sleep(for: .milliseconds(150))
        
        #expect(Set(answers.requested) == [Self.alice])
        _ = service
    }
    
    @Test("Nothing is polled in the background, and polling resumes in the foreground")
    func nothingIsPolledInTheBackgroundAndPollingResumesInTheForeground() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        let service = makeService(initialApplicationState: .background)
        
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        try await Task.sleep(for: .milliseconds(300))
        #expect(answers.requested.isEmpty, "the background does not poll")
        
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        _ = try await nextRequest(Self.alice)
        
        notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        let before = answers.requestCount(Self.alice)
        try await Task.sleep(for: .milliseconds(400))
        #expect(answers.requestCount(Self.alice) == before, "resigning active stops the poll")
        _ = service
    }
    
    @Test("A scope replaces its previous set")
    func aScopeReplacesItsPreviousSet() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        answers.set(Self.bob, .success(Self.online(Self.bob)))
        let service = makeService()
        
        service.setObserved([Self.alice], scope: "list")
        _ = try await nextRequest(Self.alice)
        
        service.setObserved([Self.bob], scope: "list")
        _ = try await nextRequest(Self.bob)
        let aliceBefore = answers.requestCount(Self.alice)
        _ = try await nextRequest(Self.bob)
        _ = try await nextRequest(Self.bob)
        #expect(answers.requestCount(Self.alice) == aliceBefore, "alice left the scope")
        
        service.setObserved([], scope: "list")
        let bobBefore = answers.requestCount(Self.bob)
        try await Task.sleep(for: .milliseconds(400))
        #expect(answers.requestCount(Self.bob) == bobBefore, "an empty scope polls nobody")
        _ = service
    }
    
    @Test("The focused user is asked more often than a list row")
    func theFocusedUserIsAskedMoreOftenThanAListRow() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        answers.set(Self.bob, .success(Self.online(Self.bob)))
        let service = makeService(focusedInterval: 0.1, listInterval: 60)
        
        service.setObserved([Self.bob], scope: "list")
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        for _ in 0..<4 {
            _ = try await nextRequest(Self.alice)
        }
        
        #expect(answers.requestCount(Self.bob) == 1, "a list row waits for its own interval")
        _ = service
    }
    
    @Test("A newly shown user is asked without waiting for the next tick")
    func aNewlyShownUserIsAskedWithoutWaitingForTheNextTick() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        answers.set(Self.bob, .success(Self.online(Self.bob)))
        let service = makeService(tickInterval: 60, focusedInterval: 60, listInterval: 60)
        
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        _ = try await nextRequest(Self.alice)
        
        let clock = ContinuousClock()
        let start = clock.now
        service.setObserved([Self.bob], scope: "list")
        _ = try await nextRequest(Self.bob)
        #expect(clock.now - start < .seconds(5), "asked at once, not a tick (60 s) later")
        _ = service
    }
    
    @Test("An answer that shows the same isn't published again")
    func anAnswerThatShowsTheSameIsNotPublishedAgain() async throws {
        answers.set(Self.alice) { .success(Self.offline(Self.alice, ago: 120)) }
        let service = makeService()
        var publications = 0
        let cancellable = service.presencePublisher
            .dropFirst()
            .sink { _ in publications += 1 }
        
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        for _ in 0..<4 {
            _ = try await nextRequest(Self.alice)
        }
        #expect(publications == 1, "the same last seen, re-anchored by every answer, is not news")
        
        let deferred = deferFulfillment(service.presencePublisher) { $0[Self.alice]?.isOnline == true }
        answers.set(Self.alice) { .success(Self.online(Self.alice)) }
        _ = try await deferred.fulfill()
        #expect(publications == 2, "a change is")
        
        _ = cancellable
        _ = service
    }
    
    /// AGENT-PLATFORM (1.0.3): a deleted or signed out account's service kept
    /// polling the chat list's DMs on every foreground with the dead token,
    /// because screens of the ended session outlived it. A stopped service
    /// never asks again: not on the next foreground, not for a screen that
    /// still calls in.
    @Test("A stopped service never polls again")
    func aStoppedServiceNeverPollsAgain() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        answers.set(Self.bob, .success(Self.online(Self.bob)))
        let service = makeService(initialApplicationState: .background)
        service.setObserved([Self.alice], scope: "homeScreen")
        
        service.stop()
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        service.observe(Self.bob, by: ObjectIdentifier(screen))
        service.setObserved([Self.alice, Self.bob], scope: "homeScreen")
        notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(for: .milliseconds(400))
        
        #expect(answers.requested.isEmpty, "a stopped service polled")
        _ = service
    }
    
    @Test("Stopping a polling service ends the poll")
    func stoppingAPollingServiceEndsThePoll() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        let service = makeService()
        service.setObserved([Self.alice], scope: "homeScreen")
        _ = try await nextRequest(Self.alice)
        
        service.stop()
        try await Task.sleep(for: .milliseconds(100))
        let before = answers.requestCount(Self.alice)
        try await Task.sleep(for: .milliseconds(400))
        
        #expect(answers.requestCount(Self.alice) == before, "the poll outlived the stop")
        _ = service
    }
    
    // MARK: - Pausing (AGENT-PLATFORM, 1.0.4, multi-account)
    
    @Test("Resuming asks the shown users at once, not when their interval comes round")
    func resumingAsksAtOnce() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        let service = makeService(tickInterval: 60, focusedInterval: 60, listInterval: 60)
        let answered = deferFulfillment(service.presencePublisher) { $0[Self.alice] != nil }
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        _ = try await answered.fulfill() // The round is over, not just on its way.
        
        service.pause()
        let clock = ContinuousClock()
        let start = clock.now
        let asked = deferFulfillment(requestsSubject) { $0 == Self.alice }
        service.resume()
        service.observe(Self.alice, by: ObjectIdentifier(screen)) // The returning flow's screen.
        _ = try await asked.fulfill()
        
        #expect(clock.now - start < .seconds(5), "asked at once, not an interval (60 s) later")
        _ = service
    }
    
    @Test("A screen of the stopped flow that never said it stopped isn't polled after the account is shown again")
    func aLeakedObserverIsForgotten() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        answers.set(Self.bob, .success(Self.online(Self.bob)))
        let service = makeService()
        service.observe(Self.alice, by: ObjectIdentifier(screen)) // A leaked screen: no `stopObserving` ever comes.
        service.setObserved([Self.alice], scope: "homeScreen")
        _ = try await nextRequest(Self.alice)
        
        service.pause()
        service.resume()
        let leaked = deferFailure(requestsSubject, timeout: .milliseconds(300)) { $0 == Self.alice }
        try await leaked.fulfill()
        
        let asked = deferFulfillment(requestsSubject) { $0 == Self.bob }
        service.observe(Self.bob, by: ObjectIdentifier(screen)) // The returning flow's own screen.
        _ = try await asked.fulfill()
        _ = service
    }
    
    @Test("Pausing in the middle of a round asks nobody further")
    func pausingMidRoundAsksNoFurther() async throws {
        let gate = PresenceGate()
        let held = Self.alice
        clientProxy.userPresenceForClosure = { [answers, requestsSubject] userID in
            let result = answers.answer(userID)
            requestsSubject.send(userID)
            if userID == held {
                await gate.wait()
            }
            return result
        }
        for userID in [Self.alice, Self.bob, Self.carol] {
            answers.set(userID, .success(Self.online(userID)))
        }
        let service = makeService() // Two requests at a time: Alice and Bob first, then Carol.
        
        let firstChunk = deferFulfillment(requestsSubject) { $0 == Self.alice }
        service.setObserved([Self.alice, Self.bob, Self.carol], scope: "list")
        _ = try await firstChunk.fulfill()
        service.pause()
        let carol = deferFailure(requestsSubject, timeout: .milliseconds(300)) { $0 == Self.carol }
        gate.open()
        try await carol.fulfill()
        
        #expect(answers.requestCount(Self.carol) == 0)
        _ = service
    }
    
    @Test("Resuming a stopped service does nothing")
    func resumingAStoppedServiceDoesNothing() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        let service = makeService()
        service.pause()
        service.stop()
        
        service.resume()
        service.observe(Self.alice, by: ObjectIdentifier(screen))
        let nothing = deferFailure(requestsSubject, timeout: .milliseconds(300)) { _ in true }
        try await nothing.fulfill()
        
        #expect(answers.requested.isEmpty)
        _ = service
    }
    
    @Test("What a screen observes while the account is hidden isn't polled after it's shown again")
    func observingWhilePausedIsIgnored() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        answers.set(Self.bob, .success(Self.online(Self.bob)))
        let service = makeService()
        service.pause()
        service.observe(Self.alice, by: ObjectIdentifier(screen)) // A leaked screen of the stopped flow.
        service.setObserved([Self.alice], scope: "homeScreen")
        
        service.resume()
        let ignored = deferFailure(requestsSubject, timeout: .milliseconds(300)) { $0 == Self.alice }
        try await ignored.fulfill()
        
        let asked = deferFulfillment(requestsSubject) { $0 == Self.bob }
        service.observe(Self.bob, by: ObjectIdentifier(screen))
        _ = try await asked.fulfill()
        _ = service
    }
    
    // AGENT-PLATFORM (1.0.4, review round 2): a round on its way across a pause and a resume asks no further and holds
    // its own users only; the round after the resume asks nobody it is still asking, and the rest at once.
    @Test("A pause and a resume while a round waits on its first requests ask nobody twice, and everyone again later")
    func pauseAndResumeMidRoundAskNobodyTwice() async throws {
        let gate = PresenceGate()
        let held = Self.alice
        clientProxy.userPresenceForClosure = { [answers, requestsSubject] userID in
            let result = answers.answer(userID)
            requestsSubject.send(userID)
            if userID == held {
                await gate.wait()
            }
            return result
        }
        let everyone: Set<String> = [Self.alice, Self.bob, Self.carol]
        for userID in everyone {
            answers.set(userID, .success(Self.online(userID)))
        }
        // Two at a time: Alice and Bob, then Carol. No tick comes round in the test: what is asked is asked at once.
        let service = makeService(tickInterval: 60, focusedInterval: 60, listInterval: 60)
        
        let firstRequests = deferFulfillment(requestsSubject) { $0 == Self.alice }
        service.setObserved(everyone, scope: "list")
        _ = try await firstRequests.fulfill()
        service.pause()
        service.resume()
        let carol = deferFulfillment(requestsSubject) { $0 == Self.carol }
        service.setObserved(everyone, scope: "list") // The returning flow's list.
        gate.open()
        _ = try await carol.fulfill()
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(answers.requestCount(Self.alice) == 1)
        #expect(answers.requestCount(Self.bob) == 1)
        #expect(answers.requestCount(Self.carol) == 1)
        
        // Nobody is left marked as being asked: the next resume asks all three again.
        service.pause()
        service.resume()
        let again = deferFulfillment(requestsSubject.collect(3).first()) { Set($0) == everyone }
        service.setObserved(everyone, scope: "list")
        _ = try await again.fulfill()
        _ = service
    }
    
    // AGENT-PLATFORM (1.0.4, review round 3): the stopped flow's screen says it stopped after the returning flow's
    // screen observed the same person.
    @Test("A late stop from the stopped flow's screen doesn't end the returning flow's observation")
    func aLateStopFromTheStoppedFlowIsIgnored() async throws {
        answers.set(Self.alice, .success(Self.online(Self.alice)))
        let service = makeService(tickInterval: 0.05, focusedInterval: 0.1, listInterval: 60)
        let oldScreen = ObservingScreen()
        service.observe(Self.alice, by: ObjectIdentifier(oldScreen))
        _ = try await nextRequest(Self.alice)
        
        service.pause()
        service.resume()
        let newScreen = ObservingScreen()
        service.observe(Self.alice, by: ObjectIdentifier(newScreen))
        _ = try await nextRequest(Self.alice)
        service.stopObserving(Self.alice, by: ObjectIdentifier(oldScreen))
        
        // A user nobody observes is no longer the focused one (asked every 0.1 s); Alice still is.
        _ = try await nextRequest(Self.alice)
        service.stopObserving(Self.alice, by: ObjectIdentifier(newScreen))
        let after = deferFailure(requestsSubject, timeout: .milliseconds(300)) { $0 == Self.alice }
        try await after.fulfill()
        _ = service
    }
}

/// Whoever observes: a screen's view model.
private final class ObservingScreen {}
