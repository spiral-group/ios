//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, multi-account): an account's presence PUTs for the
// tests: what was sent, in order, and calls held or answered with a 429.
//

import Foundation
import MatrixRustSDK
@testable import Spiral

/// Records a client proxy's presence PUTs. A call can be held until `release()`, or answered with a 429.
final class PresencePUTs: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [ClientProxyPresence] = []
    private var heldCalls: Set<Int> = []
    private var rateLimitedCalls: [Int: UInt64?] = [:]
    private let gate = PresenceGate()
    
    /// Every PUT asked for, in order, the ones still held included.
    var presences: [ClientProxyPresence] {
        lock.withLock { sent }
    }
    
    func attach(to clientProxy: ClientProxyMock) {
        clientProxy.configurePresenceSendImmediatelyClosure = { [self] presence, _ in
            let (isHeld, rateLimit) = lock.withLock {
                let call = sent.count
                sent.append(presence)
                return (heldCalls.contains(call), rateLimitedCalls[call])
            }
            if isHeld {
                await gate.wait()
            }
            if let rateLimit {
                return .failure(.sdkError(ClientError.MatrixApi(kind: .limitExceeded(retryAfterMs: rateLimit),
                                                                code: "M_LIMIT_EXCEEDED",
                                                                msg: "Too Many Requests",
                                                                details: nil)))
            }
            return .success(())
        }
    }
    
    /// The call with this 0-based index waits for `release()`.
    func hold(call: Int) {
        lock.withLock { _ = heldCalls.insert(call) }
    }
    
    func release() {
        gate.open()
    }
    
    /// The call with this 0-based index is answered with a 429.
    func rateLimit(call: Int, retryAfterMs: UInt64?) {
        lock.withLock { rateLimitedCalls[call] = .some(retryAfterMs) }
    }
    
    /// Waits until `count` PUTs were asked for.
    func waitForCalls(_ count: Int) async throws {
        for _ in 0..<300 where presences.count < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard presences.count >= count else { throw PresencePUTsError.notCalled }
    }
    
    enum PresencePUTsError: Error {
        case notCalled
    }
}

/// Holds whoever waits on it until it opens.
final class PresenceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    
    func wait() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if isOpen {
                    continuation.resume()
                } else {
                    continuations.append(continuation)
                }
            }
        }
    }
    
    func open() {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            defer { continuations.removeAll() }
            return continuations
        }
        waiting.forEach { $0.resume() }
    }
}
