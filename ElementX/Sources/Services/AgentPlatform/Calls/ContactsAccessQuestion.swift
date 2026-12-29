//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): Spiral tapped on a contact's card without access to the contacts.
//

import SwiftUI

/// Says that there is no access, with the way to Settings, in the words of Calls → Contacts. Over whatever the app shows: the
/// tap comes from outside it.
enum ContactsAccessQuestion {
    private static var shown: SpiralQuestionAlert?
    
    /// Whether the person wants Settings. A second tap on a card while it is up asks nothing more.
    static func ask(over window: @escaping () -> UIWindow?) async -> Bool {
        guard shown == nil else { return false }
        let alert = SpiralQuestionAlert(window: window)
        shown = alert
        defer { shown = nil }
        // The tap may be what started the app, before its window is there to ask in.
        for _ in 0..<100 where window()?.rootViewController == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await alert.ask(title: UntranslatedL10n.screenContactsDeniedTitle,
                               message: UntranslatedL10n.screenContactsDeniedMessage,
                               confirm: UntranslatedL10n.screenNativeCallCameraDeniedSettings,
                               style: .default)
    }
}
