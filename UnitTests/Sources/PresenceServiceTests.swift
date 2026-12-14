//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
@testable import Spiral
import Testing
import UIKit

@MainActor
struct PresenceServiceTests {
    let clientProxy: ClientProxyMock
    let userSettings: UserSettings
    let notificationCenter: NotificationCenter
    
    let sendsSubject = PassthroughSubject<(presence: ClientProxyPresence, sendImmediately: Bool), Never>()
    
    init() {
        clientProxy = ClientProxyMock(.init())
        userSettings = UserSettings.mock()
        notificationCenter = NotificationCenter()
        
        clientProxy.configurePresenceSendImmediatelyClosure = { [sendsSubject] presence, sendImmediately in
            sendsSubject.send((presence, sendImmediately))
            return .success(())
        }
    }
    
    private func makeService(initialApplicationState: UIApplication.State, presenceLane: PresenceLane? = nil) -> PresenceService {
        PresenceService(presenceLane: presenceLane ?? PresenceLane(clientProxy: clientProxy), // AGENT-PLATFORM (1.0.4)
                        userSettings: userSettings,
                        notificationCenter: notificationCenter,
                        initialApplicationState: initialApplicationState)
    }
    
    @Test("Started on screen while sharing, it reports online")
    func serviceSeededActiveWhileSharingReportsOnline() async throws {
        userSettings.account.sharePresence = true
        
        let deferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        let service = makeService(initialApplicationState: .active)
        let send = try await deferred.fulfill()
        
        #expect(send.presence == .online)
        #expect(send.sendImmediately)
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.filter { $0.presence == .online }.count == 1)
        _ = service
    }
    
    @Test("Started in the background while sharing, it reports unavailable")
    func serviceSeededBackgroundedWhileSharingReportsUnavailable() async throws {
        userSettings.account.sharePresence = true
        
        let deferred = deferFulfillment(sendsSubject) { $0.presence == .unavailable }
        let service = makeService(initialApplicationState: .background)
        let send = try await deferred.fulfill()
        
        #expect(send.presence == .unavailable)
        #expect(send.sendImmediately)
        _ = service
    }
    
    @Test("Started on screen while not sharing, it reports offline")
    func serviceSeededActiveWhileNotSharingReportsOffline() async throws {
        userSettings.account.sharePresence = false
        
        let deferred = deferFulfillment(sendsSubject) { $0.presence == .offline }
        let service = makeService(initialApplicationState: .active)
        let send = try await deferred.fulfill()
        
        #expect(send.presence == .offline)
        #expect(send.sendImmediately)
        _ = service
    }
    
    @Test("Becoming active while sharing reports online at once")
    func becomingActiveNotificationWhileSharingReportsOnlineImmediately() async throws {
        userSettings.account.sharePresence = true
        let service = makeService(initialApplicationState: .background)
        
        let deferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        let send = try await deferred.fulfill()
        
        #expect(send.presence == .online)
        #expect(send.sendImmediately)
        _ = service
    }
    
    @Test("A stopped service sends nothing when the app becomes active")
    func aStoppedServiceSendsNothingWhenTheAppBecomesActive() async throws {
        userSettings.account.sharePresence = true
        // The seed send while backgrounded.
        let seeded = deferFulfillment(sendsSubject) { $0.presence == .unavailable }
        let service = makeService(initialApplicationState: .background)
        _ = try await seeded.fulfill()
        
        service.stop()
        
        let nothing = deferFailure(sendsSubject, timeout: .seconds(1)) { _ in true }
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        userSettings.account.sharePresence = false
        try await nothing.fulfill()
    }
    
    @Test("Entering the background while sharing reports unavailable at once")
    func enteringBackgroundWhileSharingReportsUnavailableImmediately() async throws {
        userSettings.account.sharePresence = true
        let initialDeferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        let service = makeService(initialApplicationState: .active)
        _ = try await initialDeferred.fulfill()
        
        let deferred = deferFulfillment(sendsSubject) { $0.presence == .unavailable }
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let send = try await deferred.fulfill()
        
        #expect(send.presence == .unavailable)
        #expect(send.sendImmediately)
        _ = service
    }
    
    @Test("Toggling sharing on screen reports online and offline")
    func togglingSharingWhileActiveDrivesOnlineAndOffline() async throws {
        userSettings.account.sharePresence = false
        let initialDeferred = deferFulfillment(sendsSubject) { $0.presence == .offline }
        let service = makeService(initialApplicationState: .active)
        _ = try await initialDeferred.fulfill()
        
        let onlineDeferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        userSettings.account.sharePresence = true
        let online = try await onlineDeferred.fulfill()
        #expect(online.presence == .online)
        #expect(online.sendImmediately)
        
        let offlineDeferred = deferFulfillment(sendsSubject) { $0.presence == .offline }
        userSettings.account.sharePresence = false
        let offline = try await offlineDeferred.fulfill()
        #expect(offline.presence == .offline)
        #expect(offline.sendImmediately)
        
        _ = service
    }
    
    @Test("A brief inactivity, like Notification Centre, sends nothing")
    func briefInactivityLikeNotificationCentreSendsNothing() async throws {
        userSettings.account.sharePresence = true
        
        let initialDeferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        let service = makeService(initialApplicationState: .active)
        _ = try await initialDeferred.fulfill()
        await Task.yield()
        
        // Pulling Notification Centre, Control Centre or the app switcher: resign, a pause, then active again.
        notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        await Task.yield()
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await Task.yield()
        
        let sent = clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence)
        #expect(!sent.contains(.unavailable))
        #expect(sent == [.online])
        _ = service
    }
    
    @Test("Launching inactive while sharing reports online")
    func launchingInactiveWhileSharingReportsOnline() async throws {
        userSettings.account.sharePresence = true
        
        // Inactive at launch is on screen, e.g. behind the app lock's Face ID sheet.
        let deferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        let service = makeService(initialApplicationState: .inactive)
        let send = try await deferred.fulfill()
        
        #expect(send.presence == .online)
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online])
        _ = service
    }
    
    @Test("Repeating the same state sends it only once")
    func repeatingTheSameStateSendsOnlyOnce() async throws {
        userSettings.account.sharePresence = true
        
        let initialDeferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        let service = makeService(initialApplicationState: .active)
        _ = try await initialDeferred.fulfill()
        await Task.yield()
        
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await Task.yield()
        
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online])
        _ = service
    }
    
    @Test("A failed send isn't retried until the desired presence changes")
    func failedImmediateSendIsNotRetriedUntilTheDesiredPresenceChanges() async throws {
        userSettings.account.sharePresence = true
        clientProxy.configurePresenceSendImmediatelyClosure = { [sendsSubject] presence, sendImmediately in
            sendsSubject.send((presence, sendImmediately))
            return presence == .online ? .failure(.forbiddenAccess) : .success(())
        }
        
        let initialDeferred = deferFulfillment(sendsSubject) { $0.presence == .online }
        let service = makeService(initialApplicationState: .active)
        _ = try await initialDeferred.fulfill()
        await Task.yield()
        
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await Task.yield()
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online])
        
        let transitionDeferred = deferFulfillment(sendsSubject) { $0.presence == .unavailable }
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        _ = try await transitionDeferred.fulfill()
        
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online, .unavailable])
        _ = service
    }
    
    @Test("A newer state goes out after the send on its way")
    func newerTransitionWinsWhenAnEarlierSendIsInFlight() async throws {
        userSettings.account.sharePresence = true
        
        let (onlineStartedStream, onlineStartedContinuation) = AsyncStream<Void>.makeStream()
        let (resumeOnlineSendStream, resumeOnlineSendContinuation) = AsyncStream<Void>.makeStream()
        clientProxy.configurePresenceSendImmediatelyClosure = { [sendsSubject] presence, sendImmediately in
            if presence == .online {
                onlineStartedContinuation.yield()
                var iterator = resumeOnlineSendStream.makeAsyncIterator()
                _ = await iterator.next()
            }
            
            sendsSubject.send((presence, sendImmediately))
            return .success(())
        }
        
        let onlineStartedDeferred = deferFulfillment(onlineStartedStream) { _ in true }
        let service = makeService(initialApplicationState: .active)
        try await onlineStartedDeferred.fulfill()
        
        let unavailableDeferred = deferFulfillment(sendsSubject) { $0.presence == .unavailable }
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        
        resumeOnlineSendContinuation.yield()
        resumeOnlineSendContinuation.finish()
        try await unavailableDeferred.fulfill()
        
        let applied = clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence)
        #expect(applied == [.online, .unavailable], "Expected in-order latest-wins drain, got \(applied)")
        _ = service
    }
    
    private struct BlockedFirstSend {
        let started: AsyncStream<Void>
        let resume: AsyncStream<Void>.Continuation
        /// Every send's 1-based index.
        let calls: PassthroughSubject<Int, Never>
    }
    
    /// Blocks the first send until `resume` yields.
    private func blockFirstSend() -> BlockedFirstSend {
        let (startedStream, startedContinuation) = AsyncStream<Void>.makeStream()
        let (resumeStream, resumeContinuation) = AsyncStream<Void>.makeStream()
        let calls = PassthroughSubject<Int, Never>()
        var callCount = 0
        clientProxy.configurePresenceSendImmediatelyClosure = { [sendsSubject] presence, sendImmediately in
            callCount += 1
            let call = callCount
            if call == 1 {
                startedContinuation.yield()
                var iterator = resumeStream.makeAsyncIterator()
                _ = await iterator.next()
            }
            
            sendsSubject.send((presence, sendImmediately))
            calls.send(call)
            return .success(())
        }
        return BlockedFirstSend(started: startedStream, resume: resumeContinuation, calls: calls)
    }
    
    // A request equal to the one in flight is queued, then dropped when that send finishes (`finishSending`):
    // Synapse rate-limits presence, so a second identical PUT must never go out (1.0.3 B12).
    @Test("Becoming active while online is on its way sends no duplicate")
    func becomingActiveWhileOnlineIsInFlightSendsNoDuplicate() async throws {
        userSettings.account.sharePresence = true
        let blocked = blockFirstSend()
        
        let startedDeferred = deferFulfillment(blocked.started) { _ in true }
        let service = makeService(initialApplicationState: .active)
        try await startedDeferred.fulfill()
        
        // A second didBecomeActive (e.g. Face ID finishing) while the launch's online is still on the wire.
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        
        let duplicateDeferred = deferFailure(blocked.calls, timeout: .milliseconds(500)) { $0 >= 2 }
        blocked.resume.yield()
        blocked.resume.finish()
        try await duplicateDeferred.fulfill()
        
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online])
        _ = service
    }
    
    @Test("Returning to the presence on its way drops the queued one")
    func returningToTheInFlightPresenceDropsTheQueuedOne() async throws {
        userSettings.account.sharePresence = true
        let blocked = blockFirstSend()
        
        let startedDeferred = deferFulfillment(blocked.started) { _ in true }
        let service = makeService(initialApplicationState: .active)
        try await startedDeferred.fulfill()
        
        // Away and back while online is in flight: the queued unavailable is superseded by what is already sent.
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        
        let extraDeferred = deferFailure(blocked.calls, timeout: .milliseconds(500)) { $0 >= 2 }
        blocked.resume.yield()
        blocked.resume.finish()
        try await extraDeferred.fulfill()
        
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online])
        _ = service
    }
    
    @Test("Releasing the service drops its queued send")
    func deinitCancelsPendingSend() async throws {
        userSettings.account.sharePresence = true
        
        let (onlineStartedStream, onlineStartedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (onlineFinishedStream, onlineFinishedContinuation) = AsyncStream.makeStream(of: Void.self)
        let onlineReleased = PresenceGate()
        clientProxy.configurePresenceSendImmediatelyClosure = { presence, _ in
            if presence == .online {
                onlineStartedContinuation.yield()
                // AGENT-PLATFORM (1.0.4): the account's lane lets a PUT on its way finish (the next flow's online
                // waits for it); what the released service had only queued is dropped.
                await onlineReleased.wait()
                onlineFinishedContinuation.yield()
            }
            
            return .success(())
        }
        
        let onlineStartedDeferred = deferFulfillment(onlineStartedStream) { _ in true }
        var service: PresenceService? = makeService(initialApplicationState: .active)
        #expect(service != nil)
        try await onlineStartedDeferred.fulfill()
        
        // Queue an unavailable send behind the in-flight online one.
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        
        let onlineFinishedDeferred = deferFulfillment(onlineFinishedStream) { _ in true }
        service = nil
        onlineReleased.open()
        try await onlineFinishedDeferred.fulfill()
        let unavailable = deferFailure(sendsSubject, timeout: .milliseconds(300)) { $0.presence == .unavailable }
        try await unavailable.fulfill()
        
        let applied = clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence)
        #expect(applied == [.online], "Expected deinit to cancel the queued unavailable send, got \(applied)")
    }
    
    // MARK: - Leaving the account (AGENT-PLATFORM, 1.0.4)
    
    @Test("Leaving the account reports away after the slow send on its way, never before it")
    func leavingReportsAwayAfterASlowSend() async throws {
        userSettings.account.sharePresence = true
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        puts.hold(call: 0)
        let lane = PresenceLane(clientProxy: clientProxy)
        let service = makeService(initialApplicationState: .active, presenceLane: lane)
        try await puts.waitForCalls(1)
        
        service.stopReportingAway()
        puts.release()
        await lane.waitForQueuedSends()
        
        #expect(puts.presences == [.online, .unavailable])
    }
    
    @Test("With sharing off, leaving the account reports offline, never unavailable")
    func leavingWhileNotSharingReportsOffline() async throws {
        userSettings.account.sharePresence = true
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        let lane = PresenceLane(clientProxy: clientProxy)
        let service = makeService(initialApplicationState: .active, presenceLane: lane)
        try await puts.waitForCalls(1)
        await lane.waitForQueuedSends()
        
        // Turned off on the way out: the away it leaves is offline.
        userSettings.account.sharePresence = false
        service.stopReportingAway()
        await lane.waitForQueuedSends()
        
        #expect(puts.presences == [.online, .offline])
    }
    
    @Test("Leaving the account sends nothing when away is already the last state")
    func leavingWhenAlreadyAwaySendsNothing() async throws {
        userSettings.account.sharePresence = true
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        let lane = PresenceLane(clientProxy: clientProxy)
        let service = makeService(initialApplicationState: .background, presenceLane: lane)
        try await puts.waitForCalls(1)
        await lane.waitForQueuedSends()
        
        service.stopReportingAway()
        await lane.waitForQueuedSends()
        
        #expect(puts.presences == [.unavailable])
    }
    
    @Test("After leaving the account the service sends nothing again")
    func nothingAfterLeaving() async throws {
        userSettings.account.sharePresence = true
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        let lane = PresenceLane(clientProxy: clientProxy)
        let service = makeService(initialApplicationState: .active, presenceLane: lane)
        try await puts.waitForCalls(1)
        await lane.waitForQueuedSends()
        service.stopReportingAway()
        await lane.waitForQueuedSends()
        
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        userSettings.account.sharePresence = false
        service.stopReportingAway()
        // A send would be queued from a task the service starts; give it the time to.
        try await Task.sleep(for: .milliseconds(100))
        await lane.waitForQueuedSends()
        
        #expect(puts.presences == [.online, .unavailable])
    }
    
    // AGENT-PLATFORM (1.0.4, review round 2): the SDK retries a 429 itself; nothing of the app's holds the next state.
    @Test("A refused online followed by the background sends unavailable at once, with no stale retry before it")
    func aRefusedOnlineIsFollowedByTheNextState() async throws {
        userSettings.account.sharePresence = true
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        puts.rateLimit(call: 0, retryAfterMs: 5000)
        let lane = PresenceLane(clientProxy: clientProxy)
        let service = makeService(initialApplicationState: .active, presenceLane: lane)
        try await puts.waitForCalls(1)
        await lane.waitForQueuedSends()
        
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try await puts.waitForCalls(2)
        
        #expect(puts.presences == [.online, .unavailable])
        _ = service
    }
}
