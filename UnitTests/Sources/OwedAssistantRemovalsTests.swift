//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing
import UIKit

// AGENT-PLATFORM (1.0.5, SDK spiral.11): when a removal goes again is Rust's, pinned by `SpiralOwedEndsVectorsTests`. Here is
// what the app does with it: what is stored before what is sent, what an add waits for, and the background.
@Suite(.timeLimit(.minutes(1)))
struct OwedAssistantRemovalsTests {
    private let world = World()
    
    @Test("A removal with no network is stored before it goes out, and goes again until the server answers, once")
    func aRemovalGoesAgainUntilItIsAnswered() async {
        world.status = 0
        let removals = world.makeRemovals()
        let answer = await removals.end(sessionID: "session-1")
        #expect(answer.status == 0, "the sheet hears of the failure as before")
        #expect(world.wasStoredAtSend == [true])
        #expect(world.stored?.contains("session-1") == true)
        
        world.status = 204
        world.passes(seconds: 6)
        await removals.lookAndSend()
        #expect(world.sent == ["session-1", "session-1"])
        #expect(world.stored == nil)
        
        world.passes(seconds: 3600)
        await removals.lookAndSend()
        #expect(world.sent.count == 2, "answered: nothing goes again")
    }
    
    @Test("What was owed when the app went is sent as the account's client is restored, with no screen and no call")
    func aRestoredSessionSendsWhatIsOwed() async {
        world.status = 0
        let before = world.makeRemovals()
        _ = await before.end(sessionID: "session-1")
        before.close()
        
        world.status = 204
        world.passes(seconds: 60)
        let restored = world.makeRemovals()
        await waitUntil { world.stored == nil }
        #expect(world.sent == ["session-1", "session-1"])
        withExtendedLifetime(restored) { }
    }
    
    @Test("The network coming back sends at once; the app's own pause and resume isn't that")
    func theNetworkSendsAtOnce() async {
        world.status = 0
        let removals = world.makeRemovals()
        _ = await removals.end(sessionID: "session-1")
        
        world.reachability.send(.suspended)
        world.reachability.send(.reachable)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(world.sent.count == 1)
        
        world.status = 204
        world.reachability.send(.unreachable)
        world.reachability.send(.reachable)
        await waitUntil { world.stored == nil }
        #expect(world.sent.count == 2)
    }
    
    @Test("An add waits for a removal on its way, holds the owed ones back while it is out, and takes its own session's away")
    func anAddAndARemovalNeverCross() async {
        world.status = 0
        let removals = world.makeRemovals()
        _ = await removals.end(sessionID: "session-1")
        
        let taken = Gate()
        world.gate = taken
        let add = Task {
            await removals.add {
                world.log.append("add")
                // Whatever is due meanwhile, nothing goes beside it.
                world.passes(seconds: 60)
                world.foregroundEntries.send(())
                return PlatformAnswer(status: 409, body: #"{"type":"/errors/voice-session-active","existing_session_id":"session-1"}"#)
            }
        }
        await waitUntil { world.log == ["end session-1", "end session-1"] }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(world.log.last == "end session-1", "the add waits for the removal that is out")
        taken.open()
        
        #expect(await add.value.status == 409)
        #expect(world.log == ["end session-1", "end session-1", "add"])
        #expect(world.stored == nil, "the person's assistant is back: it isn't taken away later")
    }
    
    @Test("A session the person uses again isn't ended later")
    func usedAgainForgetsIt() async {
        world.status = 0
        let removals = world.makeRemovals()
        _ = await removals.end(sessionID: "session-1")
        removals.usedAgain(sessionID: "session-1")
        
        world.passes(seconds: 3600)
        await removals.lookAndSend()
        #expect(world.sent.count == 1)
        #expect(world.stored == nil)
    }
    
    @Test("After the sign-out nothing is stored and nothing is sent")
    func signOutForgetsAll() async {
        world.status = 0
        let removals = world.makeRemovals()
        _ = await removals.end(sessionID: "session-1")
        removals.signOut()
        #expect(world.stored == nil)
        
        world.passes(seconds: 3600)
        await removals.lookAndSend()
        #expect(world.sent.count == 1)
        #expect(world.stored == nil)
    }
    
    @Test("A session that took the place of another is the only one that stores")
    func aClosedOneStoresNothing() async {
        let gate = Gate()
        world.gate = gate
        let removals = world.makeRemovals()
        async let answer = removals.end(sessionID: "session-1")
        await waitUntil { world.sent.count == 1 }
        removals.close()
        let kept = world.stored
        gate.open()
        _ = await answer
        #expect(kept != nil)
        #expect(world.stored == kept, "the late answer is the old session's; the new one asks again")
    }
    
    @Test("Signing out forgets what an account owes before anything is waited for; cleared caches keep it for the new session")
    func theSessionManagerSaysWhichItIs() async {
        for signsOut in [true, false] {
            let world = World()
            world.status = 0
            let clientProxy = ClientProxyMock(.init(userID: "@alice:spiral.md"))
            clientProxy.clearCachesReturnValue = .success(())
            let session = UserSessionMock(.init(clientProxy: clientProxy))
            let removals = world.makeRemovals()
            session.owedAssistantRemovals = removals
            _ = await removals.end(sessionID: "session-1")
            var storedAtTheFirstWait: String??
            clientProxy.pauseServicesClosure = { storedAtTheFirstWait = storedAtTheFirstWait ?? world.stored }
            let manager = makeManager()
            manager.addNewSession(session)
            
            if signsOut {
                await manager.logout(userID: "@alice:spiral.md")
                #expect(storedAtTheFirstWait == .some(nil))
            } else {
                await manager.clearCaches(userID: "@alice:spiral.md")
                #expect(world.stored != nil)
            }
            world.passes(seconds: 3600)
            await removals.lookAndSend()
            #expect(world.sent.count == 1, "the old session sends nothing more")
        }
    }
    
    // MARK: - In the background
    
    @Test("A call that ends in the background keeps the app awake until the removal is answered")
    func theBackgroundTimeAfterACall() async {
        world.isInBackground = true
        world.status = 0
        let removals = world.makeRemovals()
        removals.callEnded()
        #expect(world.holds == 0, "nothing is owed")
        
        _ = await removals.end(sessionID: "session-1")
        removals.callEnded()
        removals.callEnded()
        #expect(world.holds == 1)
        #expect(world.ends == 0)
        
        world.status = 204
        world.passes(seconds: 6)
        await removals.lookAndSend()
        #expect(world.ends == 1, "iOS may suspend the app again")
        #expect(world.refreshes == 0)
    }
    
    @Test("When the background time runs out the rest is the background refresh's")
    func theBackgroundTimeRunsOut() async {
        world.isInBackground = true
        world.status = 0
        let removals = world.makeRemovals()
        _ = await removals.end(sessionID: "session-1")
        removals.callEnded()
        
        world.expire?()
        #expect(world.refreshes == 1)
        #expect(world.stored != nil)
    }
    
    @Test("With the app in front a call's end asks for no background time")
    func inFrontNothingIsHeld() async {
        world.status = 0
        let removals = world.makeRemovals()
        _ = await removals.end(sessionID: "session-1")
        removals.callEnded()
        #expect(world.holds == 0)
    }
    
    @Test("The background refresh sends every account's, and doesn't wait for a server that says nothing")
    func theBackgroundRefresh() async {
        world.status = 0
        let removals = world.makeRemovals()
        _ = await removals.end(sessionID: "session-1")
        let session = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org"))))
        session.owedAssistantRemovals = removals
        let manager = UserSessionManagerMock()
        manager.sessionsPublisher = CurrentValueSubject<[UserSessionProtocol], Never>([session]).asCurrentValuePublisher()
        
        let gate = Gate()
        world.gate = gate
        world.passes(seconds: 60)
        await manager.sendOwedAssistantRemovals(within: .milliseconds(50))
        #expect(world.sent.count == 2)
        #expect(world.stored != nil, "still owed")
        gate.open()
    }
    
    // MARK: - Helpers
    
    private func makeManager() -> UserSessionManager {
        let store = UserSessionStoreMock()
        store.userIDs = []
        store.restoreUserSessionUserIDReturnValue = .failure(.failedRestoringLogin)
        return UserSessionManager(userSessionStore: store,
                                  appSettings: .volatile(),
                                  notificationManager: NotificationManagerMock(),
                                  liveLocationManager: LiveLocationManagerMock(),
                                  userSessionMigrator: UserSessionMigratorMock(.init()),
                                  signposter: Signposter(),
                                  spiralAppPrivateStore: SpiralAppPrivateStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString)),
                                  contactMatchFiles: TemporaryContactMatchFiles().files,
                                  callKitRoomRouting: IsolatedRecents().routing)
    }
    
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
    
    private final class Gate {
        private var isOpen = false
        
        func open() {
            isOpen = true
        }
        
        func wait() async {
            while !isOpen {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }
    
    /// The server, the store, the clocks and iOS.
    private final class World {
        var status: UInt16 = 204
        /// Holds the next removal on its way.
        var gate: Gate?
        var log: [String] = []
        var sent: [String] {
            log.filter { $0.hasPrefix("end ") }.map { String($0.dropFirst(4)) }
        }
        
        private(set) var stored: String?
        private(set) var wasStoredAtSend: [Bool] = []
        let reachability = CurrentValueSubject<HomeserverReachability, Never>(.reachable)
        private var passed: UInt64 = 0
        
        let foregroundEntries = PassthroughSubject<Void, Never>()
        var isInBackground = false
        private(set) var holds = 0
        private(set) var ends = 0
        private(set) var refreshes = 0
        private(set) var expire: (@MainActor () -> Void)?
        
        func passes(seconds: UInt64) {
            passed += seconds * 1000
        }
        
        func makeRemovals() -> OwedAssistantRemovals {
            let removals = OwedAssistantRemovals(stored: stored,
                                                 store: { [self] in stored = $0 },
                                                 reachability: reachability.eraseToAnyPublisher(),
                                                 surroundings: .init(clock: { [self] in
                                                                         .init(nowMs: SpiralCallClock.now + passed, epochMs: 1_800_000_000_000 + Int64(passed))
                                                                     },
                                                                     foregroundEntries: foregroundEntries.eraseToAnyPublisher(),
                                                                     isInBackground: { [self] in isInBackground },
                                                                     holdInBackground: { [self] onExpiry in
                                                                         holds += 1
                                                                         expire = onExpiry
                                                                         return { [self] in ends += 1 }
                                                                     })) { [self] sessionID in
                log.append("end \(sessionID)")
                wasStoredAtSend.append(stored?.contains(sessionID) == true)
                let gate = gate
                self.gate = nil
                await gate?.wait()
                return PlatformAnswer(status: status, body: "")
            }
            removals.askForBackgroundRefresh = { [self] in refreshes += 1 }
            return removals
        }
    }
}
