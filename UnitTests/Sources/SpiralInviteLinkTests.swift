//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: Brief 0073 / ADR-0008 — invite links. The token
// grammar mirrors `identity-login/src/services/invites-core.ts`.
//

import Foundation
@testable import Spiral
import Testing

struct SpiralInviteLinkTests {
    @Test
    func buildsBothURLForms() throws {
        let link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        #expect(link.webURL.absoluteString == "https://spiral.md/join/Qz8Hf72Kd91")
        #expect(link.schemeURL.absoluteString == "spiral://join/Qz8Hf72Kd91")
    }
    
    @Test
    func parsesUniversalAndSchemeLinks() throws {
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://spiral.md/join/Qz8Hf72Kd91")))?.token == "Qz8Hf72Kd91")
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://SPIRAL.md/join/TESTFLIGHT")))?.token == "TESTFLIGHT")
        #expect(SpiralInviteLink.parse(try #require(URL(string: "spiral://join/Qz8Hf72Kd91")))?.token == "Qz8Hf72Kd91")
        #expect(SpiralInviteLink.parse(try #require(URL(string: "spiral:///join/Qz8Hf72Kd91")))?.token == "Qz8Hf72Kd91")
    }
    
    @Test
    func refusesEverythingThatIsNotAnInvitation() throws {
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://spiral.md/@alice"))) == nil)
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://spiral.md/join"))) == nil)
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://spiral.md/join/a/b"))) == nil)
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://evil.example/join/Qz8Hf72Kd91"))) == nil)
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://spiral.md/join/abc"))) == nil, "too short")
        #expect(SpiralInviteLink.parse(try #require(URL(string: "https://spiral.md/join/has%20space"))) == nil)
    }
    
    @Test
    func parsesWhateverWasPasted() {
        #expect(SpiralInviteLink.parse(pastedText: " https://spiral.md/join/Qz8Hf72Kd91 ")?.token == "Qz8Hf72Kd91")
        #expect(SpiralInviteLink.parse(pastedText: "spiral.md/join/Qz8Hf72Kd91")?.token == "Qz8Hf72Kd91")
        #expect(SpiralInviteLink.parse(pastedText: "spiral://join/TESTFLIGHT")?.token == "TESTFLIGHT")
        #expect(SpiralInviteLink.parse(pastedText: "Qz8Hf72Kd91")?.token == "Qz8Hf72Kd91")
        #expect(SpiralInviteLink.parse(pastedText: "") == nil)
        #expect(SpiralInviteLink.parse(pastedText: "hello world") == nil)
        #expect(SpiralInviteLink.parse(pastedText: "https://spiral.md/@alice") == nil)
    }
    
    @Test
    func routesThroughTheAppRouteParser() throws {
        let parser = AppRouteURLParser(appSettings: AppSettings.volatile())
        let route = parser.route(from: try #require(URL(string: "https://spiral.md/join/Qz8Hf72Kd91")))
        #expect(route == .inviteLink(try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))))
        #expect(route?.isAuthenticationRoute == true)
        
        // Profile links still resolve to the profile, not an invitation.
        #expect(parser.route(from: try #require(URL(string: "https://spiral.md/@alice"))) == .userProfile(userID: "@alice:spiral.md"))
    }
    
    @Test("A prod invitation adds a line with Apple's default App Clip link")
    func shareMessageWithTheClip() throws {
        let link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        #expect(link.shareMessage(in: .production) == """
        Join me on Spiral — https://spiral.md/join/Qz8Hf72Kd91
        On iPhone: https://appclip.apple.com/id?p=com.veruslogistics.messenger.Clip&invite=Qz8Hf72Kd91
        """)
    }
    
    @Test("A Staging or dev-stack invitation has no App Clip line: the App Store's Clip is prod's")
    func shareMessageWithoutTheClip() throws {
        let link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        #expect(link.shareMessage(in: .staging) == "Join me on Spiral — \(link.webURL.absoluteString)")
        #expect(link.shareMessage(in: .localDev) == "Join me on Spiral — \(link.webURL.absoluteString)")
    }
    
    @Test("A prod app takes Apple's default App Clip link as the invitation it carries")
    func routesTheDefaultAppClipLink() throws {
        let parser = AppRouteURLParser(appSettings: AppSettings.volatile(), environment: .production)
        let invite = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        let route = try parser.route(from: #require(URL(string: "https://appclip.apple.com/id?p=com.veruslogistics.messenger.Clip&invite=Qz8Hf72Kd91")))
        #expect(route == .inviteLink(invite))
        #expect(route?.isAuthenticationRoute == true)
        #expect(SpiralInviteLink.parse(pastedText: "https://appclip.apple.com/id?p=com.veruslogistics.messenger.Clip&invite=Qz8Hf72Kd91",
                                       environment: .production) == invite)
        
        // Another app's Clip, or our Clip's link without an invitation, is no invitation.
        #expect(try parser.route(from: #require(URL(string: "https://appclip.apple.com/id?p=com.example.Clip&invite=Qz8Hf72Kd91"))) == nil)
        #expect(try parser.route(from: #require(URL(string: "https://appclip.apple.com/id?p=com.veruslogistics.messenger.Clip"))) == nil)
    }
    
    @Test("A Staging or dev-stack app routes Apple's default App Clip link nowhere: it opens prod's Clip")
    func aNonProdAppDoesNotRouteTheDefaultAppClipLink() throws {
        let url = try #require(URL(string: "https://appclip.apple.com/id?p=com.veruslogistics.messenger.Clip&invite=Qz8Hf72Kd91"))
        for environment in [SpiralEnvironment.staging, .localDev] {
            #expect(AppRouteURLParser(appSettings: AppSettings.volatile(), environment: environment).route(from: url) == nil, "\(environment)")
            #expect(SpiralInviteLink.parse(pastedText: url.absoluteString, environment: environment) == nil, "\(environment)")
        }
    }
    
    @Test("A whole pasted invitation is no code, with the App Clip line or without it, as the bare link is")
    func aPastedShareMessageIsNoCode() throws {
        let link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        #expect(SpiralInviteLink.parse(pastedText: link.shareMessage(in: .staging), environment: .production) == nil)
        #expect(SpiralInviteLink.parse(pastedText: link.shareMessage(in: .production), environment: .production) == nil)
    }
    
    @Test
    func authorizationURLCarriesTheInvitation() throws {
        // The SDK's `OAuthAuthorizationData` cannot be constructed in tests;
        // the query-appending logic is exercised through URLComponents the
        // same way the proxy does it.
        var components = try #require(URLComponents(string: "https://spiral.md/auth/authorize?client_id=c&state=s"))
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: SpiralInviteLink.authorizationQueryParameter, value: "Qz8Hf72Kd91")]
        #expect(components.url?.absoluteString == "https://spiral.md/auth/authorize?client_id=c&state=s&spiral_invite=Qz8Hf72Kd91")
    }
    
    @Test
    func pendingInviteRoundTripsThroughAppSettings() {
        let appSettings = AppSettings.volatile()
        #expect(appSettings.pendingInvite == nil)
        appSettings.pendingInvite = PendingInvite(token: "Qz8Hf72Kd91", inviterDisplayName: "Alice", inviterUserID: "@alice:spiral.md")
        #expect(appSettings.pendingInvite?.inviterDisplayName == "Alice")
        #expect(appSettings.pendingInvite?.link?.webURL.absoluteString == "https://spiral.md/join/Qz8Hf72Kd91")
        appSettings.pendingInvite = nil
        #expect(appSettings.pendingInvite == nil)
    }
    
    @Test
    func myInviteCountsSeats() throws {
        let link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        #expect(MyInvite(link: link, maxUses: 10, used: 3, expiresAt: nil).seatsLeft == 7)
        #expect(MyInvite(link: link, maxUses: 10, used: 10, expiresAt: nil).isExhausted)
        #expect(MyInvite(link: link, maxUses: 10, used: 12, expiresAt: nil).seatsLeft == 0, "never negative")
    }
}
