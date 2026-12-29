//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

/// The help lines an assistant names to somebody in a crisis, made tappable so that nobody has to copy a number by hand
/// (the operator, 2026-12-29). Every other number in a message stays plain text.
///
/// The numbers are the server's (`src/domain/crisis.rs`), and Android follows the same rule. «988» is the line only beside the
/// directory's address or the Ukrainian line, which every such text names: «The flat costs 988 a month.» isn't one.
nonisolated enum CrisisHelpLines {
    /// Where the numbers stand in `text`, each with the address that calls it; none in an ordinary message.
    static func calls(in text: String) -> [(range: NSRange, address: String)] {
        let whole = NSRange(text.startIndex..., in: text)
        let ukraine = ukraine.matches(in: text, range: whole).map { (range: $0.range, address: "tel:0800210160") }
        guard !ukraine.isEmpty || text.localizedCaseInsensitiveContains("findahelpline.com") else { return [] }
        
        return ukraine + unitedStates.matches(in: text, range: whole).map { ($0.range, "tel:988") }
    }
    
    // A number that is part of a longer number, a price or a word isn't the line.
    private static let nothingBefore = "(?<![\\p{L}\\d+])(?<!\\d[-.,/])"
    private static let nothingAfter = "(?![\\p{L}\\d]|[-.,/]\\d)"
    /// What stands between a number's groups: spaces and hyphens, the kinds that don't break a line included.
    private static let gap = "[ \\u00A0\\u202F\\u2011-]"
    /// «050 988 12 34» is somebody's number; «24/7 988» is the line after its hours.
    private static let noGroupBefore = "(?<!(?<!/)\\d\(gap))"
    
    // swiftlint:disable force_try
    /// A model may group the digits its own way.
    private static let ukraine = try! NSRegularExpression(pattern: nothingBefore + "0800210160".map(String.init).joined(separator: gap + "?") + nothingAfter)
    private static let unitedStates = try! NSRegularExpression(pattern: nothingBefore + noGroupBefore + "988" + nothingAfter)
    // swiftlint:enable force_try
}
