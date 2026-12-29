//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

nonisolated extension String {
    /// The separator between the items of a short inline list («4 chats · 2 tools»): « · », or «، » in Arabic-script
    /// languages, where a «·» beside a digit reads as a zero.
    static var listSeparator: String {
        // The one string Android shares, first added for a call's length; its key keeps that name.
        UntranslatedL10n.commonCallLengthSeparator
    }
}
