//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): an invitation link that can't be used says so on the start screen.
//

@testable import Spiral
import Testing

@MainActor
struct DeadInvitationTests {
    private let appSettings = AppSettings.volatile()
    private let resolver = InviteLinkResolverMock()
    private let link: SpiralInviteLink
    private let otherLink: SpiralInviteLink
    
    init() throws {
        link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        otherLink = try #require(SpiralInviteLink(token: "OtherToken1"))
    }
    
    // MARK: - Opened signed out: by a cold start, with the app open, or handed over by the App Clip
    
    @Test(arguments: [(InviteLinkState.expired, DeadInvitation.Reason.expired), (.exhausted, .usedUp), (.invalid, .unknown)])
    func anInvitationThatCantBeUsedIsSaidAndRidesOnNothing(state: InviteLinkState, reason: DeadInvitation.Reason) async {
        await open(link, answer: .success(state))
        #expect(appSettings.deadInvitation == DeadInvitation(token: link.token, reason: reason))
        #expect(appSettings.pendingInvite == nil)
    }
    
    /// Offline, a server error or an answer of a newer server: the invitation may be good.
    @Test(arguments: [InviteLinkResolverError.network, .malformedResponse])
    func noAnswerIsNeverADeadInvitation(error: InviteLinkResolverError) async {
        await open(link, answer: .failure(error))
        #expect(appSettings.deadInvitation == nil)
        #expect(appSettings.pendingInvite?.token == link.token)
    }
    
    @Test
    func nothingIsSaidBeforeTheAnswerOrOfAGoodOne() async {
        PendingInviteRefresh.remember(link, appSettings: appSettings)
        #expect(appSettings.deadInvitation == nil)
        #expect(appSettings.pendingInvite?.token == link.token)
        
        await open(link, answer: .success(.valid(inviter: nil)))
        #expect(appSettings.deadInvitation == nil)
        #expect(appSettings.pendingInvite?.token == link.token)
    }
    
    // MARK: - A second link, and the same one again
    
    @Test
    func anotherLinkTakesTheWordsAway() async {
        await open(link, answer: .success(.expired))
        PendingInviteRefresh.remember(otherLink, appSettings: appSettings)
        #expect(appSettings.deadInvitation == nil)
        #expect(appSettings.pendingInvite?.token == otherLink.token)
    }
    
    @Test
    func aLateAnswerOfTheFirstLinkSaysNothingOfTheSecond() async {
        PendingInviteRefresh.remember(otherLink, appSettings: appSettings)
        resolver.resolveReturnValue = .success(.invalid)
        await PendingInviteRefresh.refresh(link, resolver: resolver, appSettings: appSettings)
        #expect(appSettings.deadInvitation == nil)
        #expect(appSettings.pendingInvite?.token == otherLink.token)
    }
    
    /// The words stay while the server is asked again, so the screen doesn't turn back to «You were invited» and forth.
    @Test
    func theSameLinkAgainKeepsTheWordsUntilTheServerSaysOtherwise() async {
        await open(link, answer: .success(.exhausted))
        PendingInviteRefresh.remember(link, appSettings: appSettings)
        #expect(appSettings.deadInvitation?.reason == .usedUp)
        #expect(appSettings.pendingInvite == nil, "its token rides on no sign-up")
        
        await open(link, answer: .failure(.network))
        #expect(appSettings.deadInvitation?.reason == .usedUp, "the last answer there was")
        #expect(appSettings.pendingInvite == nil)
        
        await open(link, answer: .success(.valid(inviter: InviteInviter(displayName: "Alice", avatarURL: nil, mxid: "@alice:spiral.md"))))
        #expect(appSettings.deadInvitation == nil)
        #expect(appSettings.pendingInvite?.inviterDisplayName == "Alice")
    }
    
    // MARK: - The words
    
    /// The sign-in page's, letter for letter: the operator approved them there.
    @Test
    func theWordsAreTheSignInPages() {
        #expect(DeadInvitation(token: "a", reason: .expired).message == "This invitation is no longer valid. Ask for a new one.")
        #expect(DeadInvitation(token: "a", reason: .usedUp).message == "Everyone this invite allowed has already joined. Ask another person in Spiral for an invite.")
        #expect(DeadInvitation(token: "a", reason: .unknown).message == "There is no such invitation.")
    }
    
    // MARK: - Helpers
    
    private func open(_ link: SpiralInviteLink, answer: Result<InviteLinkState, InviteLinkResolverError>) async {
        PendingInviteRefresh.remember(link, appSettings: appSettings)
        resolver.resolveReturnValue = answer
        await PendingInviteRefresh.refresh(link, resolver: resolver, appSettings: appSettings)
    }
}
