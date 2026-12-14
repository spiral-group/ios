//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SpiralComponents // AGENT-PLATFORM (Brief 0083)
import SwiftUI

struct EncryptionResetScreen: View {
    @Bindable var context: EncryptionResetScreenViewModel.Context
    
    private var mode: EncryptionResetScreenMode {
        context.viewState.mode
    }
    
    var body: some View {
        // AGENT-PLATFORM (Brief 0083, decision 313): the identity path's margins, for the content and the button alike.
        FullscreenDialog(horizontalPadding: CompoundDesignTokens.space6X, bottomHorizontalPadding: CompoundDesignTokens.space6X) {
            mainContent
        } bottomContent: {
            // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy; upstream's sign-out when resetting is the only way on.
            VStack(spacing: CompoundDesignTokens.space4X) {
                Button(UntranslatedL10n.screenEncryptionResetActionContinueResetSpiral, role: mode.isResetTheOnlyOption ? nil : .destructive) {
                    context.send(viewAction: .reset)
                }
                .buttonStyle(.compound(.primary))
                .accessibilityIdentifier(A11yIdentifiers.encryptionResetScreen.continueReset)
                
                if context.viewState.showsSignOut { // AGENT-PLATFORM (spiral.28): was `mode.isResetTheOnlyOption`, with `canSignOut`
                    Button(UntranslatedL10n.screenIdentityConfirmationSignOutSpiral) {
                        context.send(viewAction: .signOut)
                    }
                    .buttonStyle(.compound(.tertiary))
                    .accessibilityIdentifier(A11yIdentifiers.encryptionResetScreen.signOut)
                }
            }
        }
        .background()
        .backgroundStyle(.compound.bgCanvasDefault)
        .interactiveDismissDisabled()
        .toolbar { toolbar }
        .toolbar(.visible, for: .navigationBar)
        .alert(item: $context.alertInfo)
    }
    
    // AGENT-PLATFORM (Brief 0083, decisions 313, 314 and 323): the identity path's leading header, then what stays
    // and what goes as the rows of one card, the losses in red, then the "only if" warning as a semibold line.
    /// The main content of the screen that is shown inside the scroll view.
    private var mainContent: some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space8X) {
            if mode.isResetTheOnlyOption {
                // Upstream's copy for an account that can only reset: a copy question for the operator.
                SpiralDialogHeader(icon: \.errorSolid,
                                   tone: .critical,
                                   title: L10n.screenEncryptionResetNoOptionsTitle,
                                   message: L10n.screenEncryptionResetNoOptionsSubtitle)
            } else {
                SpiralDialogHeader(icon: \.errorSolid, tone: .critical, title: UntranslatedL10n.screenEncryptionResetTitleSpiral)
            }
            
            switch mode {
            case .hasConfirmationOptions:
                VStack(alignment: .leading, spacing: CompoundDesignTokens.space4X) {
                    consequences(showsDevicesItem: true)
                    
                    Text(UntranslatedL10n.screenEncryptionResetFooterSpiral)
                        .font(.compound.bodyMDSemibold)
                        .foregroundColor(.compound.textPrimary)
                        .padding(.horizontal, CompoundDesignTokens.space4X)
                }
            case .noOptionsWithEncryptedRooms:
                consequences(showsDevicesItem: false)
            case .noOptionsWithoutEncryptedRooms:
                SpiralCard {
                    consequence(L10n.screenEncryptionResetNoChatsMessage, isKept: true, showsSeparator: false)
                }
            }
        }
    }
    
    private func consequences(showsDevicesItem: Bool) -> some View {
        SpiralCard {
            consequence(UntranslatedL10n.screenEncryptionResetBullet1Spiral, isKept: true, showsSeparator: true)
            consequence(UntranslatedL10n.screenEncryptionResetBullet2Spiral, isKept: false, showsSeparator: true)
            consequence(UntranslatedL10n.screenEncryptionResetBullet3Spiral, isKept: false, showsSeparator: showsDevicesItem)
            if showsDevicesItem {
                consequence(L10n.screenEncryptionResetBullet4, isKept: false, showsSeparator: false) // Upstream's, new in 26.11
            }
        }
    }
    
    private func consequence(_ title: String, isKept: Bool, showsSeparator: Bool) -> some View {
        SpiralCardRow(icon: isKept ? \.check : \.info,
                      iconColor: isKept ? .compound.iconSuccessPrimary : .compound.iconCriticalPrimary,
                      showsSeparator: showsSeparator) {
            Text(title)
                .font(.compound.bodyLG)
                .foregroundColor(.compound.textPrimary)
        }
    }
    
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if context.viewState.showsCancel { // AGENT-PLATFORM (spiral.28): was `!mode.isResetTheOnlyOption`, with `canSignOut`
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.actionCancel) {
                    context.send(viewAction: .cancel)
                }
                .accessibilityIdentifier(A11yIdentifiers.encryptionResetScreen.cancel)
            }
        }
    }
}

// MARK: - Previews

struct EncryptionResetScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview { // AGENT-PLATFORM (Brief 0083)
    static let hasOptionsViewModel = makeViewModel(mode: .hasConfirmationOptions)
    static let encryptedRoomsViewModel = makeViewModel(mode: .noOptionsWithEncryptedRooms)
    static let noRoomsViewModel = makeViewModel(mode: .noOptionsWithoutEncryptedRooms)
    
    static var previews: some View {
        ElementNavigationStack {
            EncryptionResetScreen(context: hasOptionsViewModel.context)
        }
        .previewDisplayName("Has confirmation options")
        
        ElementNavigationStack {
            EncryptionResetScreen(context: encryptedRoomsViewModel.context)
        }
        .previewDisplayName("No options, encrypted chats")
        
        ElementNavigationStack {
            EncryptionResetScreen(context: noRoomsViewModel.context)
        }
        .previewDisplayName("No options, no chats")
    }
    
    static func makeViewModel(mode: EncryptionResetScreenMode) -> EncryptionResetScreenViewModel {
        EncryptionResetScreenViewModel(clientProxy: ClientProxyMock(.init()),
                                       mode: mode,
                                       userIndicatorController: UserIndicatorControllerMock())
    }
}
