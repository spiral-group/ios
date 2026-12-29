//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, operator 2026-12-23): a call started while the person is in another one ends that one, so it asks
// first, wherever it starts: `UserSessionFlowCoordinator` has two ways in, by the room's ID and by its proxy, and both go
// through here. A ring the person answers doesn't: CallKit has already held or ended the other call.
//

import Combine
import Observation
import UIKit
import UserNotifications

/// The question stands only while the person is in exactly the calls it was asked about. One that ended or one answered takes
/// it away and nothing starts, so nobody is asked about a call that is over, or rung an hour later. A swap changes none.
final class CallStartQuestion {
    private let liveCallRoomIDs: () -> Set<String>
    private let callKitChanges: AnyPublisher<Void, Never>
    private let ask: (_ title: String, _ message: String, _ confirm: String) async -> Bool
    private let takeAway: () -> Void
    /// Whether a question can be seen; read when a start arrives.
    var isOnScreen: () -> Bool = { true }
    /// Says that a call wasn't started, where no question can be seen.
    var sayNotStarted: (_ roomID: String, _ name: String) -> Void = { _, _ in }
    /// Says why a call couldn't be placed, with its button and «Close»; whether the button was tapped.
    var asksAgain: (RefusedCallNotice) async -> Bool = { _ in false }
    
    /// - Parameters:
    ///   - liveCallRoomIDs: The rooms of the calls the person is in, one held or still opening included.
    ///   - callKitChanges: When to read them again, beside what Observation tells of them.
    ///   - ask: Shows the question; false for anything but a yes.
    ///   - takeAway: Removes the one shown, answered with no.
    init(liveCallRoomIDs: @escaping () -> Set<String>,
         callKitChanges: AnyPublisher<Void, Never>,
         ask: @escaping (_ title: String, _ message: String, _ confirm: String) async -> Bool,
         takeAway: @escaping () -> Void) {
        self.liveCallRoomIDs = liveCallRoomIDs
        self.callKitChanges = callKitChanges
        self.ask = ask
        self.takeAway = takeAway
    }
    
    convenience init(window: @escaping () -> UIWindow?, liveCallRoomIDs: @escaping () -> Set<String>, callKitChanges: AnyPublisher<Void, Never>) {
        let alert = SpiralQuestionAlert(window: window)
        self.init(liveCallRoomIDs: liveCallRoomIDs,
                  callKitChanges: callKitChanges,
                  ask: { await alert.ask(title: $0, message: $1, confirm: $2) },
                  takeAway: { alert.withdraw() })
        asksAgain = {
            await alert.ask(title: UntranslatedL10n.screenNativeCallErrorTitle, message: $0.message, confirm: $0.action, style: .default, cancel: L10n.actionClose)
        }
    }
    
    /// Starts the call at once when it ends no other: the person is in none, or in this room's, which they return to (or
    /// swap to, held). Otherwise once they agree, still in the same calls.
    func start(in roomID: String, name: String, _ startCall: @escaping () -> Void) {
        guard asksBeforeCalling(in: roomID) else {
            startCall()
            return
        }
        // Siri or CarPlay in another call (operator 2026-12-23, «Не дзвонити й сповістити»): a question nobody sees would wait in
        // the app and ring the person whenever it is answered.
        guard isOnScreen() else {
            MXLog.info("A call in \(roomID) would end another one with the app off the screen; not starting it")
            sayNotStarted(roomID, name)
            return
        }
        let liveCalls = liveCallRoomIDs()
        Task {
            guard liveCallRoomIDs() == liveCalls else { return }
            let watch = CallsWatch(liveCallRoomIDs: liveCallRoomIDs, callKitChanges: callKitChanges, onChange: takeAway)
            let isAgreed = await ask(UntranslatedL10n.screenCallsEndCurrentTitle,
                                     UntranslatedL10n.screenCallsEndCurrentMessage(name),
                                     UntranslatedL10n.screenCallsEndCurrentAction)
            watch.stop()
            // A yes may come in the moment before the question goes.
            guard isAgreed, liveCallRoomIDs() == liveCalls else { return }
            startCall()
        }
    }
    
    func asksBeforeCalling(in roomID: String) -> Bool {
        let liveCalls = liveCallRoomIDs()
        return !liveCalls.isEmpty && !liveCalls.contains(roomID)
    }
    
    /// The account's screens go: nothing is asked of the next one's.
    func withdraw() {
        takeAway()
    }
}

/// «Call not started», for a start that would have ended another call where its question can't be seen.
enum CallNotStartedNotification {
    /// Posted as a missed call is: with the chat and the account, so that a tap opens the chat, and starts nothing, reading the
    /// chat takes it away and a sign-out too; in its category, so where iOS hides previews it hides whom the text names.
    static func post(roomID: String, name: String, userID: String, notificationCenter: UserNotificationCenterProtocol = UNUserNotificationCenter.current()) {
        let content = UNMutableNotificationContent()
        content.title = UntranslatedL10n.notificationCallNotStartedTitle
        content.body = UntranslatedL10n.notificationCallNotStartedMessage(name)
        content.sound = .default
        content.threadIdentifier = roomID
        content.categoryIdentifier = NotificationConstants.Category.message
        content.userInfo = [NotificationConstants.UserInfoKey.roomIdentifier: roomID,
                            NotificationConstants.UserInfoKey.receiverIdentifier: userID]
        // One for each chat: asked twice, it is said once more, not kept twice.
        let request = UNNotificationRequest(identifier: "call-not-started|\(userID)|\(roomID)", content: content, trigger: nil)
        Task {
            do {
                try await notificationCenter.add(request)
            } catch {
                MXLog.error("Failed posting that a call wasn't started: \(error)")
            }
        }
    }
}

/// Tells once when the person's calls aren't what they were. A change is read a turn after it is told: it is told before it
/// lands, and a call that only changes places (a swap, its screen coming up) does so within one turn.
private final class CallsWatch {
    private let liveCallRoomIDs: () -> Set<String>
    private let liveCalls: Set<String>
    private var onChange: (() -> Void)?
    private var cancellable: AnyCancellable?
    
    init(liveCallRoomIDs: @escaping () -> Set<String>, callKitChanges: AnyPublisher<Void, Never>, onChange: @escaping () -> Void) {
        self.liveCallRoomIDs = liveCallRoomIDs
        self.onChange = onChange
        liveCalls = liveCallRoomIDs()
        cancellable = callKitChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.compare() }
        observe()
    }
    
    func stop() {
        onChange = nil
        cancellable = nil
    }
    
    private func observe() {
        guard onChange != nil else { return }
        withObservationTracking {
            _ = liveCallRoomIDs()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.compare()
                self?.observe()
            }
        }
    }
    
    private func compare() {
        guard let onChange, liveCallRoomIDs() != liveCalls else { return }
        stop()
        onChange()
    }
}
