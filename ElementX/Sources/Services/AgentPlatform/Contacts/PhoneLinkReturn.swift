//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 1): the way back from the page that confirms a phone number.
//

import Foundation

/// The one-time code that puts a confirmed number on the account that asked for its page. It never leaves for a log, a file or
/// a description.
nonisolated struct PhoneLinkCode: Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String
    
    /// `nil` for anything but 43 characters of base64url: the server counts a try before it looks at the code, so forged links
    /// could use up the account's ten and lock the real one out.
    init?(_ value: String) {
        guard value.utf8.count == 43,
              value.utf8.allSatisfy({ UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 || UInt8(ascii: "A")...UInt8(ascii: "Z") ~= $0
                      || UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }) else { return nil }
        self.value = value
    }
    
    var description: String {
        "PhoneLinkCode(…)"
    }
    
    var debugDescription: String {
        description
    }
    
    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// What `https://<public host>/phone/linked#…` says. The answer is in the fragment, which stays between the browser and the app.
nonisolated enum PhoneLinkReturn: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The number is confirmed and on no account yet: whoever sends `code` from the account that asked puts it there. `nonce`
    /// says which account that is, and proves nothing.
    case confirmed(PhoneLinkCode, nonce: String?)
    /// The person left the page, or it says what only a newer app knows: there is nothing to finish.
    case nothing(nonce: String?)
    
    static let path = "/phone/linked"
    
    /// `nil` for any other link. Never for `spiral://`, which any app may claim.
    init?(_ url: URL, host: String = SpiralEnvironment.current.serverName) {
        guard url.scheme?.lowercased() == "https", url.host()?.lowercased() == host, url.path(percentEncoded: true) == Self.path else { return nil }
        let nonce = Self.value(of: "nonce", in: url)
        if let code = Self.value(of: "code", in: url).flatMap(PhoneLinkCode.init) {
            self = .confirmed(code, nonce: nonce)
        } else {
            self = .nothing(nonce: nonce)
        }
    }
    
    var description: String {
        switch self {
        case .confirmed: "confirmed"
        case .nothing: "nothing"
        }
    }
    
    var debugDescription: String {
        description
    }
    
    /// Split before it is decoded, as a query is.
    private static func value(of name: String, in url: URL) -> String? {
        let pairs = url.fragment(percentEncoded: true)?.split(separator: "&").map { $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false) }
        guard let pair = pairs?.first(where: { $0.count == 2 && $0[0] == name }) else { return nil }
        return pair[1].removingPercentEncoding.flatMap { $0.isEmpty ? nil : $0 }
    }
}
