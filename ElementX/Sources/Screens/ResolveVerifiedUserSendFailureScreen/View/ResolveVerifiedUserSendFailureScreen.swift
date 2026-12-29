//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SwiftUI

struct ResolveVerifiedUserSendFailureScreen: View {
    let context: ResolveVerifiedUserSendFailureScreenViewModel.Context
    @State private var sheetFrame: CGRect = .zero
    
    var body: some View {
        ScrollView {
            VStack(spacing: 40) {
                header
                buttons
            }
            .padding(.top, 24)
            .padding(.bottom, 16)
            .padding(.horizontal, 16)
            .readFrame($sheetFrame)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(sheetFrame.height)])
    }
    
    var header: some View {
        VStack(spacing: 8) {
            BigIcon(icon: \.errorSolid, style: .alertSolid)
                .padding(.bottom, 8)
            
            Text(context.viewState.title)
                .font(.compound.headingMDBold)
                .multilineTextAlignment(.center)
                .foregroundColor(.compound.textPrimary)
            
            Text(context.viewState.subtitle)
                .font(.compound.bodyMD)
                .multilineTextAlignment(.center)
                .foregroundColor(.compound.textSecondary)
        }
    }
    
    var buttons: some View {
        VStack(spacing: 16) {
            Button(context.viewState.primaryButtonTitle) {
                context.send(viewAction: .resolveAndResend)
            }
            .buttonStyle(.compound(.primary))
            
            Button(context.viewState.resendButtonTitle) { // AGENT-PLATFORM (1.0.4, SDK spiral.28): was `L10n.actionRetry`
                context.send(viewAction: .resend)
            }
            .buttonStyle(.compound(.secondary))
            
            // AGENT-PLATFORM (1.0.5): drops a refused edit, removal or reaction, which otherwise blocks the room.
            if let discardButtonTitle = context.viewState.discardButtonTitle {
                Button(discardButtonTitle, role: .destructive) {
                    context.send(viewAction: .discard)
                }
                .buttonStyle(.compound(.tertiary))
            }
            
            Button { context.send(viewAction: .cancel) } label: {
                Text(L10n.actionCancelForNow)
            }
            .buttonStyle(.compound(.tertiary))
        }
    }
}

// MARK: - Previews

struct ResolveVerifiedUserSendFailureScreen_Previews: PreviewProvider, TestablePreview {
    static let unsignedDeviceViewModel = makeViewModel(failure: .hasUnsignedDevice(devices: ["@alice:matrix.org": []]))
    static let ownUnsignedDeviceViewModel = makeViewModel(failure: .hasUnsignedDevice(devices: [RoomMemberProxyMock.mockMe.userID: []]))
    static let changedIdentityViewModel = makeViewModel(failure: .changedIdentity(users: ["@alice:matrix.org"]))
    // AGENT-PLATFORM (1.0.5): a sent message's refused reaction, which can be discarded.
    static let reactionViewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .changedIdentity(users: ["@alice:matrix.org"]),
                                                                                 resolver: .pendingSend(roomProxy: JoinedRoomProxyMock(.init()),
                                                                                                        discardTitle: L10n.actionDiscard,
                                                                                                        retry: { .success(()) },
                                                                                                        discard: { .success(()) }),
                                                                                 userIndicatorController: UserIndicatorControllerMock())
    
    static var previews: some View {
        ResolveVerifiedUserSendFailureScreen(context: unsignedDeviceViewModel.context)
            .previewDisplayName("Unsigned Device")
        
        ResolveVerifiedUserSendFailureScreen(context: ownUnsignedDeviceViewModel.context)
            .previewDisplayName("Own Unsigned Device")
        
        ResolveVerifiedUserSendFailureScreen(context: changedIdentityViewModel.context)
            .previewDisplayName("Identity Changed")
        
        ResolveVerifiedUserSendFailureScreen(context: reactionViewModel.context)
            .previewDisplayName("Pending Reaction")
    }
    
    static func makeViewModel(failure: TimelineItemSendFailure.VerifiedUser) -> ResolveVerifiedUserSendFailureScreenViewModel {
        ResolveVerifiedUserSendFailureScreenViewModel(failure: failure,
                                                      resolver: .sendQueue(sendHandle: .mock, roomProxy: JoinedRoomProxyMock(.init())), // AGENT-PLATFORM: § 5.87
                                                      userIndicatorController: UserIndicatorControllerMock())
    }
}

struct ResolveVerifiedUserSendFailureScreenSheet_Previews: PreviewProvider {
    static let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .changedIdentity(users: ["@alice:matrix.org"]),
                                                                         resolver: .sendQueue(sendHandle: .mock, roomProxy: JoinedRoomProxyMock(.init())), // AGENT-PLATFORM: § 5.87
                                                                         userIndicatorController: UserIndicatorControllerMock())
    
    static var previews: some View {
        Text("Hello")
            .sheet(isPresented: .constant(true)) {
                ResolveVerifiedUserSendFailureScreen(context: viewModel.context)
            }
            .previewDisplayName("Sheet")
    }
}
