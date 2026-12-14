//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 R1): stores over `spiral-platform`'s real cores, for
// previews and tests. Their sync belongs to a client with no session, so its
// stream never opens; the cores work, and what they ask for (reads, sends)
// reaches the store's services like in the app. The cores keep their driver
// alive, so a store needs nothing else held.
//

import Foundation
import MatrixRustSDK

extension PlatformSync {
    /// A sync of the shared session-less client.
    static func standaloneSync(me: String, effects: SpiralPlatformEffects) -> SpiralPlatformSyncProtocol {
        // swiftlint:disable:next force_try
        try! sessionlessClient.spiralPlatformSync(config: SpiralPlatformConfig(baseUrl: "http://127.0.0.1:9", language: nil, userAgent: nil),
                                                  me: me,
                                                  effects: effects)
    }

    /// Built once, in memory, with no session and no network: its tokens are none, so no stream opens.
    nonisolated private static let sessionlessClient: Client = {
        nonisolated(unsafe) var built: Client?
        let done = DispatchSemaphore(value: 0)
        // The SDK builds on its own runtime; the caller (often the main actor) only waits.
        Task.detached {
            built = try? await ClientBuilder()
                .homeserverUrl(url: "http://127.0.0.1:9")
                .inMemoryStore()
                .slidingSyncVersionBuilder(versionBuilder: .none)
                .build()
            done.signal()
        }
        done.wait()
        guard let built else { fatalError("The session-less client for standalone stores could not be built") }
        return built
    }()
}

extension FeedStore {
    /// A store over standalone cores (`PlatformSync.standaloneSync`).
    static func standalone(feedService: FeedServiceProtocol, currentUserID: String) -> FeedStore {
        let effects = PlatformSyncEffects()
        let sync = PlatformSync.standaloneSync(me: currentUserID, effects: effects)
        let store = FeedStore(feedService: feedService, currentUserID: currentUserID, core: sync.feed())
        effects.feedStore = store
        return store
    }
}

extension AgentsStore {
    /// A store over standalone cores (`PlatformSync.standaloneSync`).
    static func standalone(service: AgentPlatformServiceProtocol) -> AgentsStore {
        let effects = PlatformSyncEffects()
        let sync = PlatformSync.standaloneSync(me: "@me:spiral.md", effects: effects)
        let store = AgentsStore(service: service, core: sync.agents())
        effects.agentsStore = store
        return store
    }
}
