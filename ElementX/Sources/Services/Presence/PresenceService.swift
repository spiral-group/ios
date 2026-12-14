//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import UIKit

final class PresenceService {
    /// AGENT-PLATFORM (1.0.4): the account's, held by its session, so this flow's sends and the next flow's are in order.
    private let presenceLane: PresenceLane
    private let userSettings: UserSettings
    private let notificationCenter: NotificationCenter
    
    private var isForegroundActive: Bool
    private var lastSentPresence: ClientProxyPresence?
    private var pendingPresence: ClientProxyPresence?
    private var sendTask: Task<Void, Never>?
    /// AGENT-PLATFORM (1.0.3): set when the session ends; a stopped service sends nothing again.
    private var isStopped = false
    
    private var cancellables = Set<AnyCancellable>()
    
    init(presenceLane: PresenceLane, // AGENT-PLATFORM (1.0.4): in place of the client proxy.
         userSettings: UserSettings,
         notificationCenter: NotificationCenter = .default,
         initialApplicationState: UIApplication.State = UIApplication.shared.applicationState) {
        self.presenceLane = presenceLane
        self.userSettings = userSettings
        self.notificationCenter = notificationCenter
        isForegroundActive = initialApplicationState != .background // AGENT-PLATFORM: inactive is on screen (e.g. Face ID at launch)
        
        observeApplicationState()
        observeSharePresence()
        reportCurrentState()
    }
    
    isolated deinit {
        sendTask?.cancel()
        cancellables.forEach { $0.cancel() }
    }

    /// AGENT-PLATFORM (1.0.3): ends the service with its session. The flow
    /// that owns it can outlive the session (the soft-logout screen keeps it;
    /// leaked screens may too), and every foreground would otherwise send a
    /// presence PUT with the ended session's token.
    func stop() {
        isStopped = true
        pendingPresence = nil
        sendTask?.cancel()
        sendTask = nil
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account): ends the service of an account that stays signed in while another one is
    /// shown. It reports what the background would (away, or offline when not sharing), after any send on its way, so
    /// that the account's own sync, still running, stops saying online; then it sends nothing again. The account's lane
    /// drops the away if the account is shown again, or signs out, before it goes out.
    func stopReportingAway() {
        guard !isStopped else { return }
        isForegroundActive = false
        let away = desiredPresence
        stop()
        presenceLane.sendAway(away)
    }
    
    private var desiredPresence: ClientProxyPresence {
        switch (isForegroundActive, userSettings.account.sharePresence) {
        case (true, true):
            .online
        case (true, false):
            .offline
        case (false, _): // AGENT-PLATFORM (1.0.4, multi-account): one away state, `awayPresence`
            Self.awayPresence(sharePresence: userSettings.account.sharePresence)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account): what an account not on screen reports: away, or offline when not sharing.
    /// The background's, a switched-away account's and an account's restored behind the shown one.
    static func awayPresence(sharePresence: Bool) -> ClientProxyPresence {
        sharePresence ? .unavailable : .offline
    }
    
    private func observeApplicationState() {
        // AGENT-PLATFORM: away on entering the background, not on resigning active — a Notification Centre pull
        // resigned and re-activated, two presence PUTs Synapse rate-limits (docs/project/DECISIONS.md, 2026-11-18).
        notificationCenter.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                self?.apply(applicationState: .background)
            }
            .store(in: &cancellables)
        
        notificationCenter.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.apply(applicationState: .active)
            }
            .store(in: &cancellables)
    }
    
    private func observeSharePresence() {
        userSettings.account.sharePresencePublisher
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.reportCurrentState()
            }
            .store(in: &cancellables)
    }
    
    private func apply(applicationState: UIApplication.State) {
        isForegroundActive = applicationState == .active
        reportCurrentState()
    }
    
    private func reportCurrentState() {
        guard !isStopped else { return } // AGENT-PLATFORM (1.0.3)
        let presence = desiredPresence
        guard sendTask != nil || presence != lastSentPresence,
              pendingPresence != presence else {
            return
        }
        
        pendingPresence = presence
        startSendTaskIfNeeded()
    }
    
    private func startSendTaskIfNeeded() {
        guard sendTask == nil else {
            return
        }
        
        sendTask = Task { [weak self, presenceLane] in
            while !Task.isCancelled {
                guard let presence = self?.nextPendingPresence() else {
                    break
                }
                
                await presenceLane.send(presence) // AGENT-PLATFORM (1.0.4): in order with the account's other flows.
                
                guard !Task.isCancelled else {
                    break
                }
                
                self?.finishSending(presence)
            }
            
            self?.finishSendTask()
        }
    }
    
    private func nextPendingPresence() -> ClientProxyPresence? {
        guard let pendingPresence else {
            return nil
        }
        
        self.pendingPresence = nil
        return pendingPresence
    }
    
    private func finishSending(_ presence: ClientProxyPresence) {
        lastSentPresence = presence
        
        if pendingPresence == presence {
            pendingPresence = nil
        }
    }
    
    private func finishSendTask() {
        sendTask = nil
        
        if pendingPresence != nil {
            startSendTaskIfNeeded()
        }
    }
}
