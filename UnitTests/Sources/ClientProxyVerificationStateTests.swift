//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4): the SDK reports the session's verification state in
// order, but the first report that isn't `unknown` waits while the session
// verification controller is built. A newer report must not be overwritten by
// that older one finishing late (dev-stack E2E ID1: a self-signed device was
// left at «Confirm your digital identity», verified → unverified 230 ms later).
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Synchronization
import Testing

/// Holds the first `getSessionVerificationController` call until it is opened,
/// the way the SDK's call waits for the user's identity.
private nonisolated final class ControllerGate: Sendable {
    private struct State {
        var isOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var calls = 0
    }

    private let state = Mutex(State())
    private let started: AsyncStream<Void>.Continuation
    let firstCallStarted: AsyncStream<Void>

    init() {
        (firstCallStarted, started) = AsyncStream.makeStream()
    }

    /// How many times the SDK was asked for the controller.
    var calls: Int {
        state.withLock { $0.calls }
    }

    /// Only the first call waits; later ones return at once, as they do in the SDK
    /// once the identity is known.
    func enter() async {
        let isFirst = state.withLock { state in
            state.calls += 1
            return state.calls == 1
        }
        guard isFirst else { return }
        started.yield()
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                if state.isOpen { return true }
                state.waiting.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            state.isOpen = true
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }
}

private nonisolated final class CapturedListener: Sendable {
    private let value = Mutex<VerificationStateListener?>(nil)

    var listener: VerificationStateListener? {
        value.withLock { $0 }
    }

    func capture(_ listener: VerificationStateListener) {
        value.withLock { $0 = listener }
    }
}

@MainActor
struct ClientProxyVerificationStateTests {
    let encryption = EncryptionSDKMock(.init(verificationState: .unknown))
    let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
    private let captured = CapturedListener()
    private let gate = ControllerGate()

    init() {
        encryption.verificationStateListenerListenerClosure = { [captured] listener in
            captured.capture(listener)
            return TaskHandleSDKMock()
        }
        client.encryptionReturnValue = encryption
        let controller = SessionVerificationControllerSDKMock()
        client.getSessionVerificationControllerClosure = { [gate] in
            await gate.enter()
            return controller
        }
    }

    private func makeClientProxy() async throws -> ClientProxy {
        try await ClientProxy(client: client,
                              networkMonitor: NetworkMonitorMock(.init()),
                              userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                              analyticsService: AnalyticsServiceMock(.init()))
    }

    /// Waits until `condition` holds, giving the proxy's tasks the main actor meanwhile.
    /// Returns whether it held before `timeout`.
    private func wait(upTo timeout: Duration = .seconds(10), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @Test
    func aStaleUpdateFinishingLateDoesNotOverwriteTheLatestState() async throws {
        let clientProxy = try await makeClientProxy()
        let listener = try #require(captured.listener)
        var started = gate.firstCallStarted.makeAsyncIterator()
        var published: [SessionVerificationState] = []
        let recorder = clientProxy.verificationStatePublisher.dropFirst().sink { published.append($0) }
        defer { recorder.cancel() }

        // The SDK reports `unverified` while the identity is being set up; building
        // the controller for it waits.
        encryption.verificationStateReturnValue = .unverified
        listener.onUpdate(status: .unverified)
        await started.next()

        // Then the self-signed identity arrives and the SDK reports `verified`,
        // before the older report's wait ends.
        encryption.verificationStateReturnValue = .verified
        listener.onUpdate(status: .verified)
        gate.open()

        // One publication for each report.
        let handledBoth = await wait { published.count == 2 }
        #expect(handledBoth)
        #expect(published.last == .verified)
        // The report that waited publishes the SDK's state when it finishes, not the
        // stale `unverified` it was called with, so the screen never sees it.
        #expect(!published.contains(.unverified))
    }

    /// One consumer: while a report waits for the controller, newer ones queue
    /// (only the newest is kept) instead of each asking the SDK on its own.
    @Test
    func reportsAreHandledOneAtATimeKeepingTheNewest() async throws {
        let clientProxy = try await makeClientProxy()
        let listener = try #require(captured.listener)
        var started = gate.firstCallStarted.makeAsyncIterator()
        var published: [SessionVerificationState] = []
        let recorder = clientProxy.verificationStatePublisher.dropFirst().sink { published.append($0) }
        defer { recorder.cancel() }

        encryption.verificationStateReturnValue = .unverified
        listener.onUpdate(status: .unverified)
        await started.next()

        listener.onUpdate(status: .unverified)
        encryption.verificationStateReturnValue = .verified
        listener.onUpdate(status: .verified)

        // A task per report would ask for the controller twice more while the first call is held.
        let askedAgain = await wait(upTo: .milliseconds(500)) { gate.calls > 1 }
        #expect(!askedAgain)
        #expect(published.isEmpty)

        gate.open()

        // The held report, then only the newest queued one.
        let handledTwo = await wait { published.count == 2 }
        #expect(handledTwo)
        let handledMore = await wait(upTo: .milliseconds(500)) { published.count > 2 }
        #expect(!handledMore)
        #expect(published == [.verified, .verified])
        #expect(gate.calls == 1)
    }

    /// Signing out releases the proxy, and its consumer must not outlive it.
    @Test(.timeLimit(.minutes(1)))
    func theConsumerEndsWhenTheProxyIsReleased() async throws {
        var clientProxy: ClientProxy? = try await makeClientProxy()
        let consumer = try #require(clientProxy?.verificationStateUpdatesTask)
        weak var releasedProxy = clientProxy

        clientProxy = nil

        // The proxy's own start-up tasks hold it until they finish.
        let released = await wait { releasedProxy == nil }
        #expect(released)
        #expect(consumer.isCancelled)
        guard consumer.isCancelled else { return }
        await consumer.value // Returns only once the loop has ended.
    }
}
