//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a sign-out the server couldn't be told of leaves the device signed in there. The person hears
// it and chooses, before anything on the phone is stopped or deleted (`UserSessionManagerProtocol.signOut`).

import SwiftUI

protocol SignOutQuestionProtocol: AnyObject {
    /// Whether to sign out although the server can't be reached. `false` too when nothing could be shown, or when it went
    /// without an answer. `isOnlyDeviceUnknown` when the app was opened with no server, so nobody could warn that the
    /// encrypted chats may go with this device.
    func leavesAnyway(_ account: UserProfile?, namesAccount: Bool, isOnlyDeviceUnknown: Bool) async -> Bool
    /// Takes the question away: the account goes some other way.
    func withdraw()
}

/// An alert over whatever the app shows: a sign-out is asked for on a sheet, from an alert and inside the onboarding's cover.
final class SignOutQuestion: SignOutQuestionProtocol {
    private let alert: SpiralQuestionAlert
    
    init(window: @escaping () -> UIWindow?) {
        alert = SpiralQuestionAlert(window: window)
    }
    
    func leavesAnyway(_ account: UserProfile?, namesAccount: Bool, isOnlyDeviceUnknown: Bool) async -> Bool {
        let message = UntranslatedL10n.screenSignoutServerUnreachableContentSpiral
            + (isOnlyDeviceUnknown ? "\n\n" + UntranslatedL10n.screenSignoutServerUnreachableOnlyDeviceSpiral : "")
        return await alert.ask(title: UntranslatedL10n.screenSignoutServerUnreachableTitleSpiral,
                               message: account?.signOutAlertMessage(message, namesAccount: namesAccount) ?? message,
                               confirm: UntranslatedL10n.screenSignoutServerUnreachableSubmitSpiral)
    }
    
    func withdraw() {
        alert.withdraw()
    }
}
