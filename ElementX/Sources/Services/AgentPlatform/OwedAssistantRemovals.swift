//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, SDK spiral.11): a removal of one's own assistant that the server never answered is sent again until
// it does, whatever became of its call. What is owed, and when it goes again, is Rust's (`SpiralOwedEnds`); this carries it:
// the text it keeps, the requests, the one timer, and the time iOS gives in the background.
//

import Combine
import Foundation
import MatrixRustSDK
import UIKit

/// The removals of the person's own assistants from their calls, for one signed-in account.
///
/// It lives with the session, so a client restored without a screen (a call's push, a background refresh) sends what is still
/// owed too. The person isn't told of any of it (operator, 2026-12-22, «Нічого не показувати»).
///
/// Not in the notification extension, a second process beside this one. And after the person has force-quit the app iOS wakes
/// it for nothing but a call's push: until then, or until they open it, an owed removal waits. Accepted.
final class OwedAssistantRemovals {
    /// What the app needs around the requests; a test passes its own.
    struct Surroundings {
        var clock: () -> SpiralOwedEndsClock = {
            .init(nowMs: SpiralCallClock.now, epochMs: Int64(Date().timeIntervalSince1970 * 1000))
        }
        
        var foregroundEntries = NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .map { _ in }.eraseToAnyPublisher()
        var isInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }
        /// Asks iOS not to suspend the app, until the returned closure is called or `onExpiry` has been.
        var holdInBackground: (_ onExpiry: @escaping @MainActor () -> Void) -> @MainActor () -> Void = { onExpiry in
            let hold = BackgroundHold(onExpiry: onExpiry)
            return { hold.end() }
        }
    }
    
    private let core: SpiralOwedEnds
    /// Keeps Rust's text of what is owed; nil removes it. Sync, so nothing is on its way that isn't remembered.
    private let store: (String?) -> Void
    private let send: (_ sessionID: String) async -> PlatformAnswer
    private let surroundings: Surroundings
    
    /// How many removals are on their way.
    private let outSubject = CurrentValueSubject<Int, Never>(0)
    /// When Rust looks next; nil when nothing is owed.
    private var nextLookAtMs: UInt64?
    // periphery:ignore - auto cancels when reassigned
    @CancellableTask private var lookTask: Task<Void, Never>?
    private var endBackgroundHold: (@MainActor () -> Void)?
    private var isClosed = false
    private var cancellables = Set<AnyCancellable>()
    
    private let answeredSubject = PassthroughSubject<Void, Never>()
    /// The server answered a removal that was sent again.
    var answeredPublisher: AnyPublisher<Void, Never> {
        answeredSubject.eraseToAnyPublisher()
    }
    
    /// Asks iOS for the app's background refresh; the app sets it.
    var askForBackgroundRefresh: () -> Void = { }
    
    /// - Parameters:
    ///   - stored: What `store` was last given.
    ///   - reachability: Whether the homeserver can be reached: coming back is Rust's cue to try at once.
    init(stored: String?,
         store: @escaping (String?) -> Void,
         reachability: AnyPublisher<HomeserverReachability, Never>,
         surroundings: Surroundings = .init(),
         send: @escaping (_ sessionID: String) async -> PlatformAnswer) {
        self.store = store
        self.surroundings = surroundings
        self.send = send
        core = SpiralOwedEnds(stored: stored, clock: surroundings.clock())
        look()
        
        reachability
            .scan((was: HomeserverReachability?.none, now: HomeserverReachability?.none)) { ($0.now, $1) }
            .filter { $0.was == .unreachable && $0.now == .reachable }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.step { $0.wake(clock: $1) } }
            .store(in: &cancellables)
        surroundings.foregroundEntries
            .sink { [weak self] _ in self?.look() }
            .store(in: &cancellables)
    }
    
    convenience init(service: AgentPlatformServiceProtocol, clientProxy: ClientProxyProtocol, accountSettings: AccountSettings) {
        self.init(stored: accountSettings.owedAssistantRemovals,
                  store: { accountSettings.owedAssistantRemovals = $0 },
                  reachability: clientProxy.homeserverReachabilityPublisher.eraseToAnyPublisher(),
                  send: { await service.agentCenterAnswer(to: .end(sessionId: $0), roomID: "") }) // An end names its session alone.
    }
    
    // MARK: - The call's Agent Center
    
    /// Removes the assistant of `sessionID` for a tap on Remove; the answer is this one sending's.
    func end(sessionID: String) async -> PlatformAnswer {
        guard !isClosed else { return await send(sessionID) }
        let sending = core.sending(sessionId: sessionID, clock: surroundings.clock())
        outSubject.value += 1 // Before anything else is asked: an add tapped now waits for it.
        take(sending.step)
        return await send(sending.ownTry)
    }
    
    /// The person uses this session again: a removal still owed for it is forgotten. Before anything else is started.
    func usedAgain(sessionID: String) {
        step { $0.usedAgain(sessionId: sessionID, clock: $1) }
    }
    
    /// Sends an add with `request`. What is owed goes first, and the add waits until none of it is on its way: the server then
    /// ends the old session and the add makes a new one. Else the add may take the old one up, so no removal goes again while
    /// it is out, and the one owed for the session its answer names is forgotten.
    func add(_ request: () async -> PlatformAnswer) async -> PlatformAnswer {
        await settle { $0.wake(clock: $1) }
        // From here on none goes again; one that went between the two is waited for.
        await settle { $0.adding(clock: $1) }
        // Whatever came of it, a cancelled one too (status 0): Rust counts them and holds the rest until then.
        let answer = await request()
        step { $0.added(status: answer.status, body: answer.body, clock: $1) }
        return answer
    }
    
    /// The call is over. Behind the lock screen, or with another app in front, iOS suspends the app right after it: the time it
    /// gives on request goes to what is owed, and the rest to the background refresh.
    func callEnded() {
        guard isOwing, endBackgroundHold == nil, surroundings.isInBackground() else { return }
        endBackgroundHold = surroundings.holdInBackground { [weak self] in
            guard let self else { return }
            MXLog.info("The background time ended with a removal still owed")
            endBackgroundHold = nil
            askForBackgroundRefresh()
        }
    }
    
    // MARK: - The session
    
    /// Rust looks at what is owed, and what it sends then is waited for, as the app may be suspended after.
    func lookAndSend() async {
        await settle { $0.look(clock: $1) }
    }
    
    /// The account signs out: nothing is owed any more, and nothing is sent again.
    func signOut() {
        step { core, _ in core.signOut() }
        close()
    }
    
    /// The session is replaced by another of the same account, which reads what is stored: this one stores nothing after it.
    func close() {
        isClosed = true
        lookTask = nil
        cancellables.removeAll()
        letGoOfTheBackground()
    }
    
    // MARK: - Steps
    
    private var isOwing: Bool {
        nextLookAtMs != nil || outSubject.value > 0
    }
    
    private func look() {
        step { $0.look(clock: $1) }
    }
    
    private func step(_ step: (SpiralOwedEnds, SpiralOwedEndsClock) -> SpiralOwedEndsStep) {
        guard !isClosed else { return }
        take(step(core, surroundings.clock()))
    }
    
    /// Takes a step, and returns once no removal is on its way.
    private func settle(_ step: (SpiralOwedEnds, SpiralOwedEndsClock) -> SpiralOwedEndsStep) async {
        self.step(step)
        for await out in outSubject.values where out == 0 {
            return
        }
    }
    
    /// In this order: what is to be stored, then what is to be sent.
    private func take(_ step: SpiralOwedEndsStep) {
        switch step.store {
        case .write(let data): store(data)
        case .remove: store(nil)
        case .none: break
        }
        nextLookAtMs = step.nextLookAtMs
        lookTask = step.nextLookAtMs.map { time in
            Task { [weak self] in
                guard await SpiralCallClock.wait(until: time) else { return }
                self?.look()
            }
        }
        for again in step.sends {
            outSubject.value += 1
            Task {
                let answer = await send(again)
                if answer.status != 0 { answeredSubject.send(()) }
            }
        }
        if !isOwing { letGoOfTheBackground() }
    }
    
    /// One sending, counted as out already, until Rust has heard what came of it.
    private func send(_ endTry: SpiralOwedEndsTry) async -> PlatformAnswer {
        let answer = await send(endTry.sessionId)
        // One that goes again at once is out before this one is not.
        step { $0.answered(endTry: endTry, status: answer.status, retryAfter: answer.retryAfterSeconds.map(String.init), clock: $1) }
        outSubject.value -= 1
        if !isOwing { letGoOfTheBackground() }
        return answer
    }
    
    private func letGoOfTheBackground() {
        endBackgroundHold?()
        endBackgroundHold = nil
    }
}

/// The time iOS gives an app it is about to suspend.
private final class BackgroundHold {
    private var identifier = UIBackgroundTaskIdentifier.invalid
    
    init(onExpiry: @escaping @MainActor () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Owed assistant removals") { [weak self] in
            MainActor.assumeIsolated {
                self?.end() // First: `onExpiry` lets go of this, and iOS ends an app that doesn't end its task here.
                onExpiry()
            }
        }
    }
    
    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

extension UserSessionManagerProtocol {
    /// AGENT-PLATFORM (1.0.5): the owed removals of every account go out in the app's background refresh, which waits for
    /// their answers, `limit` at most: what isn't answered by then stays owed.
    func sendOwedAssistantRemovals(within limit: Duration) async {
        let removals = sessionsPublisher.value.compactMap(\.owedAssistantRemovals)
        await withTaskGroup { group in
            group.addTask {
                await withTaskGroup { accounts in
                    for removals in removals {
                        accounts.addTask { await removals.lookAndSend() }
                    }
                }
            }
            group.addTask { try? await Task.sleep(for: limit) }
            await group.next()
            group.cancelAll()
        }
    }
}
