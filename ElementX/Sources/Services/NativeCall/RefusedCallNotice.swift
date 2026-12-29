//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, D9; operator 2026-12-21, «Всетаки так а не тихо»): a call that couldn't be placed says why on its
// screen, which waits for the person. Started from Recents, Siri or CarPlay, or left at once, nobody sees that screen: then a
// notification says the same, as on Android, and its tap opens the way on. It never calls by itself.
//

import Combine
import UIKit
import UserNotifications

/// A refused call's end, whole: the call screen's alert, and the notification that outlives the app's process.
nonisolated struct RefusedCallNotice: Hashable {
    /// The refusals that wait for the person.
    enum Reason: String {
        /// One of the person's own devices isn't confirmed.
        case ownDevice
        /// A device of the other person's isn't.
        case device
        /// The other person's confirmed identity was reset.
        case identity
        /// The call's keys couldn't be shared.
        case keys
    }
    
    let roomID: String
    let isVoiceCall: Bool
    let reason: Reason
    /// Whom the refusal names, where it is another person.
    let name: String
    
    var message: String {
        switch reason {
        case .ownDevice: UntranslatedL10n.screenNativeCallRingRefusedOwnDevice
        case .device: UntranslatedL10n.screenNativeCallRingRefusedDevice(name)
        case .identity: UntranslatedL10n.screenNativeCallRingRefusedIdentity(name)
        case .keys: UntranslatedL10n.screenNativeCallRingRefusedKeys
        }
    }
    
    /// The button beside «Close»; nil where there is nothing more to do.
    var action: String? {
        switch reason {
        case .ownDevice: UntranslatedL10n.screenSettingsDevicesTitle
        case .device: UntranslatedL10n.screenNativeCallRingRefusedCallAnyway
        case .identity: UntranslatedL10n.screenNativeCallRingRefusedWithdrawAndCall
        case .keys: nil
        }
    }
}

nonisolated extension RefusedCallNotice: CustomStringConvertible {
    /// A route is logged: no name.
    var description: String {
        "RefusedCallNotice(\(reason.rawValue), \(roomID))"
    }
}

// MARK: - In a notification

nonisolated extension RefusedCallNotice {
    /// Not the keys of a message's notification: a chat that is read takes its notifications away by `room_id`, and this one
    /// isn't read there.
    private enum Key {
        static let roomID = "spiral_refused_call_room_id"
        static let isVoiceCall = "spiral_refused_call_is_voice"
        static let reason = "spiral_refused_call_reason"
        static let name = "spiral_refused_call_name"
    }
    
    var userInfo: [String: Any] {
        [Key.roomID: roomID, Key.isVoiceCall: isVoiceCall, Key.reason: reason.rawValue, Key.name: name]
    }
    
    /// Nil for any other notification.
    init?(userInfo: [AnyHashable: Any]) {
        guard let roomID = userInfo[Key.roomID] as? String,
              let isVoiceCall = userInfo[Key.isVoiceCall] as? Bool,
              let reason = (userInfo[Key.reason] as? String).flatMap(Reason.init),
              let name = userInfo[Key.name] as? String else { return nil }
        self.init(roomID: roomID, isVoiceCall: isVoiceCall, reason: reason, name: name)
    }
}

/// Posts a refused call's notice while nobody can see its alert, and takes it away once somebody does. One for each chat and
/// account, posted by whichever call was refused there last.
final class RefusedCallNotification {
    private let userID: String
    private let roomID: String
    private let notificationCenter: UserNotificationCenterProtocol
    private let appState: () -> UIApplication.State
    /// An alert that hasn't been in front of the person yet.
    private var unseen: RefusedCallNotice?
    private var cancellables = Set<AnyCancellable>()
    
    /// - Parameter userID: The account the call is placed from. Its sign-out takes the notice away, by `receiver_id`.
    init(userID: String,
         roomID: String,
         notificationCenter: UserNotificationCenterProtocol = UNUserNotificationCenter.current(),
         applicationEvents: NotificationCenter = .default,
         appState: @escaping () -> UIApplication.State) {
        self.userID = userID
        self.roomID = roomID
        self.notificationCenter = notificationCenter
        self.appState = appState
        applicationEvents.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.wasSeen() }
            .store(in: &cancellables)
        applicationEvents.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.postIfUnseen() }
            .store(in: &cancellables)
    }
    
    private var identifier: String {
        "refused-call|\(userID)|\(roomID)" // `|` is in no Matrix ID.
    }
    
    /// The call screen's alert came up. In front the person reads it there; on the way out (`inactive`) it depends on where
    /// the app goes.
    func alertCameUp(_ notice: RefusedCallNotice) {
        unseen = appState() == .active ? nil : notice
        if appState() == .background { postIfUnseen() }
    }
    
    /// A new call in the chat, or an answer: an earlier one's end is over.
    func clear() {
        unseen = nil
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
    
    private func wasSeen() {
        if unseen != nil { clear() }
    }
    
    private func postIfUnseen() {
        guard let unseen else { return }
        let content = UNMutableNotificationContent()
        content.title = UntranslatedL10n.screenNativeCallErrorTitle
        content.body = unseen.message
        content.sound = .default
        content.threadIdentifier = roomID
        content.userInfo = unseen.userInfo.merging([NotificationConstants.UserInfoKey.receiverIdentifier: userID]) { $1 }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        Task { [notificationCenter] in
            do {
                try await notificationCenter.add(request)
            } catch {
                MXLog.error("Failed posting the refused call's notice: \(error)")
            }
        }
    }
}
