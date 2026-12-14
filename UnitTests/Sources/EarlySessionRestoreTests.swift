//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
@testable import Spiral
import Testing
import UIKit

@MainActor
struct EarlySessionRestoreTests {
    private let foregroundEntries = PassthroughSubject<Notification, Never>()
    
    private func makeRestore(hasAccounts: @escaping () -> Bool = { true },
                             isProtectedDataAvailable: @escaping () -> Bool = { true },
                             start: @escaping () -> Void) -> EarlySessionRestore {
        EarlySessionRestore(foregroundEntries: foregroundEntries,
                            hasAccounts: hasAccounts,
                            isProtectedDataAvailable: isProtectedDataAvailable,
                            start: { _ in start() })
    }
    
    private func postForegroundEntry() {
        foregroundEntries.send(Notification(name: UIScene.willEnterForegroundNotification))
    }
    
    @Test
    func firstForegroundEntryStartsTheRestoreOnce() {
        var starts = 0
        let restore = makeRestore { starts += 1 }
        
        postForegroundEntry()
        #expect(starts == 1)
        
        postForegroundEntry()
        #expect(starts == 1, "a second foreground entry started the restore again")
        withExtendedLifetime(restore) { }
    }
    
    @Test
    func unreadableDataLeavesTheRestoreToStart() {
        var starts = 0
        var isProtectedDataAvailable = false
        let restore = makeRestore(isProtectedDataAvailable: { isProtectedDataAvailable }) { starts += 1 }
        
        postForegroundEntry()
        #expect(starts == 0)
        
        isProtectedDataAvailable = true
        postForegroundEntry()
        #expect(starts == 0, "a later foreground entry started the restore after start() took it over")
        withExtendedLifetime(restore) { }
    }
    
    @Test
    func noAccountStartsNothingAndIsSpent() {
        var starts = 0
        var hasAccounts = false
        let restore = makeRestore(hasAccounts: { hasAccounts }) { starts += 1 }
        
        postForegroundEntry()
        #expect(starts == 0)
        
        hasAccounts = true
        postForegroundEntry()
        #expect(starts == 0, "a later foreground entry started the restore")
        withExtendedLifetime(restore) { }
    }
    
    @Test
    func noForegroundEntryStartsNothing() {
        var starts = 0
        let restore = makeRestore { starts += 1 }
        #expect(starts == 0, "the restore started without a scene entering the foreground")
        withExtendedLifetime(restore) { }
    }
}
