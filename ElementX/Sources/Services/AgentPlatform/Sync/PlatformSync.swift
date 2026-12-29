//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: platform sync (decision 289; 1.0.4 R1). The session's one
// stream is `spiral-platform`'s, in the SDK: the connection (backoff, jitter,
// refusals, the 30-minute end, the position), the routing of changes, and the
// feed's and the Agents tab's state machines. This type only creates the
// session's sync and its two stores, performs what the cores ask for (reads,
// sends, waits) through the stores, and tells the sync about the app: the
// foreground, the network coming back or changing. The SDK's contract: `stop()` before a
// sign-out's request (`ClientProxy.logout`, `deactivateAccount`, the Spiral
// account's deletion), then the object goes with the session.
//

import Combine
import MatrixRustSDK
import Network
import SwiftUI

/// The line at the top of the feed's and the Agents tab's screens while the stream is not live.
enum PlatformSyncStatus: Equatable {
    case updating
    case noConnection
}

final class PlatformSync {
    let feedStore: FeedStore
    let agentsStore: AgentsStore

    private let sync: SpiralPlatformSyncProtocol
    private let isApplicationInBackground: () -> Bool
    private let reachability: AnyPublisher<HomeserverReachability, Never>?
    private let isSessionLive: () -> Bool
    private let appMoves: AnyPublisher<Bool, Never>
    private let networkInterfaces: AnyPublisher<String?, Never>

    /// Where the connection stands, as the SDK last told it.
    private(set) var state: SpiralSyncState = .idle
    private var stateSubscription: TaskHandle?
    private var isStarted = false
    /// The account's flow shows it (`start`) and hasn't stopped it since (`stop`): only then is the stream given back
    /// after a failed sign-out request (review N3).
    private var isShown = false
    /// A sign-out's request is on its way (`stopForASignOutRequest`): the stream stays closed whatever the flow asks.
    private var isSignOutRequestOnItsWay = false
    /// The session is being removed (`end`): nothing opens the stream again.
    private var isEnded = false
    private var cancellables = Set<AnyCancellable>()
    /// The app's returns to the foreground, for the whole session: a shown account whose stream a failed sign-out
    /// request left closed (the liveness said no for a passing reason) tries again then (review L1).
    private var foregroundReturns: AnyCancellable?

    /// `nil` when the SDK makes no sync (the base URL is not a URL).
    /// - Parameters:
    ///   - reachability: the homeserver's; its return ends the sync's wait for the network.
    ///   - isApplicationInBackground: read on `start`; later changes come as `appMoves`.
    ///   - networkInterfaces: the interface the phone sends by, at every update of its path, `nil` while there is no network.
    ///   - appMoves: `true` when the app comes to the foreground, `false` when it goes to the background.
    ///   - isSessionLive: the session is still this device's and no sign-out has begun; asked before the stream is
    ///     given back after a sign-out's request failed. No default: every caller says how it knows (review N1).
    ///   - makeSync: the session's sync, given the sink of its effects (`ClientProxy.makeSpiralPlatformSync`).
    init?(feedService: FeedServiceProtocol,
          agentsService: AgentPlatformServiceProtocol,
          currentUserID: String,
          reachability: AnyPublisher<HomeserverReachability, Never>? = nil,
          isApplicationInBackground: @escaping () -> Bool = { UIApplication.shared.applicationState == .background },
          isSessionLive: @escaping () -> Bool,
          appMoves: AnyPublisher<Bool, Never> = PlatformSync.appMoves,
          networkInterfaces: AnyPublisher<String?, Never> = PlatformSync.networkInterfaces,
          makeSync: (SpiralPlatformEffects) -> SpiralPlatformSyncProtocol?) {
        let effects = PlatformSyncEffects()
        guard let sync = makeSync(effects) else { return nil }
        self.sync = sync
        self.isApplicationInBackground = isApplicationInBackground
        self.reachability = reachability
        self.isSessionLive = isSessionLive
        self.appMoves = appMoves
        self.networkInterfaces = networkInterfaces
        feedStore = FeedStore(feedService: feedService, currentUserID: currentUserID, core: sync.feed())
        agentsStore = AgentsStore(service: agentsService, core: sync.agents())
        // Before `start`: no effect comes sooner.
        effects.feedStore = feedStore
        effects.agentsStore = agentsStore
        stateSubscription = sync.subscribeState(listener: PlatformSyncStateListener { [weak self] state in
            guard let self, state != self.state else { return }
            MXLog.info("The platform sync is \(state)")
            self.state = state
        })
        foregroundReturns = appMoves
            .filter { $0 }
            .sink { [weak self] _ in self?.openIfShownAndClosed() }
    }

    isolated deinit {
        sync.stop()
    }

    // MARK: - Lifecycle

    /// The account's flow shows it: opens the stream for the session (resuming from its position after a `stop`) and
    /// follows the app between the foreground and the background. Not while a sign-out's request is on its way, nor
    /// once the session is being removed.
    func start() {
        guard !isEnded else { return }
        isShown = true
        guard !isSignOutRequestOnItsWay else { return }
        open()
    }

    private func open() {
        guard !isStarted else { return }
        isStarted = true
        appMoves
            .sink { [weak self] isForeground in self?.sync.setForeground(foreground: isForeground) }
            .store(in: &cancellables)
        reachability?
            .removeDuplicates()
            .dropFirst()
            .filter { $0 == .reachable }
            .sink { [weak self] _ in self?.sync.retryNow() }
            .store(in: &cancellables)
        // Beside the above, which hears nothing of Wi-Fi giving way to mobile data without a gap; this one hears nothing of a
        // change under a VPN. Once for each change, not for each update of the path, and whatever the app is doing: when a new
        // connection is worth it is the SDK's to say.
        networkInterfaces
            .removeDuplicates()
            .dropFirst()
            .filter { $0 != nil }
            .sink { [weak self] _ in
                MXLog.info("The phone is on another network")
                self?.sync.retryNow()
            }
            .store(in: &cancellables)
        sync.start(inBackground: isApplicationInBackground())
    }

    /// The account's flow stops (signed out, or another account shown): closes the stream; the position is kept.
    func stop() {
        isShown = false
        close()
    }

    private func close() {
        isStarted = false
        cancellables.removeAll()
        sync.stop()
    }

    /// Closes the stream before a sign-out's request (the SDK keeps tokens after it), whatever the flow asks meanwhile;
    /// `startAgainAfterAFailedSignOutRequest` ends it.
    func stopForASignOutRequest() {
        isSignOutRequestOnItsWay = true
        close()
    }

    /// The session is being removed (`UserSessionManager`'s sign-out, from its first step): the stream closes for good,
    /// so a failed request's restart arriving during the teardown opens nothing (review N2).
    func end() {
        isEnded = true
        isShown = false
        close()
    }

    /// The app's moves between the background and the foreground.
    static var appMoves: AnyPublisher<Bool, Never> {
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).map { _ in false }
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in true })
            .eraseToAnyPublisher()
    }

    /// The interface the phone sends by, at every update of its network path; `nil` while there is no network.
    static var networkInterfaces: AnyPublisher<String?, Never> {
        Deferred {
            let interfaces = PassthroughSubject<String?, Never>()
            let tell: @MainActor (String?) -> Void = { interfaces.send($0) }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                let interface = path.status == .satisfied ? path.availableInterfaces.first?.name : nil
                // The monitor's queue is the main one.
                MainActor.assumeIsolated { tell(interface) }
            }
            return interfaces.handleEvents(receiveSubscription: { _ in monitor.start(queue: .main) },
                                           receiveCancel: { monitor.cancel() })
        }
        .eraseToAnyPublisher()
    }

    /// Gives the stream back after a sign-out's request failed (the Spiral account's deletion), only while the session
    /// is still this device's, no sign-out has begun and its flow shows it: the SDK opens a stopped sync again on
    /// `start`, and a stream for a removed or hidden account must not run (review A1, N1–N3). A hidden account's
    /// stream opens when its flow shows it again.
    func startAgainAfterAFailedSignOutRequest() {
        isSignOutRequestOnItsWay = false
        guard !isEnded, isSessionLive() else {
            MXLog.info("The session ended meanwhile: its platform sync stays stopped")
            return
        }
        guard isShown else { return }
        open()
    }

    /// A shown account whose stream is closed with nothing keeping it so (no sign-out request on its way, not ended)
    /// opens it, once the session is still live.
    private func openIfShownAndClosed() {
        guard isShown, !isStarted, !isSignOutRequestOnItsWay, !isEnded, isSessionLive() else { return }
        MXLog.info("The app is back: the platform sync opens again")
        open()
    }
}

/// Where the SDK's driver hands the cores' effects to the stores: on the session's task, so each batch hops to
/// the main actor, in order.
nonisolated final class PlatformSyncEffects: SpiralPlatformEffects, @unchecked Sendable {
    // Set on the main actor before the sync starts, read there only.
    @MainActor weak var feedStore: FeedStore? {
        didSet { feedStore?.effects = self }
    }

    @MainActor weak var agentsStore: AgentsStore?
    private let feedBatches = WorkOnItsWay()

    /// The feed's batches of effects handed over and not yet performed (`FeedStore.hasWorkOnItsWay`).
    var feedBatchesOnTheirWay: Int {
        feedBatches.count
    }

    func onFeedEffects(effects: [SpiralFeedEffect]) {
        feedBatches.begin()
        DispatchQueue.main.async { [weak self, feedBatches] in
            MainActor.assumeIsolated { self?.feedStore?.perform(effects) }
            feedBatches.end()
        }
    }

    func onAgentsEffects(effects: [SpiralAgentsEffect]) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.agentsStore?.perform(effects) }
        }
    }
}

private nonisolated final class PlatformSyncStateListener: SpiralSyncStateListener {
    private let onState: @MainActor @Sendable (SpiralSyncState) -> Void

    init(_ onState: @escaping @MainActor @Sendable (SpiralSyncState) -> Void) {
        self.onState = onState
    }

    func onUpdate(state: SpiralSyncState) {
        DispatchQueue.main.async { [onState] in
            MainActor.assumeIsolated { onState(state) }
        }
    }
}
