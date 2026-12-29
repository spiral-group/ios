//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
@testable import Spiral
import Testing
import UIKit
import UserNotifications

// AGENT-PLATFORM (1.0.5, D9): a call that couldn't be placed is said in a notification exactly when nobody could see it said
// on its screen.
@Suite(.timeLimit(.minutes(1)))
final class RefusedCallNotificationTests {
    private let center = UserNotificationCenterMock()
    private let events = NotificationCenter()
    private var appState = UIApplication.State.background
    private let notice = RefusedCallNotice(roomID: "!room:example.org", isVoiceCall: true, reason: .device, name: "Olena")
    
    @Test("Refused in the background: the approved words, whose tap leads back to them and calls nobody")
    func inTheBackground() async throws {
        let notification = makeNotification()
        notification.alertCameUp(notice)
        await settle()
        
        let request = try #require(center.addReceivedRequest)
        #expect(center.addCallsCount == 1)
        #expect(request.content.title == UntranslatedL10n.screenNativeCallErrorTitle)
        #expect(request.content.body == UntranslatedL10n.screenNativeCallRingRefusedDevice("Olena"))
        let tap = try #require(request.content.agentPlatformTap)
        #expect(tap.route == .refusedCall(notice))
        #expect(tap.userID == "@alice:example.org", "and its sign-out takes it away by the same")
        #expect(request.content.roomID == nil, "reading the chat doesn't take it away")
        #expect(!"\(tap.route)".contains("Olena"), "a route is logged")
    }
    
    @Test("In front of the person the alert says it alone, also once they leave")
    func inFront() async {
        appState = .active
        let notification = makeNotification()
        notification.alertCameUp(notice)
        events.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await settle()
        #expect(!center.addCalled)
    }
    
    @Test("Between the two it depends on where the app goes", arguments: [true, false])
    func onTheWay(toTheBackground: Bool) async {
        appState = .inactive
        let notification = makeNotification()
        notification.alertCameUp(notice)
        await settle()
        #expect(!center.addCalled)
        
        events.post(name: toTheBackground ? UIApplication.didEnterBackgroundNotification : UIApplication.didBecomeActiveNotification, object: nil)
        events.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await settle()
        #expect(center.addCalled == toTheBackground)
    }
    
    @Test("It goes once the alert is in front of the person, and with a new call in the chat")
    func itGoes() async throws {
        let notification = makeNotification()
        notification.alertCameUp(notice)
        await settle()
        let identifier = try #require(center.addReceivedRequest).identifier
        #expect(!center.removeDeliveredNotificationsWithIdentifiersCalled)
        
        events.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect(center.removeDeliveredNotificationsWithIdentifiersReceivedIdentifiers == [identifier])
        
        makeNotification().clear() // Another run of the app, whose call is to the same chat.
        #expect(center.removeDeliveredNotificationsWithIdentifiersReceivedInvocations == [[identifier], [identifier]])
    }
    
    @Test("Every reason survives the notification; one that isn't ours is nobody's")
    func theNoticeIsWhole() {
        for reason in [RefusedCallNotice.Reason.ownDevice, .device, .identity, .keys] {
            let notice = RefusedCallNotice(roomID: "!room:example.org", isVoiceCall: false, reason: reason, name: "Olena")
            #expect(RefusedCallNotice(userInfo: notice.userInfo) == notice)
            #expect((notice.action == nil) == (reason == .keys))
        }
        #expect(RefusedCallNotice(userInfo: ["room_id": "!room:example.org", "receiver_id": "@alice:example.org"]) == nil)
    }
    
    private func makeNotification() -> RefusedCallNotification {
        RefusedCallNotification(userID: "@alice:example.org", roomID: notice.roomID, notificationCenter: center, applicationEvents: events) { [unowned self] in appState }
    }
    
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(30))
    }
}
