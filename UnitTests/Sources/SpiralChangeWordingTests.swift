//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.30): the «Change» seed's wording
// (`screen_room_interactive_post_seed`, `RoomFlowCoordinator.seedBody`) is the
// seed's `body`, and Rust bounds what any translation of it may take,
// `spiral_post_change_wording_max_bytes()` (the W9 vectors'
// `limits.max_change_wording_bytes`, the constant in `send_budget.rs` that the
// vectors' `format.seed_check` text describes), so the
// shell's seed budget for a template holds in every language.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@Suite
struct SpiralChangeWordingTests {
    @Test
    func everyTranslationOfTheChangeWordingFitsRustsBound() {
        let limit = Int(spiralPostChangeWordingMaxBytes())
        let wordings = Self.changeWordings()
        // en-US carries none and falls back to en, which is measured; every other language must be read, so none is
        // skipped unmeasured.
        let expected = Set(Bundle.app.localizations).subtracting(["en-US", "Base"])
        #expect(Set(wordings.keys) == expected, "unmeasured: \(expected.subtracting(wordings.keys).sorted())")
        for (language, wording) in wordings {
            // The template's title fills the one placeholder and counts separately.
            #expect(wording.ranges(of: Self.placeholder).count == 1, "\(language): \(wording)")
            let bytes = Self.escapedBytes(wording.replacing(Self.placeholder, with: ""))
            #expect(bytes <= limit, "\(language) takes \(bytes) bytes, past \(limit): \(wording)")
        }
    }

    // MARK: - Helpers

    private static let placeholder = /%(\d+\$)?@/

    /// The wording as each language of the app's bundle has it, before its title is filled in.
    private static func changeWordings() -> [String: String] {
        let key = "screen_room_interactive_post_seed"
        var wordings: [String: String] = [:]
        for language in Bundle.app.localizations {
            guard let bundle = Bundle.lprojBundle(for: language) else { continue }
            let wording = bundle.localizedString(forKey: key, value: nil, table: "Untranslated")
            if wording != key {
                wordings[language] = wording
            }
        }
        return wordings
    }

    /// The bytes a JSON string encoding writes for `text`, as `format.seed_check` counts them: `"`, `\` and `/` as two,
    /// control characters escaped, everything else as its UTF-8.
    private static func escapedBytes(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            switch scalar {
            case "\"", "\\", "/", "\u{08}", "\u{0C}", "\n", "\r", "\t":
                count + 2
            case _ where scalar.value < 0x20:
                count + 6
            default:
                count + String(scalar).utf8.count
            }
        }
    }
}
