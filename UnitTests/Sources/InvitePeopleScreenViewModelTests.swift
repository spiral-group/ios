//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Brief 0073 / ADR-0008 — the invite screen.
//

@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct InvitePeopleScreenViewModelTests {
    private let service = AgentPlatformServiceMock()
    private let clientProxy = ClientProxyMock(.init(userID: "@emmm:spiral.md"))
    
    private func makeViewModel() -> InvitePeopleScreenViewModel {
        if service.fetchInvitedByReturnValue == nil, service.fetchInvitedByClosure == nil {
            service.fetchInvitedByReturnValue = .success(nil)
        }
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        userSession.agentPlatformService = service
        return InvitePeopleScreenViewModel(userSession: userSession, userIndicatorController: UserIndicatorControllerMock())
    }
    
    private func invite(used: Int, of maxUses: Int = 10) -> MyInvite {
        MyInvite(link: SpiralInviteLink(token: "Qz8Hf72Kd91")!, maxUses: maxUses, used: used, expiresAt: nil)
    }
    
    @Test
    func loadsTheLinkAndWhoJoined() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 3))
        service.fetchMyInviteJoinedReturnValue = .success([.init(userID: "@alice:spiral.md", joinedAt: .now),
                                                           .init(userID: "@bob:spiral.md", joinedAt: .now)])
        clientProxy.profileForClosure = { userID in
            userID == "@alice:spiral.md" ? .success(UserProfile(userID: userID, displayName: "Alice")) : .failure(.sdkError(ClientProxyMockError.generic))
        }
        
        let viewModel = makeViewModel()
        // The MXIDs show at once; the names follow when the profiles land.
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.joined)) { $0.count == 2 && $0[0].displayName != nil }
        try await deferred.fulfill()
        
        #expect(viewModel.context.viewState.invite?.seatsLeft == 7)
        #expect(viewModel.context.viewState.shareText?.contains("https://spiral.md/join/Qz8Hf72Kd91") == true)
        // The build's own text, App Clip line or not (`SpiralInviteLinkTests` pins both).
        #expect(viewModel.context.viewState.shareText == invite(used: 3).link.shareMessage(in: .current))
        #expect(viewModel.context.viewState.joined[0].displayName == "Alice")
        // A profile lookup that fails still lists the person by MXID.
        #expect(viewModel.context.viewState.joined[1].id == "@bob:spiral.md")
        #expect(viewModel.context.viewState.joined[1].displayName == nil)
    }
    
    /// 1.0.3 (operator: «щоб бачили і другу сторону»): whose link the caller came with shows, named.
    @Test
    func whoInvitedTheCallerShowsWithTheirName() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 0))
        service.fetchMyInviteJoinedReturnValue = .success([])
        service.fetchInvitedByReturnValue = .success(InvitedBy(inviterUserID: "@maria:spiral.md", isWelcomeOwed: false))
        clientProxy.profileForClosure = { userID in .success(UserProfile(userID: userID, displayName: "Maria")) }

        let viewModel = makeViewModel()
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.invitedBy)) { $0?.displayName == "Maria" }
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.invitedBy?.id == "@maria:spiral.md")
    }

    @Test
    func nobodyShowsWithoutAnInviter() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 0))
        service.fetchMyInviteJoinedReturnValue = .success([])
        service.fetchInvitedByReturnValue = .success(nil)

        let viewModel = makeViewModel()
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.invitedBy == nil)
    }

    /// Copy link puts exactly the shown link on the pasteboard (the E2E walk checked it through the invitation sheet,
    /// gone in 1.0.3).
    @Test
    func copyLinkPutsTheShownLinkOnThePasteboard() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 0))
        service.fetchMyInviteJoinedReturnValue = .success([])
        let viewModel = makeViewModel()
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.invite)) { $0 != nil }
        try await deferred.fulfill()

        viewModel.context.send(viewAction: .copyLink)

        #expect(UIPasteboard.general.url == URL(string: "https://spiral.md/join/Qz8Hf72Kd91"))
    }

        /// Brief 0083, question 359: the page has its shape before the link arrives.
    @Test
    func theLinksPlaceStandsWhileItLoads() async throws {
        let read = HeldRead<MyInvite>(answer: .success(invite(used: 0)))
        service.fetchMyInviteClosure = { await read.answer() }
        service.fetchMyInviteJoinedReturnValue = .success([])
        
        let viewModel = makeViewModel()
        #expect(viewModel.context.viewState.isLoadingInvite)
        
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.invite)) { $0 != nil }
        read.release()
        try await loaded.fulfill()
        #expect(!viewModel.context.viewState.isLoadingInvite)
    }
    
    /// A failed read is never a page still loading: the alert says so.
    @Test
    func aFailedLinkReadStopsLoading() async throws {
        service.fetchMyInviteReturnValue = .failure(.serverError(status: 500))
        
        let viewModel = makeViewModel()
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }
        try await failed.fulfill()
        
        #expect(!viewModel.context.viewState.isLoadingInvite)
        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .loadFailed)
    }
    
    /// Brief 0083, question 359: the link counts who came through it, so their rows stand in that number.
    @Test
    func whoJoinedTakesItsCountFromTheLink() async throws {
        let read = HeldRead<[InviteJoinedEntry]>(answer: .success([.init(userID: "@alice:spiral.md", joinedAt: .now)]))
        service.fetchMyInviteReturnValue = .success(invite(used: 3))
        service.fetchMyInviteJoinedClosure = { await read.answer() }
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0)) }
        
        let viewModel = makeViewModel()
        let linked = deferFulfillment(viewModel.context.observe(\.viewState.invite)) { $0 != nil }
        try await linked.fulfill()
        #expect(viewModel.context.viewState.joinedPlaceholderCount == 3)
        
        let joined = deferFulfillment(viewModel.context.observe(\.viewState.joined)) { !$0.isEmpty }
        read.release()
        try await joined.fulfill()
        #expect(viewModel.context.viewState.joinedPlaceholderCount == 0)
    }
    
    @Test
    func exhaustedLinkIsShownAsSuch() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 10))
        service.fetchMyInviteJoinedReturnValue = .success([])
        
        let viewModel = makeViewModel()
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.invite)) { $0 != nil }
        try await loaded.fulfill()
        
        #expect(viewModel.context.viewState.invite?.isExhausted == true)
        #expect(viewModel.context.viewState.invite?.seatsLeft == 0)
        // Still shareable text — the link exists; the footer says it is used up.
        #expect(viewModel.context.viewState.shareText != nil)
    }
    
    @Test
    func tappingSomeoneWhoJoinedOpensThem() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 1))
        service.fetchMyInviteJoinedReturnValue = .success([.init(userID: "@alice:spiral.md", joinedAt: .now)])
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0)) }
        
        let viewModel = makeViewModel()
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.joined)) { $0.count == 1 }
        try await loaded.fulfill()
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .openUser(userID: "@alice:spiral.md") }
        viewModel.context.send(viewAction: .openUser(viewModel.context.viewState.joined[0]))
        try await deferred.fulfill()
    }

    // MARK: - The chain's seats (1.0.3, concept C)
    
    /// Who came, then the seats the link counts but the list doesn't name, then the free seats — the first of them the
    /// way to invite. Ten in all, one per seat.
    @Test
    func seatsReadJoinedThenTakenThenFree() {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        state.isLoading = false
        state.invite = invite(used: 3)
        state.joined = [UserProfile(userID: "@alice:spiral.md"), UserProfile(userID: "@bob:spiral.md")]
        
        #expect(state.seats == [.joined(UserProfile(userID: "@alice:spiral.md")), .joined(UserProfile(userID: "@bob:spiral.md")),
                                .taken(0), .invite] + (1..<7).map { .free($0) })
    }
    
    @Test
    func aFullLinkHasNoWayToInvite() {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        state.isLoading = false
        state.invite = invite(used: 10)
        state.joined = (0..<10).map { UserProfile(userID: "@p\($0):spiral.md") }
        
        #expect(state.seats.count == 10)
        #expect(!state.seats.contains(.invite))
    }
    
    /// While who came is still being read, the people the link counts wait in their seats — never shown as signing up.
    @Test
    func countedPeopleWaitWhileTheirReadIsOut() {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        state.isLoading = true
        state.invite = invite(used: 2)
        
        #expect(state.seats == [.loading(0), .loading(1), .invite] + (1..<8).map { .free($0) })
    }
    
    /// Before the link arrives its ten seats stand, waiting; a failed read leaves none.
    @Test
    func theSeatsStandWhileTheLinkLoads() {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        #expect(state.seats == (0..<10).map { .loading($0) })
        state.isLoading = false
        #expect(state.seats.isEmpty)
    }
    
    /// The caller's own name and avatar come with the page: the middle of the chain.
    @Test
    func theCallersProfileLoads() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 0))
        service.fetchMyInviteJoinedReturnValue = .success([])
        clientProxy.profileForClosure = { userID in .success(UserProfile(userID: userID, displayName: "Emmm")) }
        
        let viewModel = makeViewModel()
        #expect(viewModel.context.viewState.ownProfile.id == "@emmm:spiral.md")
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.ownProfile)) { $0.displayName == "Emmm" }
        try await loaded.fulfill()
    }

    /// A deleted account keeps its seat counted but nameless (review): it reads «Taken», never «signing up»
    /// for good. So does every counted seat when the list of who came failed to load.
    @Test
    func uncountedSeatsAreJustTaken() {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        state.isLoading = false
        state.invite = invite(used: 3)
        #expect(state.seats.prefix(4) == [.taken(0), .taken(1), .taken(2), .invite])
    }
    
    /// While the names are still being looked up, the people already listed and the rest of the count hold their
    /// seats: no free seat turns into a taken one when the read ends.
    @Test
    func takenSeatsDontFlipWhileNamesLoad() {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        state.invite = invite(used: 3)
        state.joined = [UserProfile(userID: "@alice:spiral.md")]
        let whileLoading = state.seats
        state.isLoading = false
        #expect(whileLoading == state.seats)
    }
    
    /// A failed link read still shows who invited the caller; the page keeps a way to try again.
    @Test
    func theInviterStaysWhenTheLinkFails() async throws {
        service.fetchMyInviteReturnValue = .failure(.serverError(status: 500))
        service.fetchInvitedByReturnValue = .success(InvitedBy(inviterUserID: "@maria:spiral.md", isWelcomeOwed: false))
        clientProxy.profileForClosure = { userID in .success(UserProfile(userID: userID, displayName: "Maria")) }
        
        let viewModel = makeViewModel()
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.isLoading)) { !$0 }
        try await failed.fulfill()
        
        #expect(viewModel.context.viewState.invitedBy?.displayName == "Maria")
        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .loadFailed)
        #expect(viewModel.context.viewState.seats.isEmpty)
    }

    /// Retry keeps the inviter's name on screen while their profile is read again (no jump to the MXID).
    @Test
    func retryKeepsTheInvitersName() async throws {
        service.fetchMyInviteReturnValue = .failure(.serverError(status: 500))
        service.fetchInvitedByReturnValue = .success(InvitedBy(inviterUserID: "@maria:spiral.md", isWelcomeOwed: false))
        clientProxy.profileForClosure = { userID in .success(UserProfile(userID: userID, displayName: "Maria")) }
        let viewModel = makeViewModel()
        let named = deferFulfillment(viewModel.context.observe(\.viewState.invitedBy)) { $0?.displayName == "Maria" }
        try await named.fulfill()
        
        let bare = deferFailure(viewModel.context.observe(\.viewState.invitedBy), timeout: .seconds(1)) { $0?.displayName == nil }
        viewModel.context.send(viewAction: .retry)
        try await bare.fulfill()
    }
    
    /// A limit put back on a link that had none: more came than it has seats (1.0.5).
    @Test(arguments: [true, false], [0, 12, 23])
    func moreCameThanTheLinkHasSeats(isLoading: Bool, joined: Int) {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        state.isLoading = isLoading
        state.invite = invite(used: 23)
        state.joined = (0..<joined).map { UserProfile(userID: "@p\($0):spiral.md") }
        
        let expected: [InviteSeat] = if joined > 0 {
            state.joined.map { .joined($0) }
        } else {
            (0..<10).map { isLoading ? .loading($0) : .taken($0) }
        }
        #expect(state.seats == expected)
        #expect(state.invite?.isExhausted == true)
        #expect(state.invitedText == "Invited 23 of 23", "the server's release before still says ten")
    }
    
    /// Everybody the list names is drawn, nameless places only up to ten, and the free ones are counted from the link (1.0.5).
    @Test(arguments: [
        (used: 128, maxUses: 128, named: 50, taken: 0, free: 0),
        (used: 23, maxUses: 23, named: 23, taken: 0, free: 0),
        (used: 23, maxUses: 23, named: 0, taken: 10, free: 0),
        (used: 12, maxUses: 12, named: 8, taken: 2, free: 0),
        (used: 4, maxUses: 10, named: 4, taken: 0, free: 6),
        (used: 4, maxUses: 10, named: 3, taken: 1, free: 6),
        (used: 10, maxUses: 10, named: 10, taken: 0, free: 0),
        (used: 0, maxUses: 10, named: 0, taken: 0, free: 10)
    ])
    func seatsOfALink(used: Int, maxUses: Int, named: Int, taken: Int, free: Int) {
        var state = InvitePeopleScreenViewState(ownProfile: UserProfile(userID: "@emmm:spiral.md"))
        state.isLoading = false
        state.invite = invite(used: used, of: maxUses)
        state.joined = (0..<named).map { UserProfile(userID: "@p\($0):spiral.md") }
        
        var expected = state.joined.map { InviteSeat.joined($0) } + (0..<taken).map { .taken($0) }
        if free > 0 { expected += [.invite] + (1..<free).map { .free($0) } }
        #expect(state.seats == expected)
        #expect(state.invitedText == "Invited \(used) of \(maxUses)")
        #expect(!state.hasEveryoneRow)
    }
    
    // MARK: - A link without a limit (1.0.5)
    
    /// Its seats say nothing: here they would be full.
    private var unlimitedInvite: MyInvite {
        MyInvite(link: SpiralInviteLink(token: "Qz8Hf72Kd91")!, maxUses: 10, used: 10, expiresAt: nil, isUnlimited: true)
    }
    
    private func joined(_ count: Int, total: Int? = nil, next: String? = nil) -> InviteJoinedPage {
        .init(joined: (0..<count).map { .init(userID: "@p\($0):spiral.md", joinedAt: .now) }, total: total ?? count, nextCursor: next)
    }
    
    @Test("An unlimited link shows the way to invite, then the nine newest, and only the list's total", arguments: [1, 9, 50])
    func unlimitedLink(count: Int) async throws {
        service.fetchMyInviteReturnValue = .success(unlimitedInvite)
        service.fetchInviteJoinedPageAfterReturnValue = .success(joined(count, total: count == 50 ? 128 : count, next: count == 50 ? "1" : nil))
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0, displayName: "Name")) }
        
        let viewModel = makeViewModel()
        let faces = min(count, 9)
        let named = deferFulfillment(viewModel.context.observe(\.viewState.everyone)) { $0?.people.count { $0.name != nil } == faces }
        try await named.fulfill()
        try await Task.sleep(for: .milliseconds(50))
        
        let state = viewModel.context.viewState
        #expect(state.seats.map(\.id) == ["invite"] + (0..<faces).map { "joined:@p\($0):spiral.md" })
        #expect(state.invitedText == UntranslatedL10n.screenInvitePeopleInvitedTotal(count == 50 ? 128 : count))
        #expect(state.invite?.isExhausted == false)
        #expect(!service.fetchMyInviteJoinedCalled)
        #expect(service.fetchInviteJoinedPageAfterCallsCount == 1, "the next page is for the page of everyone")
        // Theirs and the caller's own: nobody is asked for who isn't shown.
        #expect(clientProxy.profileForCallsCount == faces + 1)
    }
    
    @Test
    func theTotalInWords() {
        #expect(UntranslatedL10n.screenInvitePeopleInvitedTotal(1) == "Invited 1 person")
        #expect(UntranslatedL10n.screenInvitePeopleInvitedTotal(128) == "Invited 128 people")
    }
    
    @Test
    func nobodyCameByAnUnlimitedLink() async throws {
        service.fetchMyInviteReturnValue = .success(unlimitedInvite)
        service.fetchInviteJoinedPageAfterReturnValue = .success(joined(0))
        
        let viewModel = makeViewModel()
        let read = deferFulfillment(viewModel.context.observe(\.viewState.everyone)) { $0?.isRead == true }
        try await read.fulfill()
        
        #expect(viewModel.context.viewState.seats == [.invite])
        #expect(viewModel.context.viewState.invitedText == "Nobody invited yet")
        #expect(!viewModel.context.viewState.hasEveryoneRow)
    }
    
    /// A name the homeserver won't give is asked for once, not with every name and page that comes.
    @Test
    func aFaceWithoutANameIsNotAskedForOnEveryState() async throws {
        service.fetchMyInviteReturnValue = .success(unlimitedInvite)
        service.fetchInviteJoinedPageAfterClosure = { [joined = joined(12, total: 13, next: "1"), last = joined(13)] in .success($0 == nil ? joined : last) }
        clientProxy.profileForClosure = { userID in
            userID == "@p0:spiral.md" ? .failure(.sdkError(ClientProxyMockError.generic)) : .success(UserProfile(userID: userID, displayName: "Name"))
        }
        let viewModel = makeViewModel()
        let named = deferFulfillment(viewModel.context.observe(\.viewState.everyone)) { $0?.people.count { $0.name != nil } == 8 }
        try await named.fulfill()
        
        var people: InvitedPeople?
        let given = viewModel.actionsPublisher.sink { if case .showEveryone(let list) = $0 { people = list } }
        viewModel.context.send(viewAction: .showEveryone)
        let more = deferFulfillment(viewModel.context.observe(\.viewState.everyone)) { $0?.people.count == 13 && $0?.isLoading == false }
        people?.loadMore()
        try await more.fulfill()
        try await Task.sleep(for: .milliseconds(100))
        given.cancel()
        
        #expect(clientProxy.profileForReceivedInvocations.count { $0 == "@p0:spiral.md" } == 1)
    }
    
    /// The page has the shape of nine people or more until they come, and the way to invite works already.
    @Test
    func thePlacesStandUntilThePeopleOfAnUnlimitedLinkCome() async throws {
        let read = HeldRead(answer: .success(joined(9)))
        service.fetchMyInviteReturnValue = .success(unlimitedInvite)
        service.fetchInviteJoinedPageAfterClosure = { _ in await read.answer() }
        
        let viewModel = makeViewModel()
        #expect(viewModel.context.viewState.seats == (0..<10).map { .loading($0) }, "whose link it is isn't known")
        #expect(!viewModel.context.viewState.hasEveryoneRow)
        let linked = deferFulfillment(viewModel.context.observe(\.viewState.invite)) { $0 != nil }
        try await linked.fulfill()
        await read.waitUntilAsked()
        #expect(viewModel.context.viewState.seats == [.invite] + (1...9).map { .loading($0) })
        #expect(viewModel.context.viewState.hasEveryoneRow)
        #expect(viewModel.context.viewState.isLoadingEveryone)
        #expect(viewModel.context.viewState.invitedText == nil)
        #expect(viewModel.context.viewState.shareText != nil, "the link itself doesn't wait")
        
        let came = deferFulfillment(viewModel.context.observe(\.viewState.seats)) { $0.count == 10 && $0.last == .joined(UserProfile(userID: "@p8:spiral.md")) }
        read.release()
        try await came.fulfill()
        #expect(viewModel.context.viewState.hasEveryoneRow)
        #expect(!viewModel.context.viewState.isLoadingEveryone)
    }
    
    @Test
    func aFailedListOfAnUnlimitedLinkIsAskedAgain() async throws {
        service.fetchMyInviteReturnValue = .success(unlimitedInvite)
        service.fetchInviteJoinedPageAfterReturnValue = .failure(.serverError(status: 500))
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0)) }
        
        let viewModel = makeViewModel()
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.everyone)) { $0?.hasFailed == true }
        try await failed.fulfill()
        #expect(viewModel.context.viewState.seats == [.invite])
        #expect(viewModel.context.viewState.invitedText == nil, "not «nobody»")
        #expect(viewModel.context.viewState.bindings.alertInfo == nil)
        
        service.fetchInviteJoinedPageAfterReturnValue = .success(joined(2))
        let read = deferFulfillment(viewModel.context.observe(\.viewState.seats)) { $0.count == 3 }
        viewModel.context.send(viewAction: .retryEveryone)
        try await read.fulfill()
    }
    
    /// The page of everyone goes on from the faces' own list.
    @Test
    func thePageOfEveryoneIsGivenTheSameList() async throws {
        service.fetchMyInviteReturnValue = .success(unlimitedInvite)
        service.fetchInviteJoinedPageAfterReturnValue = .success(joined(2))
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0)) }
        let viewModel = makeViewModel()
        let read = deferFulfillment(viewModel.context.observe(\.viewState.everyone)) { $0?.isRead == true }
        try await read.fulfill()
        
        var given: InvitedPeople?
        let shown = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .showEveryone(let people) = action { given = people }
            return given != nil
        }
        viewModel.context.send(viewAction: .showEveryone)
        try await shown.fulfill()
        #expect(given?.statePublisher.value.people.map(\.id) == ["@p0:spiral.md", "@p1:spiral.md"])
        #expect(service.fetchInviteJoinedPageAfterCallsCount == 1)
    }
    
    @Test
    func aLinkWithSeatsAsksForNoPages() async throws {
        service.fetchMyInviteReturnValue = .success(invite(used: 1))
        service.fetchMyInviteJoinedReturnValue = .success([.init(userID: "@alice:spiral.md", joinedAt: .now)])
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0)) }
        let viewModel = makeViewModel()
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.joined)) { $0.count == 1 }
        try await loaded.fulfill()
        
        #expect(!service.fetchInviteJoinedPageAfterCalled)
        #expect(viewModel.context.viewState.everyone == nil)
        #expect(viewModel.context.viewState.invitedText == "Invited 1 of 10")
        #expect(viewModel.context.viewState.seats.count == 10)
    }
}

/// The share sheet hangs on the disc it was opened from (1.0.5): it closes by itself if the disc is built anew.
@MainActor
@Suite(AccessibilityTree())
struct InviteShareSheetTests {
    @Test("The sheet opened while the people load stays when they come", arguments: [0, 1, 2, 9], [390.0, 900.0])
    func staysOpen(count: Int, width: Double) async throws {
        let people = (0..<count).map { InviteJoinedEntry(userID: "@p\($0):spiral.md", joinedAt: .now) }
        let read = HeldRead(answer: .success(InviteJoinedPage(joined: people, total: count, nextCursor: nil)))
        let service = AgentPlatformServiceMock()
        service.fetchMyInviteReturnValue = try .success(MyInvite(link: #require(SpiralInviteLink(token: "Qz8Hf72Kd91")), maxUses: 10, used: 10, expiresAt: nil, isUnlimited: true))
        service.fetchInvitedByReturnValue = .success(nil)
        service.fetchInviteJoinedPageAfterClosure = { _ in await read.answer() }
        let clientProxy = ClientProxyMock(.init(userID: "@emmm:spiral.md"))
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0, displayName: "Name")) }
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        userSession.agentPlatformService = service
        let viewModel = InvitePeopleScreenViewModel(userSession: userSession, userIndicatorController: UserIndicatorControllerMock())
        
        let host = UIHostingController(rootView: ElementNavigationStack { InvitePeopleScreen(context: viewModel.context) })
        // Only a window in a scene fills a list's rows and presents.
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene))
        window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        defer { window.isHidden = true }
        await read.waitUntilAsked()
        
        // The list draws when it draws: a busy Mac takes its time.
        var drawn: NSObject?
        for _ in 0..<500 where drawn == nil {
            try await Task.sleep(for: .milliseconds(10))
            drawn = AccessibilityElements.all(in: host.view).first {
                $0.accessibilityLabel?.hasSuffix(UntranslatedL10n.screenInvitePeopleSeatInvite) == true && $0.accessibilityTraits.contains(.button)
            }
        }
        let disc = try #require(drawn)
        #expect(disc.accessibilityActivate())
        for _ in 0..<300 where host.presentedViewController == nil || host.presentedViewController?.isBeingPresented == true {
            try await Task.sleep(for: .milliseconds(10))
        }
        let sheet = try #require(host.presentedViewController)
        
        let came = deferFulfillment(viewModel.context.observe(\.viewState.everyone)) { $0?.isRead == true }
        read.release()
        try await came.fulfill()
        try await Task.sleep(for: .seconds(1))
        
        #expect(viewModel.context.viewState.seats.count == count + 1)
        #expect(host.presentedViewController === sheet && !sheet.isBeingDismissed)
        host.dismiss(animated: false)
    }
}
