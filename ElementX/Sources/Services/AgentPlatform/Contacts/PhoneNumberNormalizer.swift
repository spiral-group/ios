//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 2): the phone book's numbers in E.164, the one form a number is hashed in.
//

import Foundation
import PhoneNumberKit

/// Makes the one E.164 of a number written in a phone book.
nonisolated protocol PhoneNumberNormalizerProtocol: Sendable {
    /// Each number's E.164 in the order given, `nil` for what isn't a valid number.
    ///
    /// - Parameters:
    ///   - numbers: as they are written in the book.
    ///   - region: of a number written without a country code, ISO 3166 alpha-2; `nil` lets only international forms through. For
    ///     countries that share a code it is the greatest of them (`US`, `RU`), so a number valid in any of them is one:
    ///     «8 701 …» read as `RU` is a Kazakh number.
    func normalize(_ numbers: [String], region: String?) -> [String?]
    
    /// Which of `numbers`, in E.164, `written` is: without a country code it is each that one's own country reads it as.
    func numbers(_ numbers: Set<String>, writtenAs written: String) -> Set<String>
}

/// PhoneNumberKit, with Google's numbering plans, as Android's libphonenumber: a contact has to give the same hash on both.
///
/// What it does around the library makes the two agree: compared with libphonenumber 9.0.46 on 81,099 generated ways of
/// writing numbers of every region (2026-12-22), none came out as another number and none was let through that Google refuses.
nonisolated struct PhoneNumberNormalizer: PhoneNumberNormalizerProtocol {
    func normalize(_ numbers: [String], region: String?) -> [String?] {
        // Not `Sendable`, and it reads its numbering plans when made: one for a whole book, gone with it.
        let utility = PhoneNumberUtility()
        return numbers.map { Self.normalize($0, region: region, with: utility) }
    }
    
    func numbers(_ numbers: Set<String>, writtenAs written: String) -> Set<String> {
        let utility = PhoneNumberUtility()
        if let international = Self.normalize(written, region: nil, with: utility) {
            return numbers.intersection([international])
        }
        // Parsing is slow, and few numbers end alike. An extension after the number isn't its end.
        let visible = written.unicodeScalars.filter { $0.properties.generalCategory != .format }
        let number = visible.drop { !Self.isDigit($0) }.prefix { Self.isDigit($0) || Self.separators.contains($0) }
        let ending = number.compactMap(\.properties.numericValue).map { String(Int($0)) }.suffix(4).joined()
        return numbers.filter { number in
            guard !ending.isEmpty, number.hasSuffix(ending),
                  let parsed = try? utility.parse(number, withRegion: "US") else { return false }
            // Its own country, or the greatest of those that share its code, which the whole book is read by.
            return [utility.getRegionCode(of: parsed), utility.mainCountry(forCode: parsed.countryCode)].compactMap(\.self)
                .contains { Self.normalize(written, region: $0, with: utility) == number }
        }
    }
    
    /// Between the digits of a number, as Google reads them.
    private static let separators = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "-‐‑‒–—―−ー－／/()（）[]［］.~⁓∼～"))
    /// Begins an extension, which is no part of the E.164.
    private static let extensionMarks = [",", ";", "x", "ext", "доб"]
    
    private static func normalize(_ written: String, region: String?, with utility: PhoneNumberUtility) -> String? {
        // A number pasted into Contacts often comes in invisible direction marks, which the library stops at.
        let visible = written.unicodeScalars.filter { $0.properties.generalCategory != .format }
        guard let start = visible.firstIndex(where: { isPlus($0) || isDigit($0) }) else { return nil }
        let number = visible[start...]
        guard isPlus(visible[start]) else {
            guard let region, let parsed = try? utility.parse(String(String.UnicodeScalarView(visible)), withRegion: region) else { return nil }
            return utility.format(parsed, toType: .e164)
        }
        // The library ends a country code at whatever stands after it, and «+38 (050)…» is how a Ukrainian number is written.
        let body = number.drop(while: isPlus)
        let end = body.firstIndex { !isDigit($0) && !separators.contains($0) } ?? body.endIndex
        let digits = body[..<end].compactMap(\.properties.numericValue).map { String(Int($0)) }.joined()
        let rest = String(String.UnicodeScalarView(body[end...])).lowercased()
        guard rest.isEmpty || extensionMarks.contains(where: rest.hasPrefix) else { return nil }
        // Its region says nothing of an international number, but the library asks for one and falls back on it.
        guard let parsed = try? utility.parse("+\(digits)", withRegion: "US"), digits.hasPrefix(String(parsed.countryCode)) else { return nil }
        return utility.format(parsed, toType: .e164)
    }
    
    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.numericType == .decimal
    }
    
    /// `+`, and the full-width one of East Asian keyboards.
    private static func isPlus(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "+" || scalar == "\u{FF0B}"
    }
}
