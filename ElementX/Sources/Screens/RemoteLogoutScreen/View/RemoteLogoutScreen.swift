//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SpiralComponents // AGENT-PLATFORM (1.0.5, Q9)
import SwiftUI

struct RemoteLogoutScreen: View {
    @Bindable var context: RemoteLogoutScreenViewModel.Context
    
    var body: some View {
        FullscreenDialog(topPadding: UIConstants.startScreenBreakerScreenTopPadding) {
            content
        } bottomContent: {
            buttons
        }
        .background()
        .backgroundStyle(.compound.bgCanvasDefault)
    }
    
    private var content: some View {
        VStack(spacing: 24) {
            // AGENT-PLATFORM (1.0.5, Q9): Spiral's title and one body for upstream's subtitle and its three reasons
            // (operator, 2026-12-20).
            TitleAndIcon(title: UntranslatedL10n.screenSignedOutTitleSpiral,
                         subtitle: UntranslatedL10n.screenSignedOutContentSpiral,
                         icon: \.devices,
                         iconStyle: .defaultSolid)
                .padding(.horizontal, 8)
            
            // AGENT-PLATFORM (1.0.5, Q9): the account as Spiral's sign-out sheet draws it, for upstream's account card.
            SpiralCard {
                SpiralAccountRow(account: context.viewState.userProfile, mediaProvider: context.mediaProvider)
            }
            .accessibilityIdentifier(A11yIdentifiers.remoteLogoutScreen.account(context.viewState.userProfile.id))
        }
    }
    
    private var buttons: some View {
        Button(L10n.actionOk) {
            context.send(viewAction: .done)
        }
        .buttonStyle(.compound(.primary))
        .accessibilityIdentifier(A11yIdentifiers.remoteLogoutScreen.done)
    }
}

// MARK: - Previews

struct RemoteLogoutScreen_Previews: PreviewProvider, TestablePreview {
    static let viewModel = RemoteLogoutScreenViewModel(userSessionDetails: .init(userProfile: .mockAlice, unreadCount: 0, mediaProvider: MediaProviderMock(.init())))
    
    static var previews: some View {
        RemoteLogoutScreen(context: viewModel.context)
    }
}
