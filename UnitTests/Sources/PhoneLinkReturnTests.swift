//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100 § 1): what the way back from the page that confirms a phone number says.
//

import Foundation
@testable import Spiral
import Testing

struct PhoneLinkReturnTests {
    private nonisolated static let code = "Zk3abcdefghijklmnopqrstuvwxyz0123456789-_AB"
    private static let nonce = "Q2abcdefghijklmnopqrstuvwxyz0123456789-_ABC"
    
    @Test
    func aConfirmedNumberHasItsCodeAndWhoseItIs() throws {
        let code = try #require(PhoneLinkCode(Self.code))
        #expect(try phoneReturn("https://spiral.md/phone/linked#code=\(Self.code)&nonce=\(Self.nonce)") == .confirmed(code, nonce: Self.nonce))
        #expect(try phoneReturn("https://spiral.md/phone/linked#nonce=a%2Bb&later=1&code=\(Self.code)") == .confirmed(code, nonce: "a+b"))
        #expect(try phoneReturn("HTTPS://Spiral.md/phone/linked#code=\(Self.code)") == .confirmed(code, nonce: nil), "sent all the same")
    }
    
    /// The server counts a try before it looks: a forged link must not cost the person one.
    @Test(arguments: ["result=cancelled&nonce=Q2", "code=&nonce=Q2", "code=short&nonce=Q2", "code=\(code)A&nonce=Q2", "code=\(code.dropLast())&nonce=Q2",
                      "code=\(code.dropLast())%2B&nonce=Q2", "code=\(code.dropLast())é&nonce=Q2", "result=later&nonce=Q2", "CODE=\(code)&nonce=Q2"])
    func whatHoldsNoCodeFinishesNothing(fragment: String) throws {
        #expect(try phoneReturn("https://spiral.md/phone/linked#\(fragment)") == .nothing(nonce: "Q2"))
    }
    
    @Test
    func withoutAFragmentThereIsNothing() throws {
        #expect(try phoneReturn("https://spiral.md/phone/linked") == .nothing(nonce: nil))
        #expect(try phoneReturn("https://spiral.md/phone/linked?code=\(Self.code)&nonce=Q2") == .nothing(nonce: nil), "a query reaches the server")
    }
    
    @Test(arguments: ["spiral://phone/linked", "spiral:///phone/linked", "http://spiral.md/phone/linked", "https://staging.spiral.md/phone/linked",
                      "https://id.spiral.md/phone/linked", "https://spiral.md.evil.test/phone/linked", "https://spiral.md/phone/linked/", "https://spiral.md/phone/link",
                      "https://spiral.md/phone%2Flinked"])
    func anotherAddressIsNoWayBack(address: String) throws {
        #expect(try phoneReturn("\(address)#code=\(Self.code)&nonce=\(Self.nonce)") == nil)
    }
    
    /// A route is logged and kept, and this link holds a code.
    @Test
    func theLinkIsNoRoute() throws {
        let link = try #require(URL(string: "https://\(SpiralEnvironment.current.serverName)/phone/linked#code=\(Self.code)&nonce=\(Self.nonce)"))
        #expect(AppRouteURLParser(appSettings: .volatile()).route(from: link) == nil)
        #expect(PhoneLinkReturn(link) != nil)
    }
    
    @Test
    func neitherTheCodeNorTheNonceIsInADescription() throws {
        let code = try #require(PhoneLinkCode(Self.code))
        let phoneReturn = PhoneLinkReturn.confirmed(code, nonce: Self.nonce)
        var dumped = ""
        dump(code, to: &dumped)
        dump([phoneReturn], to: &dumped)
        for text in ["\(code)", String(reflecting: code), "\(phoneReturn)", String(reflecting: phoneReturn), "\([phoneReturn])", dumped] {
            #expect(!text.contains(Self.code) && !text.contains("Zk3"), "\(text)")
            #expect(!text.contains(Self.nonce) || text == dumped, "\(text)")
        }
    }
    
    private func phoneReturn(_ link: String) throws -> PhoneLinkReturn? {
        try PhoneLinkReturn(#require(URL(string: link)), host: "spiral.md")
    }
}
