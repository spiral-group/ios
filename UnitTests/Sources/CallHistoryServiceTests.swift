//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, the Calls tab): who holds the call history, for how long, and what one account sees of another.
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
import os
@testable import Spiral
import Testing

struct CallHistoryServiceTests {
    private let rust = RustCallHistory()
    
    // MARK: - One history for the session
    
    @Test("The session asks its client for the history once, whatever asks of it")
    func start() {
        let service = rust.makeService()
        #expect(rust.madeCount == 0, "nothing before the account is shown")
        
        service.start()
        service.start()
        let list = service.makeList()
        list.setOnScreen(true)
        
        #expect(rust.madeCount == 1)
        #expect(rust.missedListeners.count == 1)
    }
    
    @Test("The badge is Rust's count")
    func missedCount() async throws {
        let service = rust.makeService()
        service.start()
        #expect(service.missedCountPublisher.value == 0)
        
        let deferred = deferFulfillment(service.missedCountPublisher) { $0 == 3 }
        rust.missedListeners[0].onUpdate(unseen: 3)
        try await deferred.fulfill()
    }
    
    // MARK: - The end
    
    @Test("At the end nothing of the calls stays alive or readable, though the client and the screen live on")
    func end() async throws {
        let service = rust.makeService()
        service.start()
        let list = service.makeList()
        list.setOnScreen(true)
        let loaded = deferFulfillment(list.statePublisher) { $0?.rows.count == 1 }
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("a")]))
        try await loaded.fulfill()
        let counted = deferFulfillment(service.missedCountPublisher) { $0 == 1 }
        rust.missedListeners[0].onUpdate(unseen: 1)
        try await counted.fulfill()
        #expect(rust.isHistoryAlive)
        #expect(rust.aliveSubscriptions == 1)
        
        service.end()
        
        #expect(!rust.isHistoryAlive, "Rust ends the history with its last holder")
        #expect(rust.aliveSubscriptions == 0)
        #expect(rust.missedCancelCount == 1)
        #expect(!rust.isMissedHandleAlive)
        #expect(list.statePublisher.value == nil)
        #expect(service.missedCountPublisher.value == 0)
    }
    
    @Test("Nothing starts again after the end, and a late update brings nothing back")
    func updateAfterEnd() async throws {
        let service = rust.makeService()
        service.start()
        let list = service.makeList()
        list.setOnScreen(true)
        service.end()
        
        let noRows = deferFailure(list.statePublisher, timeout: .milliseconds(300)) { $0 != nil }
        let noBadge = deferFailure(service.missedCountPublisher, timeout: .milliseconds(300)) { $0 != 0 }
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("a")]))
        rust.missedListeners[0].onUpdate(unseen: 5)
        service.start()
        list.setOnScreen(false)
        list.setOnScreen(true)
        list.setFilter(.missed)
        service.makeList().setOnScreen(true)
        try await noRows.fulfill()
        try await noBadge.fulfill()
        
        #expect(rust.madeCount == 1)
        #expect(rust.aliveSubscriptions == 0)
    }
    
    @Test("A list let go of by its screen ends its subscription")
    func listReleased() {
        let service = rust.makeService()
        var list: CallHistoryList? = service.makeList()
        list?.setOnScreen(true)
        #expect(rust.aliveSubscriptions == 1)
        
        list = nil
        
        #expect(rust.aliveSubscriptions == 0)
        #expect(rust.isHistoryAlive, "the session still holds it, for the badge")
    }
    
    // MARK: - The list
    
    @Test("A list asks for its calls when it first comes on the screen, and stays current when it is left")
    func onScreen() {
        let service = rust.makeService()
        let list = service.makeList()
        #expect(rust.madeCount == 0)
        list.setOnScreen(false)
        #expect(rust.subscribed.isEmpty)
        
        list.setOnScreen(true)
        #expect(rust.subscribed == [.all])
        list.setOnScreen(false)
        list.setOnScreen(true)
        
        #expect(rust.subscribed == [.all], "leaving keeps the subscription")
        #expect(rust.onScreen == ["0 true", "0 false", "0 true"])
        withExtendedLifetime(service) { }
    }
    
    @Test("Another filter's list is on the screen before the last one goes")
    func filterOnScreen() {
        let service = rust.makeService()
        let list = service.makeList()
        list.setOnScreen(true)
        rust.onSubscribe = { [rust] in #expect(rust.aliveSubscriptions == 1) }
        rust.aliveWhenSetOnScreen = []
        
        list.setFilter(.missed)
        
        #expect(rust.subscribed == [.all, .missed])
        #expect(rust.onScreen == ["0 true", "1 true"], "the first is only dropped, never set off the screen before")
        #expect(rust.aliveWhenSetOnScreen == [2], "at no moment is none")
        #expect(rust.aliveSubscriptions == 1)
        withExtendedLifetime(service) { }
    }
    
    @Test("A filter chosen before the list is seen asks for nothing, and one chosen off the screen stays off it")
    func filterOffScreen() {
        let service = rust.makeService()
        let list = service.makeList()
        list.setFilter(.missed)
        #expect(rust.subscribed.isEmpty)
        list.setOnScreen(true)
        list.setOnScreen(false)
        
        list.setFilter(.all)
        
        #expect(rust.subscribed == [.missed, .all])
        #expect(rust.onScreen == ["0 true", "0 false"])
        withExtendedLifetime(service) { }
    }
    
    @Test("An update of the filter before is ignored, and its rows stay until the new filter's come")
    func updateOfTheFilterBefore() async throws {
        let service = rust.makeService()
        let list = service.makeList()
        list.setOnScreen(true)
        let all = deferFulfillment(list.statePublisher) { $0?.rows.count == 2 }
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("a"), .mock("b")]))
        try await all.fulfill()
        list.setFilter(.missed)
        #expect(list.statePublisher.value?.rows.count == 2)
        
        let late = deferFailure(list.statePublisher, timeout: .milliseconds(300)) { $0?.rows.count == 3 }
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("a"), .mock("b"), .mock("c")]))
        try await late.fulfill()
        let missed = deferFulfillment(list.statePublisher) { $0?.filter == .missed }
        rust.listListeners[1].onUpdate(state: .mock(rows: [.mock("a")]))
        try await missed.fulfill()
        #expect(list.statePublisher.value?.rows.map(\.id) == ["a"])
        withExtendedLifetime(service) { }
    }
    
    // MARK: - The search
    
    @Test("The living list is searched, letter by letter in order, and never from the main thread")
    func query() async throws {
        let service = rust.makeService()
        let list = service.makeList()
        list.setOnScreen(true)
        for query in ["o", "ol", "ole", "ol", ""] {
            list.setQuery(query)
        }
        try await waitFor { rust.queryLog.queries.count == 5 }
        #expect(rust.queryLog.queries == ["0 o", "0 ol", "0 ole", "0 ol", "0 "])
        #expect(!rust.queryLog.wasAskedOnMain)
        #expect(rust.subscribed == [.all])
        withExtendedLifetime(service) { }
    }
    
    @Test("An answer to other letters than those typed is no answer")
    func answerToTheLettersBefore() async throws {
        let service = rust.makeService()
        let list = service.makeList()
        list.setOnScreen(true)
        list.setQuery("ol")
        let late = deferFailure(list.statePublisher, timeout: .milliseconds(300)) { $0 != nil }
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("a")]))
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("a")], query: "o"))
        try await late.fulfill()
        
        let answer = deferFulfillment(list.statePublisher) { $0?.query == "ol" }
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("b")], query: "ol"))
        try await answer.fulfill()
        #expect(list.statePublisher.value?.rows.map(\.id) == ["b"])
        withExtendedLifetime(service) { }
    }
    
    @Test("A search goes over all calls whatever the filter, and its end brings the filter's own back; the list never leaves the screen")
    func queryUnderAFilter() async throws {
        let service = rust.makeService()
        let list = service.makeList()
        list.setFilter(.missed)
        list.setOnScreen(true)
        rust.aliveWhenSetOnScreen = []
        
        list.setQuery("ol")
        #expect(rust.subscribed == [.missed, .all])
        list.setQuery("ole")
        try await waitFor { rust.queryLog.queries == ["1 ol", "1 ole"] }
        list.setQuery("")
        
        #expect(rust.subscribed == [.missed, .all, .missed])
        #expect(rust.onScreen == ["0 true", "1 true", "2 true"])
        #expect(rust.aliveWhenSetOnScreen == [2, 2])
        #expect(list.filter == .missed)
        withExtendedLifetime(service) { }
    }
    
    @Test("A search begun off the screen is asked for with the list, once it is seen")
    func queryOffScreen() async throws {
        let service = rust.makeService()
        let list = service.makeList()
        list.setQuery("ol")
        #expect(rust.subscribed.isEmpty)
        list.setOnScreen(true)
        try await waitFor { rust.queryLog.queries == ["0 ol"] }
        
        service.end()
        list.setQuery("ole")
        try await Task.sleep(for: .milliseconds(100))
        #expect(rust.queryLog.queries == ["0 ol"])
    }
    
    // MARK: - Deleting
    
    @Test("A deletion the device couldn't keep says so, and a signed-out account's says nothing")
    func deleteFails() async {
        let service = rust.makeService()
        service.start()
        #expect(await service.delete(callIDs: ["a", "b"]))
        #expect(rust.deleted == [["a", "b"]])
        
        rust.failsToDelete = true
        #expect(await !service.delete(callIDs: ["c"]))
        
        service.end()
        #expect(await service.delete(callIDs: ["c"]))
        #expect(rust.deleted.count == 2)
    }
    
    // MARK: - The account goes
    
    @Test("Signing out lets go of that account's calls before anything is waited for, and of no other's")
    func signOut() async {
        let bobsRust = RustCallHistory()
        let manager = makeManager()
        let alice = ClientProxyMock(.init(userID: "@alice:spiral.md"))
        let aliceSession = makeSession(alice, rust: rust)
        let bobSession = makeSession(ClientProxyMock(.init(userID: "@bob:spiral.md")), rust: bobsRust)
        manager.addNewSession(aliceSession)
        manager.addNewSession(bobSession)
        aliceSession.callHistory?.start()
        bobSession.callHistory?.start()
        #expect(rust.isHistoryAlive)
        var wasAliveAtTheFirstWait: Bool?
        alice.pauseServicesClosure = { [rust] in wasAliveAtTheFirstWait = wasAliveAtTheFirstWait ?? rust.isHistoryAlive }
        
        await manager.logout(userID: "@alice:spiral.md")
        
        #expect(wasAliveAtTheFirstWait == false)
        #expect(!rust.isHistoryAlive, "the session object itself is still held here")
        #expect(bobsRust.isHistoryAlive)
    }
    
    @Test("A forgotten PIN and cleared caches let go of the calls too")
    func resetAndClearCaches() async {
        let manager = makeManager()
        let session = makeSession(ClientProxyMock(.init(userID: "@alice:spiral.md")), rust: rust)
        manager.addNewSession(session)
        session.callHistory?.start()
        manager.reset()
        #expect(!rust.isHistoryAlive)
        
        let otherRust = RustCallHistory()
        let clientProxy = ClientProxyMock(.init(userID: "@bob:spiral.md"))
        clientProxy.clearCachesReturnValue = .success(())
        let otherSession = makeSession(clientProxy, rust: otherRust)
        let otherManager = makeManager { .success(makeSession(ClientProxyMock(.init(userID: "@bob:spiral.md")), rust: RustCallHistory())) }
        otherManager.addNewSession(otherSession)
        otherSession.callHistory?.start()
        await otherManager.clearCaches(userID: "@bob:spiral.md")
        #expect(!otherRust.isHistoryAlive)
    }
    
    @Test("A client that is signing out gives no history")
    func clientSigningOut() async throws {
        let client = ClientSDKMock(.init(userID: "@alice:spiral.md"))
        client.spiralCallHistoryReturnValue = SpiralCallHistorySDKMock()
        let clientProxy = try await ClientProxy(client: client,
                                                networkMonitor: NetworkMonitorMock(.init()),
                                                userSettings: AppSettings.volatile().userSettings(for: "@alice:spiral.md"),
                                                analyticsService: AnalyticsServiceMock(.init()))
        #expect(clientProxy.spiralCallHistory() != nil)
        await clientProxy.logout()
        #expect(clientProxy.spiralCallHistory() == nil)
    }
    
    // MARK: - What a log could say
    
    @Test("No description of a row or a list names a person, a chat or a call")
    func descriptions() throws {
        let state = CallHistoryState(.mock(rows: [.mock("$secret-call", roomID: "!secret-room", peerUserID: "@secret:spiral.md")]), filter: .all)
        let row = try #require(state.rows.first)
        for text in ["\(state)", String(reflecting: state), "\(row)", String(reflecting: row), "\([row])"] {
            #expect(!text.contains("secret"), "\(text)")
        }
    }
    
    // MARK: - Helpers
    
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
    
    private func makeManager(restored: @escaping () -> Result<UserSessionProtocol, UserSessionStoreError> = { .failure(.failedRestoringLogin) }) -> UserSessionManager {
        let store = UserSessionStoreMock()
        store.userIDs = []
        store.restoreUserSessionUserIDClosure = { _ in restored() }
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
    
    private func makeSession(_ clientProxy: ClientProxyMock, rust: RustCallHistory) -> UserSessionMock {
        let session = UserSessionMock(.init(clientProxy: clientProxy))
        session.callHistory = rust.makeService()
        return session
    }
}

/// What Rust was asked to search for: off the main thread, where a mock's own properties can't be.
final nonisolated class QueryLog: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (queries: [String](), wasAskedOnMain: false))
    
    var queries: [String] {
        state.withLock(\.queries)
    }
    
    var wasAskedOnMain: Bool {
        state.withLock(\.wasAskedOnMain)
    }
    
    func append(_ query: String) {
        let isMain = Thread.isMainThread
        state.withLock {
            $0.queries.append(query)
            $0.wasAskedOnMain = $0.wasAskedOnMain || isMain
        }
    }
}

/// Rust's side of a call history: what it was asked for, what of it is still held, and its listeners to speak through.
final class RustCallHistory {
    private(set) var madeCount = 0
    private(set) var subscribed = [SpiralCallFilter]()
    /// «which list, on or off», in order.
    private(set) var onScreen = [String]()
    var aliveWhenSetOnScreen = [Int]()
    private(set) var loadMoreCount = 0
    /// «which list, for what», in order.
    let queryLog = QueryLog()
    private(set) var deleted = [[String]]()
    var failsToDelete = false
    var onSubscribe: (() -> Void)?
    
    private(set) var listListeners = [SpiralCallHistoryListener]()
    private(set) var missedListeners = [SpiralMissedCallsListener]()
    
    private weak var history: SpiralCallHistorySDKMock?
    private(set) var missedCancelCount = 0
    private weak var missedHandle: TaskHandleSDKMock?
    private var subscriptions = [WeakSubscription]()
    
    private struct WeakSubscription {
        weak var subscription: SpiralCallHistorySubscriptionSDKMock?
    }
    
    var isHistoryAlive: Bool {
        history != nil
    }
    
    var isMissedHandleAlive: Bool {
        missedHandle != nil
    }
    
    var aliveSubscriptions: Int {
        subscriptions.count { $0.subscription != nil }
    }
    
    func makeService() -> CallHistoryService {
        CallHistoryService { self.makeHistory() }
    }
    
    private func makeHistory() -> SpiralCallHistoryProtocol {
        madeCount += 1
        let history = SpiralCallHistorySDKMock()
        self.history = history
        history.subscribeFilterListenerClosure = { [unowned self] filter, listener in
            onSubscribe?()
            let index = subscribed.count
            subscribed.append(filter)
            listListeners.append(listener)
            let subscription = SpiralCallHistorySubscriptionSDKMock()
            subscription.setOnScreenIsOnScreenClosure = { [unowned self] in
                onScreen.append("\(index) \($0)")
                aliveWhenSetOnScreen.append(aliveSubscriptions)
            }
            subscription.setQueryQueryClosure = { @Sendable [queryLog] in queryLog.append("\(index) \($0)") }
            subscription.loadMoreClosure = { [unowned self] in loadMoreCount += 1 }
            subscriptions.append(WeakSubscription(subscription: subscription))
            return subscription
        }
        history.subscribeToUnseenMissedListenerClosure = { [unowned self] listener in
            missedListeners.append(listener)
            let handle = TaskHandleSDKMock()
            handle.cancelClosure = { [unowned self] in missedCancelCount += 1 }
            missedHandle = handle
            return handle
        }
        history.deleteCallIdsClosure = { [unowned self] callIDs in
            deleted.append(callIDs)
            if failsToDelete { throw ClientError.Generic(msg: "disk full", details: nil) }
        }
        return history
    }
}
