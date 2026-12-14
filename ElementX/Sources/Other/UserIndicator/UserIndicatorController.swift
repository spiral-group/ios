//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

class UserIndicatorController: ObservableObject, UserIndicatorControllerProtocol {
    private var timerCancellable: AnyCancellable?
    private var displayTimes = [String: Date]()
    private var delayedIndicators = Set<String>()
    /// AGENT-PLATFORM (1.0.4): the non-persistent indicator the running timer retracts.
    private var timedIndicator: UserIndicator?
    
    var nonPersistentDisplayDuration = 2.5
    var minimumDisplayDuration = 0.5
    
    @Published private(set) var activeIndicator: UserIndicator?
    private(set) var indicatorQueue = [UserIndicator]() {
        didSet {
            activeIndicator = indicatorQueue.last
            
            if let activeIndicator, !activeIndicator.persistent {
                timerCancellable?.cancel()
                timedIndicator = activeIndicator
                timerCancellable = Task { [weak self, nonPersistentDisplayDuration] in
                    try await Task.sleep(for: .seconds(nonPersistentDisplayDuration))
                    self?.retractIndicatorWithId(activeIndicator.id)
                }.asCancellable()
            } else if let timedIndicator, timedIndicator.waitsWhileCovered, timedIndicator.id != activeIndicator?.id,
                      indicatorQueue.contains(where: { $0.id == timedIndicator.id }) {
                // AGENT-PLATFORM (1.0.4): covered by a persistent indicator, its time stops; it starts again in full
                // when the cover goes, as for a toast covered by another toast.
                timerCancellable?.cancel()
            }
        }
    }
    
    var window: UIWindow? {
        didSet {
            // AGENT-PLATFORM (Brief 0083, decision 344): this window owns the status bar's look, so its ink over the call bar.
            let hostingController = OverlayHostingController(rootView: UserIndicatorPresenter(userIndicatorController: self).statusBarHidden(ProcessInfo.isRunningUITests))
            hostingController.view.backgroundColor = .clear
            window?.rootViewController = hostingController
        }
    }
    
    func submitIndicator(_ indicator: UserIndicator, delay: Duration?) {
        if let index = indicatorQueue.firstIndex(where: { $0.id == indicator.id }) {
            indicatorQueue[index] = indicator
            displayTimes[indicator.id] = .now
            announceIfNeeded(indicator)
        } else if let delay {
            delayedIndicators.insert(indicator.id)
            
            Task {
                try? await Task.sleep(for: .seconds(delay.seconds))
                
                guard delayedIndicators.contains(indicator.id) else {
                    return
                }
                
                enqueue(indicator: indicator)
            }
        } else {
            enqueue(indicator: indicator)
        }
    }
    
    func retractAllIndicators() {
        for indicator in indicatorQueue {
            retractIndicatorWithId(indicator.id)
        }
    }
    
    func retractIndicatorWithId(_ id: String) {
        delayedIndicators.remove(id)
        
        guard let displayTime = displayTimes[id], abs(displayTime.timeIntervalSinceNow) <= minimumDisplayDuration else {
            indicatorQueue.removeAll { $0.id == id }
            return
        }
        
        Task {
            try? await Task.sleep(for: .seconds(minimumDisplayDuration))
            indicatorQueue.removeAll { $0.id == id }
            displayTimes[id] = nil
        }
    }
    
    // MARK: - Private
    
    private func enqueue(indicator: UserIndicator) {
        retractIndicatorWithId(indicator.id)
        indicatorQueue.append(indicator)
        displayTimes[indicator.id] = .now
        announceIfNeeded(indicator)
    }
    
    private func announceIfNeeded(_ indicator: UserIndicator) {
        guard case .toast = indicator.type else {
            return
        }
        
        var announcement = AttributedString(indicator.title)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
    }
}
