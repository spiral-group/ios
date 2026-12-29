//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the invite screen of an account whose link has no limit, or had none. Apart from the ten-seat ones,
// which it leaves as they are.
//

import SwiftUI

struct InvitePeopleScreenUnlimited_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let nobody = makeViewModel(count: 0)
    static let onePerson = makeViewModel(count: 1)
    static let ninePeople = makeViewModel(count: 9)
    static let manyPeople = makeViewModel(count: 128)
    static let loading = makeViewModel(count: 128, waitsFrom: 0)
    static let failed = makeViewModel(count: 128, failsFrom: 0)
    static let limitPutBack = makeViewModel(count: 23, isUnlimited: false)
    
    static var previews: some View {
        preview(nobody, "Nobody yet") { $0.isRead }
        preview(onePerson, "One person") { $0.isRead }
        preview(ninePeople, "Nine people") { $0.isRead }
        preview(manyPeople, "Many people") { $0.isRead }
        preview(loading, "Loading") { $0.isLoading }
        preview(failed, "Failed") { $0.hasFailed }
        ElementNavigationStack {
            InvitePeopleScreen(context: limitPutBack.context)
        }
        .snapshotPreferences(expect: limitPutBack.context.observe(\.viewState).map { state in
            state.joined.count == 23 && state.joined.allSatisfy { $0.displayName != nil }
        })
        .previewDisplayName("Limit put back")
    }
    
    static func preview(_ model: InvitePeopleScreenViewModel, _ name: String, isReady: @escaping (InvitedPeople.State) -> Bool) -> some View {
        ElementNavigationStack {
            InvitePeopleScreen(context: model.context)
        }
        .environment(\.spiralPreloaderDelay, .zero)
        .snapshotPreferences(expect: model.context.observe(\.viewState).map { state in
            state.invite != nil && state.invitedBy?.displayName != nil && state.everyone.map(isReady) == true
                && state.everyone?.people.prefix(InvitePeopleScreenViewState.newestFaces).allSatisfy { $0.name != nil } == true
        })
        // The size of the render that comes before a snapshot, whose height a light one, rendered once, starts from.
        .frame(idealWidth: 375, idealHeight: 812)
        .previewDisplayName(name)
    }
    
    static func makeViewModel(count: Int, isUnlimited: Bool = true, failsFrom: Int = .max, waitsFrom: Int = .max) -> InvitePeopleScreenViewModel {
        let service = AgentPlatformServiceMock()
        // The numbers of an unlimited link's seats are never shown.
        service.fetchMyInviteReturnValue = .success(MyInvite(link: SpiralInviteLink(token: "Qz8Hf72Kd91")!,
                                                             maxUses: isUnlimited ? count + 13 : count,
                                                             used: isUnlimited ? count + 3 : count,
                                                             expiresAt: nil,
                                                             isUnlimited: isUnlimited))
        service.fetchMyInviteJoinedClosure = {
            await InvitedPeopleFixture.page(nil, count: count, pageSize: 50, failsFrom: failsFrom, waitsFrom: waitsFrom).map(\.joined)
        }
        service.fetchInvitedByReturnValue = .success(InvitedBy(inviterUserID: "@maria:spiral.md", isWelcomeOwed: false))
        service.fetchInviteJoinedPageAfterClosure = {
            await InvitedPeopleFixture.page($0, count: count, pageSize: 50, failsFrom: failsFrom, waitsFrom: waitsFrom)
        }
        let clientProxy = ClientProxyMock(.init(userID: "@oleksandr:spiral.md"))
        clientProxy.profileForClosure = { userID in
            switch userID {
            case "@maria:spiral.md": .success(UserProfile(userID: userID, displayName: "Maria"))
            case "@oleksandr:spiral.md": .success(UserProfile(userID: userID, displayName: "Oleksandr"))
            default: .success(InvitedPeopleFixture.profile(userID))
            }
        }
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        userSession.agentPlatformService = service
        return InvitePeopleScreenViewModel(userSession: userSession, userIndicatorController: UserIndicatorControllerMock())
    }
}

/// The page on an iPhone SE, without its status bar: a snapshot's own device is as tall as an iPhone 13 mini. Light only: a
/// gated variant of a preview that sizes itself shows the look of the one before it.
struct InvitePeopleScreenLow_Previews: PreviewProvider, TestablePreview {
    static let manyPeople = InvitePeopleScreenUnlimited_Previews.makeViewModel(count: 128)
    
    static var previews: some View {
        InvitePeopleScreenUnlimited_Previews.preview(manyPeople, "Many people") { $0.isRead }
            .frame(width: 375, height: 647)
            .previewLayout(.sizeThatFits)
    }
}
