//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SwiftUI

struct DeactivateAccountScreen: View {
    @Bindable var context: DeactivateAccountScreenViewModel.Context
    
    var body: some View {
        Form {
            accountSection // AGENT-PLATFORM (1.0.4): which account goes, with two on the phone
            infoSection
            // AGENT-PLATFORM (Brief 0078): a Spiral account always erases and has no password.
            if !context.viewState.isSpiralAccount {
                eraseDataSection
                passwordSection
            }
        }
        .spiralGroupedList() // AGENT-PLATFORM (Brief 0083): Spiral's grouped list, was `compoundList()`.
        .safeAreaInset(edge: .bottom) {
            Button(L10n.actionDeleteAccount, role: .destructive) {
                context.send(viewAction: .deactivate)
            }
            .buttonStyle(.compound(.primary))
            .disabled(!context.viewState.isSpiralAccount && context.password.isEmpty) // AGENT-PLATFORM (Brief 0078)
            .accessibilityIdentifier(A11yIdentifiers.deactivateAccountScreen.delete) // AGENT-PLATFORM (decision 146)
            .padding(16)
            .background(Color.compound.bgSubtleSecondaryLevel0.ignoresSafeArea())
        }
        .navigationTitle(L10n.screenDeactivateAccountTitle)
        .navigationBarTitleDisplayMode(.inline)
        .alert(item: $context.alertInfo)
    }
    
    /// AGENT-PLATFORM (1.0.4): the account as the account switcher draws it: its avatar, its name and its Matrix ID. Always
    /// two lines, so the name arriving after the screen opens moves nothing: without a name (or before it loads) the
    /// handle stands in its place, never a blank line over the ID.
    private var accountSection: some View {
        let account = context.viewState.account
        let name = context.viewState.accountDisplayName
        return Section {
            ListRow(label: .avatar(title: name ?? DeactivateAccountScreenViewModel.handle(of: account.id),
                                   description: account.id,
                                   icon: LoadableAvatarImage(url: account.avatarURL,
                                                             name: name,
                                                             contentID: account.id,
                                                             avatarSize: .user(on: .settingsOtherAccount),
                                                             mediaProvider: context.mediaProvider)),
                    kind: .label)
                .environment(\.listRowDescriptionIsIdentifier, true)
                .accessibilityIdentifier(A11yIdentifiers.deactivateAccountScreen.account)
        } header: {
            Text(UntranslatedL10n.screenDeactivateAccountSpiralAccountHeader)
                .compoundListSectionHeader()
        }
    }
    
    private var infoSection: some View {
        ListRow(kind: .custom {
            VStack(alignment: .leading, spacing: 16) {
                Text(context.viewState.info)
                
                VStack(alignment: .leading, spacing: 8) {
                    InfoItem(title: context.viewState.infoPoint1)
                    InfoItem(title: context.viewState.infoPoint2)
                    InfoItem(title: context.viewState.infoPoint3)
                    if let infoPointAssistant = context.viewState.infoPointAssistant { // AGENT-PLATFORM (Brief 0078)
                        InfoItem(title: infoPointAssistant)
                    }
                    InfoItem(title: context.viewState.infoPoint4, isSuccess: true)
                }
            }
            .foregroundColor(.compound.textSecondary)
            .font(.compound.bodyMD)
            // AGENT-PLATFORM: a custom row has no insets, so the row's rounded corner clipped the first letter.
            .padding(.horizontal, ListRowPadding.horizontal)
            .listRowBackground(Color.clear)
        })
    }
    
    private var eraseDataSection: some View {
        Section {
            ListRow(label: .plain(title: L10n.screenDeactivateAccountDeleteAllMessages),
                    kind: .toggle($context.eraseData))
        } footer: {
            Text(L10n.screenDeactivateAccountDeleteAllMessagesNotice)
                .compoundListSectionFooter()
        }
    }
    
    private var passwordSection: some View {
        Section {
            ListRow(label: .plain(title: L10n.commonPassword),
                    kind: .secureField(text: $context.password))
                .submitLabel(.done)
        } header: {
            Text(L10n.actionConfirmPassword)
                .compoundListSectionHeader()
        }
    }
}

private struct InfoItem: View {
    let title: AttributedString
    var isSuccess = false
    
    var body: some View {
        Label {
            Text(title).padding(.vertical, 1)
        } icon: {
            CompoundIcon(isSuccess ? \.check : \.close,
                         size: .small,
                         relativeTo: .compound.bodyMD)
                .foregroundStyle(isSuccess ? .compound.iconSuccessPrimary : .compound.iconCriticalPrimary)
        }
        .labelStyle(.custom(spacing: 8, alignment: .top))
    }
}

// MARK: - Previews

// AGENT-PLATFORM (Brief 0083, lane settings): gated.
struct DeactivateAccountScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let viewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init()),
                                                            mediaProvider: MediaProviderMock(.init()), // AGENT-PLATFORM (1.0.4)
                                                            userIndicatorController: UserIndicatorControllerMock())
    // AGENT-PLATFORM (Brief 0078); 1.0.4: an account of Spiral's, named as it is
    static let spiralViewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@andrii:spiral.md", displayName: "Andrii")),
                                                                  mediaProvider: MediaProviderMock(.init()),
                                                                  userIndicatorController: UserIndicatorControllerMock(),
                                                                  spiralDeletion: .init(agentPlatformService: AgentPlatformServiceMock(),
                                                                                        accountDeleted: {}))
    // AGENT-PLATFORM (1.0.4): an account without a name, or before its profile loads: the handle over the ID.
    static let unnamedViewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@andrii:spiral.md", displayName: nil)),
                                                                   mediaProvider: MediaProviderMock(.init()),
                                                                   userIndicatorController: UserIndicatorControllerMock(),
                                                                   spiralDeletion: .init(agentPlatformService: AgentPlatformServiceMock(),
                                                                                         accountDeleted: {}))
    static var previews: some View {
        ElementNavigationStack {
            DeactivateAccountScreen(context: viewModel.context)
        }
        ElementNavigationStack {
            DeactivateAccountScreen(context: spiralViewModel.context)
        }
        ElementNavigationStack {
            DeactivateAccountScreen(context: unnamedViewModel.context)
        }
    }
}
