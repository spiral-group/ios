//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, D11 and the seed's order): a post started while its agent's DM is an invite goes on into its
// thread once the person accepts, and sends nothing otherwise; a room whose people can't be read uploads nothing.
// Out of `RoomFlowCoordinatorTests.swift`, which is at SwiftLint's length limit.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

extension RoomFlowCoordinatorTests {
    /// D11 (operator 2026-12-21, «Одразу в потік»): the person accepts their agent's DM invite and the request goes on
    /// into the post's thread, as if the DM had been joined all along: the root and their words go into the DM, the
    /// thread opens, and the DM's timeline is never shown in place of the room.
    @Test("A post waiting on the agent's DM invite goes on into its thread once the person accepts")
    func aPostWaitingOnTheInviteGoesOnIntoItsThreadOnAccept() async throws {
        let (dm, acceptance) = setupAgentDMInviteThatCanBeAccepted()
        let threadBuilt = recordThreadBuilds { $0.id == Self.inviteID }
        let catalogue = try await openCatalogue()

        let deferredJoinScreen = deferJoinScreen()
        catalogue.viewModel.context.send(viewAction: .startNew(description: "A poll"))
        try await deferredJoinScreen.fulfill()
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "nothing before the accept")
        let join = try #require(navigationStackCoordinator.stackCoordinators.last as? JoinRoomScreenCoordinator)

        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        acceptance.isAccepted = true
        join.contextForTesting.send(viewAction: .acceptInvite)
        let isTheDM = try await deferredBuilt.fulfill()

        #expect(isTheDM, "the thread opened in the agent's DM")
        let sent = dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations.map(\.content)
        try #require(sent.count == 2)
        #expect(sent[0].contains("com.spiral.interactive"), "the request's root first")
        #expect(sent[1].contains("A poll"), "then the person's words")
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty, "the room stays under the thread, not the DM's timeline")
    }

    /// D11: a request refused for a verified user's devices after the accept asks on the room's own stack, the one on
    /// screen once the invite has gone (the catalogue's sheet closed when the invite opened); «Send anyway» sends the
    /// root again and the thread opens.
    @Test("A post that goes on after the accept asks about a refused root where it can be seen")
    func aRefusedRootAfterTheAcceptAsksOnTheRoomsStack() async throws {
        let (dm, acceptance) = setupAgentDMInviteThatCanBeAccepted()
        dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDClosure = { [dm] _, _, _ in
            dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1 ? .failure(.verifiedUser(Self.refusal)) : .success("$root")
        }
        let threadBuilt = recordThreadBuilds { _ in true }
        let catalogue = try await openCatalogue()

        let deferredJoinScreen = deferJoinScreen()
        catalogue.viewModel.context.send(viewAction: .startNew(description: "A poll"))
        try await deferredJoinScreen.fulfill()
        let join = try #require(navigationStackCoordinator.stackCoordinators.last as? JoinRoomScreenCoordinator)
        acceptance.isAccepted = true
        join.contextForTesting.send(viewAction: .acceptInvite)

        let sheet = try await resolveSheet(on: navigationStackCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty, "asked over the room, the invite gone")
        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        #expect(await (try? sheet.resolver.resolve(Self.refusal, Self.refusal, true).get()) != nil)
        navigationStackCoordinator.setSheetCoordinator(nil)
        try await deferredBuilt.fulfill()

        let sent = dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations.map(\.content)
        try #require(sent.count == 3)
        #expect(sent[0] == sent[1], "the same root, sent again")
    }

    /// D11: an accept that fails, then the person leaving the invite (the screen offers no Decline for their own
    /// assistant's chat, ADR-0017): the wait ends, nothing goes into the DM and no thread opens.
    @Test("A post waiting on the agent's DM invite sends nothing when the accept fails and the person leaves")
    func aPostWaitingOnTheInviteSendsNothingWhenTheInviteIsLeft() async throws {
        let (dm, _) = setupAgentDMInviteThatCanBeAccepted()
        clientProxy.joinRoomAliasReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        clientProxy.joinRoomViaClosure = { _, _ in .failure(.sdkError(ClientProxyMockError.generic)) }
        let threadBuilt = recordThreadBuilds { _ in true }
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()

        let deferredJoinScreen = deferJoinScreen()
        catalogue.viewModel.context.send(viewAction: .startNew(description: "A poll"))
        try await deferredJoinScreen.fulfill()
        let join = try #require(navigationStackCoordinator.stackCoordinators.last as? JoinRoomScreenCoordinator)

        let deferredJoinFailed = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        join.contextForTesting.send(viewAction: .acceptInvite)
        try await deferredJoinFailed.fulfill()
        #expect(navigationStackCoordinator.stackCoordinators.last is JoinRoomScreenCoordinator, "a failed accept stays on the invite")

        let deferredNoThread = deferFailure(threadBuilt, timeout: .seconds(2)) { _ in true }
        let deferredGone = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 0 }
        join.contextForTesting.send(viewAction: .dismiss)
        try await deferredGone.fulfill()
        try await deferredNoThread.fulfill()

        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
        #expect(!clientProxy.createRoomCalled)
    }

    /// D11 (review, 2026-12-21): an accept the server took while the DM hadn't come down the sync in the join
    /// screen's wait isn't lost unseen: the room is waited for once more, and still not joined, the error is said and
    /// nothing goes into the DM.
    @Test("An accepted invite whose DM doesn't come down the sync waits again, then says the error and sends nothing")
    func anAcceptedInviteWhoseDMIsNotJoinedInTimeSaysTheError() async throws {
        let dm = setupCatalogueWithAgentDM(dmID: Self.inviteID)
        setupAgentDMInvite() // the DM stays an invite on the device, the accept notwithstanding
        clientProxy.joinRoomAliasReturnValue = .success(())
        let awaits = AwaitedLookups()
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { [clientProxy] identifier in
            // As the client does: a room it was asked to wait for is waited for once, on this lookup.
            if identifier == Self.inviteID, awaits.isRecording {
                awaits.waited.append(clientProxy?.roomsToAwait.remove(identifier) != nil)
            }
            return await roomForIdentifier?(identifier)
        }
        let threadBuilt = recordThreadBuilds { _ in true }
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()

        let deferredJoinScreen = deferJoinScreen()
        catalogue.viewModel.context.send(viewAction: .startNew(description: "A poll"))
        try await deferredJoinScreen.fulfill()
        let join = try #require(navigationStackCoordinator.stackCoordinators.last as? JoinRoomScreenCoordinator)

        let deferredNoThread = deferFailure(threadBuilt, timeout: .seconds(1)) { _ in true }
        let deferredError = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        awaits.isRecording = true
        join.contextForTesting.send(viewAction: .acceptInvite)
        try await deferredError.fulfill()
        try await deferredNoThread.fulfill()

        #expect(awaits.waited == [true, true], "the join screen's wait, then one more before giving up")
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty, "back on the room, the invite gone")
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
    }

    /// D11: only the invite a post waits on ends on its accept; any other invite opened as a child shows its room once
    /// accepted, as upstream does.
    @Test("An invite that no post waits on shows its room once accepted")
    func anOrdinaryInviteShowsItsRoomOnAccept() async throws {
        setupCatalogueWithAgentDM()
        let otherID = "!other:spiral.md"
        let acceptance = Acceptance()
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == otherID else { return await roomForIdentifier?(identifier) }
            return acceptance.isAccepted ? .joined(JoinedRoomProxyMock(.init(id: otherID))) : .invited(InvitedRoomProxyMock(.init(id: otherID)))
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }
        clientProxy.joinRoomAliasReturnValue = .success(())
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))

        let deferredJoinScreen = deferJoinScreen()
        roomFlowCoordinator.handleAppRoute(.childRoom(roomID: otherID, via: []), animated: true)
        try await deferredJoinScreen.fulfill()
        let join = try #require(navigationStackCoordinator.stackCoordinators.last as? JoinRoomScreenCoordinator)

        let deferredRoom = deferFulfillment(navigationStackCoordinator.observe(\.topCoordinatorID)) { [navigationStackCoordinator] _ in
            navigationStackCoordinator?.stackCoordinators.last is RoomScreenCoordinator
        }
        acceptance.isAccepted = true
        join.contextForTesting.send(viewAction: .acceptInvite)
        try await deferredRoom.fulfill()
        #expect(navigationStackCoordinator.stackCoordinators.count == 1, "the room in place of its invite")
    }

    /// D11: the wait ends with the invite's flow. A request whose invite was left, then another room opened and closed,
    /// then the agent's DM opened again and accepted the ordinary way: the DM shows as any room, and nothing is sent.
    @Test("A post's request left with its invite isn't sent by a later accept of the DM")
    func aLaterAcceptOfTheDMSendsNothing() async throws {
        let (dm, acceptance) = setupAgentDMInviteThatCanBeAccepted()
        let threadBuilt = recordThreadBuilds { _ in true }
        let catalogue = try await openCatalogue()

        var deferredJoinScreen = deferJoinScreen()
        catalogue.viewModel.context.send(viewAction: .startNew(description: "A poll"))
        try await deferredJoinScreen.fulfill()
        var join = try #require(navigationStackCoordinator.stackCoordinators.last as? JoinRoomScreenCoordinator)
        var deferredGone = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 0 }
        join.contextForTesting.send(viewAction: .dismiss)
        try await deferredGone.fulfill()

        let deferredOther = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        roomFlowCoordinator.handleAppRoute(.childRoom(roomID: "2", via: []), animated: true)
        try await deferredOther.fulfill()
        deferredGone = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 0 }
        navigationStackCoordinator.pop()
        try await deferredGone.fulfill()

        deferredJoinScreen = deferJoinScreen()
        roomFlowCoordinator.handleAppRoute(.childRoom(roomID: Self.inviteID, via: []), animated: true)
        try await deferredJoinScreen.fulfill()
        join = try #require(navigationStackCoordinator.stackCoordinators.last as? JoinRoomScreenCoordinator)

        let deferredNoThread = deferFailure(threadBuilt, timeout: .seconds(1)) { _ in true }
        let deferredRoom = deferFulfillment(navigationStackCoordinator.observe(\.topCoordinatorID)) { [navigationStackCoordinator] _ in
            navigationStackCoordinator?.stackCoordinators.last is RoomScreenCoordinator
        }
        acceptance.isAccepted = true
        join.contextForTesting.send(viewAction: .acceptInvite)
        try await deferredRoom.fulfill()
        try await deferredNoThread.fulfill()

        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "no request from before")
    }

    /// The seed's order, its other side: a read of the room's people that fails while the roster in hand already has
    /// someone besides the person goes on with that roster, and the seed's file goes up.
    @Test("«Change» whose people can't be read again goes on with the roster in hand")
    func aSeedGoesOnWithTheRosterInHand() async throws {
        let dm = setupCatalogueWithAgentDM()
        let room = JoinedRoomProxyMock(.init(id: "1", name: "Група", members: [.mockMe, .mockAlice]))
        room.updateMembersClosure = { .failure(.eventNotFound) }
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == "1" else { return await roomForIdentifier?(identifier) }
            return .joined(room)
        }
        let threadBuilt = recordThreadBuilds { _ in true }
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()

        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredBuilt.fulfill()

        #expect(room.updateMembersCalled, "the room's people were asked for")
        #expect(clientProxy.uploadEncryptedMediaCalled, "the seed's file went up")
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount >= 1, "the request's root went")
    }

    /// D10 (review, 2026-12-21): «Change» on a post whose file the server no longer has says the card's own line,
    /// not «Something went wrong», and looks for no DM.
    @Test("«Change» on a post whose file is gone says it can't be opened")
    func changingAPostWhoseFileIsGoneSaysSo() async throws {
        let dm = setupCatalogueWithAgentDM()
        let toasts = recordToasts()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        clientProxy.spiralPostArtifactSourceReturnValue = .failure(.NotFound)
        let post = SpiralAppPost(InteractivePostContent(body: "Табло", appId: "gen-abc", runtime: "1", title: "Табло", aspect: "1:1",
                                                        stateChannel: "matrix", sha256: String(repeating: "0", count: 64),
                                                        url: "mxc://spiral.md/post", fileJson: nil))

        let deferredToast = deferFulfillment(toasts) { $0 == UntranslatedL10n.screenRoomInteractivePostFileGone }
        room.changeInteractivePostForTesting(eventID: "$post", post: post, title: "Табло")
        try await deferredToast.fulfill()

        #expect(clientProxy.spiralPostArtifactSourceCallsCount == 1)
        #expect(!clientProxy.directRoomOrPendingInviteForUserIDCalled, "the DM isn't even looked for")
        expectNothingSentOrMade(into: dm)
    }

    /// The seed's order (Android's large-posts review, 2026-12-21): the room's people are read before the seed's file
    /// goes up, so a roster that can't be read leaves no file behind and sends nothing.
    @Test("«Change» in a room whose people can't be read uploads nothing and sends nothing")
    func aSeedWhoseRoomsPeopleCantBeReadUploadsNothing() async throws {
        let dm = setupCatalogueWithAgentDM()
        let room = JoinedRoomProxyMock(.init(id: "1", name: "Група", members: [.mockMe]))
        room.updateMembersClosure = { .failure(.eventNotFound) }
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == "1" else { return await roomForIdentifier?(identifier) }
            return .joined(room)
        }
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()

        let deferredToast = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredToast.fulfill()

        #expect(room.updateMembersCalled, "the room's people were asked for")
        #expect(!clientProxy.uploadEncryptedMediaCalled, "a seed's file went up for a request that can't be sent")
        expectNothingSentOrMade(into: dm)
    }

    // MARK: - Helpers

    static let inviteID = "!invite:spiral.md"

    /// Whether the person has accepted the invite yet; the client answers the DM's room by it.
    final class Acceptance {
        var isAccepted = false
    }

    /// For each lookup of the agent's DM once recording, whether it was one the client was asked to wait for.
    final class AwaitedLookups {
        var isRecording = false
        var waited: [Bool] = []
    }

    /// The agent's DM is the invite `inviteID` until `Acceptance.isAccepted`, then that room joined; the join itself
    /// goes through.
    private func setupAgentDMInviteThatCanBeAccepted() -> (JoinedRoomProxyMock, Acceptance) {
        let dm = setupCatalogueWithAgentDM(dmID: Self.inviteID)
        setupAgentDMInvite()
        let acceptance = Acceptance()
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == Self.inviteID, acceptance.isAccepted else { return await roomForIdentifier?(identifier) }
            return .joined(dm)
        }
        clientProxy.joinRoomAliasReturnValue = .success(())
        return (dm, acceptance)
    }
}
