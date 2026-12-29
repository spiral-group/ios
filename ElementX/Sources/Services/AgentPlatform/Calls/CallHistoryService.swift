//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, the Calls tab): the session's one hold of Rust's call history, the badge's count and every list.
//

import Combine
import Foundation
import MatrixRustSDK

/// The calls of one account, for as long as it is signed in.
///
/// Rust keeps the history while anybody holds it, so it is held here and nowhere else, and let go of with every list and
/// the badge when the account is signed out: nothing of who called whom stays, though the client may live on.
final class CallHistoryService {
    private let makeHistory: () -> SpiralCallHistoryProtocol?
    private var history: SpiralCallHistoryProtocol?
    private var missedCountHandle: TaskHandle?
    private var lists = [WeakList]()
    private var isEnded = false
    
    private let missedCountSubject = CurrentValueSubject<Int, Never>(0)
    /// The missed calls the person hasn't seen in the tab, on any device; 0 is no badge.
    var missedCountPublisher: CurrentValuePublisher<Int, Never> {
        missedCountSubject.asCurrentValuePublisher()
    }
    
    private struct WeakList {
        weak var list: CallHistoryList?
    }
    
    init(makeHistory: @escaping () -> SpiralCallHistoryProtocol?) {
        self.makeHistory = makeHistory
    }
    
    convenience init(clientProxy: ClientProxyProtocol) {
        self.init { [weak clientProxy] in clientProxy?.spiralCallHistory() }
    }
    
    /// The account is on screen: its history starts, once, and the badge follows it.
    func start() {
        guard !isEnded, history == nil else { return }
        guard let history = makeHistory() else {
            MXLog.error("The client has no call history.")
            return
        }
        self.history = history
        missedCountHandle = history.subscribeToUnseenMissed(listener: SDKListener<UInt32>.onMainActor { [weak self] count in
            guard let self, !isEnded, missedCountSubject.value != Int(count) else { return }
            missedCountSubject.send(Int(count))
        })
    }
    
    /// A list, which asks for its calls when it first comes on the screen.
    func makeList() -> CallHistoryList {
        let list = CallHistoryList { [weak self] filter, listener in
            guard let self else { return nil }
            start()
            return history?.subscribe(filter: filter.rustValue, listener: listener)
        }
        if isEnded {
            list.end()
        } else {
            lists.removeAll { $0.list == nil }
            lists.append(WeakList(list: list))
        }
        return list
    }
    
    /// Deletes calls from the history on all the person's devices; their chats still show them. The rows go with Rust's
    /// next list. False when this device couldn't keep the deletion: then nothing was deleted.
    func delete(callIDs: [String]) async -> Bool {
        guard let history else { return isEnded }
        do {
            try await history.delete(callIds: callIDs)
            return true
        } catch {
            // The error's own words aren't ours to trust with whose calls these are.
            MXLog.error("\(callIDs.count) calls couldn't be deleted from the history.")
            return isEnded
        }
    }
    
    /// The account is signed out, or its caches are cleared and its session replaced. Nothing starts again after.
    func end() {
        isEnded = true
        lists.forEach { $0.list?.end() }
        lists.removeAll()
        missedCountHandle?.cancel()
        missedCountHandle = nil
        history = nil
        missedCountSubject.send(0)
    }
}

/// One list of calls, whose filter can change, and which can be searched. Whether the person sees it is the one switch with a
/// price: on the screen, every missed call counts as seen on all their devices, and Rust asks the server for older calls.
final class CallHistoryList {
    /// Rust makes the searched list on the thread that asks: never the main one, and in turn, so that the last letters win.
    private static let queries = DispatchQueue(label: "md.spiral.call-history-queries", qos: .userInitiated)
    
    private let subscribe: (CallHistoryFilter, SpiralCallHistoryListener) -> SpiralCallHistorySubscriptionProtocol?
    private var subscription: SpiralCallHistorySubscriptionProtocol?
    /// The one the subscription was made with.
    private var subscribedFilter = CallHistoryFilter.all
    /// Which subscription's updates count: one more may come just after another one took its place.
    private var generation = 0
    private var isEnded = false
    private(set) var isOnScreen = false
    private(set) var filter = CallHistoryFilter.all
    /// What is searched for, in all calls whatever the filter; empty without a search.
    private(set) var query = ""
    
    private var wantedFilter: CallHistoryFilter {
        query.isEmpty ? filter : .all
    }
    
    private let stateSubject = CurrentValueSubject<CallHistoryState?, Never>(nil)
    /// Nil until Rust's first answer, and again once the list has ended. The rows of another filter, or of the letters
    /// before, stay until the new ones come; which they are, the state says.
    var statePublisher: CurrentValuePublisher<CallHistoryState?, Never> {
        stateSubject.asCurrentValuePublisher()
    }
    
    fileprivate init(subscribe: @escaping (CallHistoryFilter, SpiralCallHistoryListener) -> SpiralCallHistorySubscriptionProtocol?) {
        self.subscribe = subscribe
    }
    
    /// The person sees the list, or doesn't any more. The first time it is asked for; left, it stays current.
    func setOnScreen(_ isOnScreen: Bool) {
        guard !isEnded, isOnScreen != self.isOnScreen else { return }
        self.isOnScreen = isOnScreen
        if let subscription {
            subscription.setOnScreen(isOnScreen: isOnScreen)
        } else if isOnScreen {
            open()
        }
    }
    
    func setFilter(_ filter: CallHistoryFilter) {
        guard !isEnded, filter != self.filter else { return }
        self.filter = filter
        if subscription != nil, subscribedFilter != wantedFilter { open() }
    }
    
    /// Searches the living list at every letter; empty ends the search and brings the filter's calls back.
    /// - Parameter query: Without spaces around it: Rust gives the same text back with the rows that answer it.
    func setQuery(_ query: String) {
        guard !isEnded, query != self.query else { return }
        self.query = query
        guard let subscription else { return }
        if subscribedFilter == wantedFilter {
            Self.queries.async { subscription.setQuery(query: query) }
        } else {
            open()
        }
    }
    
    /// The person came to the end of the list: once each time they scroll there, never because an update came.
    func loadMore() {
        subscription?.loadMore()
    }
    
    /// Drops the subscription for good. The rows stay as they are, for a screen on its way out.
    func close() {
        isEnded = true
        isOnScreen = false
        generation += 1
        subscription?.setOnScreen(isOnScreen: false)
        subscription = nil
    }
    
    /// Drops the subscription and what it brought.
    func end() {
        close()
        stateSubject.send(nil)
    }
    
    private func open() {
        generation += 1
        subscribedFilter = wantedFilter
        let (filter, query, generation) = (wantedFilter, query, generation)
        let next = subscribe(filter, SDKListener<SpiralCallHistoryState>.onMainActor { [weak self] state in
            // An answer to other letters was on its way when these were typed.
            guard let self, self.generation == generation, state.query == self.query else { return }
            stateSubject.send(CallHistoryState(state, filter: filter))
        })
        if let next, !query.isEmpty { Self.queries.async { next.setQuery(query: query) } }
        // On the screen before the last one goes, so that at no moment is none.
        if isOnScreen { next?.setOnScreen(isOnScreen: true) }
        subscription = next
    }
}
