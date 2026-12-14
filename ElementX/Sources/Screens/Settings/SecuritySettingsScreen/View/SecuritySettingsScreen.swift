//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM (decision 187): the Security hub. The footers tell the
// sign-in phrase (the account) apart from the recovery key (the history).
// The Spiral feature is built on Element's `SettingsScreen.swift`.
//

import Combine
import Compound
import SwiftUI

struct SecuritySettingsScreen: View {
    @Bindable var context: SecuritySettingsScreenViewModel.Context
    
    var body: some View {
        Form {
            signInSection
            
            if context.viewState.showEncryption {
                messagesSection
            }
            
            thisDeviceSection
        }
        .spiralGroupedList() // AGENT-PLATFORM (Brief 0083): Spiral's grouped list, was `compoundList()`.
        .navigationTitle(L10n.commonSecurity)
        .navigationBarTitleDisplayMode(.inline)
        .alert(item: $context.alertInfo)
    }
    
    private var signInSection: some View {
        Section {
            // 1.0.3: «Add sign-in phrase» for an account made with Apple. Same row, so nothing moves.
            ListRow(label: .default(title: context.viewState.phraseRowTitle,
                                    icon: \.devicePasskey),
                    kind: .button {
                        context.send(viewAction: .newPhrase)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.securitySettingsScreen.newPhrase)
            
            // 1.0.3: shown only once the server has answered — never a placeholder. 1.0.4 (G7): Apple first, then Google.
            providerRow(.apple)
            providerRow(.google)
            
            // The account page opens in a web session, so the row shows where it leads.
            if let url = context.viewState.accountProfileURL {
                ListRow(label: .default(title: UntranslatedL10n.screenSettingsDevicesTitle,
                                        icon: \.devices),
                        details: .icon(CompoundIcon(\.popOut).foregroundStyle(.compound.iconTertiaryAlpha)), // Grey as the chevron (Brief 0083).
                        kind: .button {
                            context.send(viewAction: .manageAccount(url: url))
                        })
                        .accessibilityIdentifier(A11yIdentifiers.securitySettingsScreen.devices)
            }
            
            if context.viewState.showLinkNewDeviceButton {
                ListRow(label: .default(title: L10n.commonLinkNewDevice,
                                        icon: \.qrCode),
                        kind: .navigationLink {
                            context.send(viewAction: .linkNewDevice)
                        })
            }
        } header: {
            Text(UntranslatedL10n.screenSecuritySignInSection)
                .compoundListSectionHeader()
        } footer: {
            // AGENT-PLATFORM (1.0.4, lane AS): both texts hold the footer's space, so its height holds when the answer arrives.
            ZStack(alignment: .topLeading) {
                Text(UntranslatedL10n.screenSecuritySignInFooter).hidden()
                Text(UntranslatedL10n.screenSecuritySignInFooterNoPhrase).hidden()
                Text(context.viewState.signInFooter)
            }
            .compoundListSectionFooter()
        }
    }
    
    @ViewBuilder
    private func providerRow(_ provider: SignInProvider) -> some View {
        switch context.viewState.signInMethods.row(for: provider) {
        case .linked:
            ListRow(label: .default(title: provider.rowTitle, icon: provider.icon),
                    details: .title(provider.connectedTitle),
                    kind: .label)
                .accessibilityIdentifier(provider.accessibilityIdentifier)
        case .add:
            ListRow(label: .default(title: provider.addTitle, icon: provider.icon),
                    kind: .button {
                        context.send(viewAction: .addProvider(provider))
                    })
                    .accessibilityIdentifier(provider.accessibilityIdentifier)
        case nil:
            EmptyView()
        }
    }
    
    private var messagesSection: some View {
        Section {
            ListRow(label: .default(title: UntranslatedL10n.commonEncryptionSpiral, // AGENT-PLATFORM (Brief 0083): five locales leave upstream's key English.
                                    icon: \.key),
                    details: context.viewState.showEncryptionBadge ? .icon(BadgeView(size: 10)) : nil,
                    kind: .navigationLink {
                        context.send(viewAction: .secureBackup)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.securitySettingsScreen.encryption)
        } header: {
            Text(UntranslatedL10n.screenSecurityMessagesSection)
                .compoundListSectionHeader()
        } footer: {
            Text(UntranslatedL10n.screenSecurityMessagesFooter)
                .compoundListSectionFooter()
        }
    }
    
    private var thisDeviceSection: some View {
        Section {
            ListRow(label: .default(title: L10n.commonScreenLock,
                                    icon: \.lock),
                    kind: .navigationLink {
                        context.send(viewAction: .appLock)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.securitySettingsScreen.screenLock)
        } header: {
            Text(UntranslatedL10n.screenSecurityThisDeviceSection)
                .compoundListSectionHeader()
        }
    }
}

// MARK: - Previews

// AGENT-PLATFORM (Brief 0083, lane settings): gated.
struct SecuritySettingsScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let viewModel = makeViewModel(recoveryState: .enabled)
    static let recoveryDisabledViewModel = makeViewModel(recoveryState: .disabled)
    // 1.0.3: an account made with Apple, and a phrase account the server can add Apple to; full answers from a server
    // without Google (1.0.4 hardening: one without `google` is partial).
    static let appleAccountViewModel = makeViewModel(recoveryState: .enabled,
                                                     signInMethods: .init(phrase: false, apple: true, appleAvailable: true, google: false))
    static let phraseAccountViewModel = makeViewModel(recoveryState: .enabled,
                                                      signInMethods: .init(phrase: true, apple: false, appleAvailable: true, google: false))
    // 1.0.4 (G7): Google beside Apple, added and to add.
    static let googleViewModel = makeViewModel(recoveryState: .enabled,
                                               signInMethods: .init(phrase: true, apple: false, appleAvailable: true, google: false, googleAvailable: true))
    static let googleLinkedViewModel = makeViewModel(recoveryState: .enabled,
                                                     signInMethods: .init(phrase: false, apple: true, appleAvailable: true, google: true, googleAvailable: true))
    
    static var previews: some View {
        ElementNavigationStack {
            SecuritySettingsScreen(context: viewModel.context)
        }
        .snapshotPreferences(expect: viewModel.context.observe(\.viewState.accountProfileURL).map { $0 != nil })
        .previewDisplayName("Default")
        
        ElementNavigationStack {
            SecuritySettingsScreen(context: recoveryDisabledViewModel.context)
        }
        .snapshotPreferences(expect: recoveryDisabledViewModel.context.observe(\.viewState.accountProfileURL).map { $0 != nil })
        .previewDisplayName("Recovery not set up")
        
        ElementNavigationStack {
            SecuritySettingsScreen(context: appleAccountViewModel.context)
        }
        .snapshotPreferences(expect: appleAccountViewModel.context.observe(\.viewState).map { $0.accountProfileURL != nil && $0.signInMethods.phrase != nil })
        .previewDisplayName("Add sign-in phrase")
        
        ElementNavigationStack {
            SecuritySettingsScreen(context: phraseAccountViewModel.context)
        }
        .snapshotPreferences(expect: phraseAccountViewModel.context.observe(\.viewState).map { $0.accountProfileURL != nil && $0.signInMethods.phrase != nil })
        .previewDisplayName("Add Sign in with Apple")
        
        ElementNavigationStack {
            SecuritySettingsScreen(context: googleViewModel.context)
        }
        .snapshotPreferences(expect: googleViewModel.context.observe(\.viewState).map { $0.accountProfileURL != nil && $0.signInMethods.phrase != nil })
        .previewDisplayName("Add Sign in with Google")
        
        ElementNavigationStack {
            SecuritySettingsScreen(context: googleLinkedViewModel.context)
        }
        .snapshotPreferences(expect: googleLinkedViewModel.context.observe(\.viewState).map { $0.accountProfileURL != nil && $0.signInMethods.phrase != nil })
        .previewDisplayName("Apple and Google connected")
    }
    
    static func makeViewModel(recoveryState: SecureBackupRecoveryState, signInMethods: SignInMethods? = nil) -> SecuritySettingsScreenViewModel {
        let userSession = UserSessionMock(.init())
        userSession.sessionSecurityStatePublisher = CurrentValueSubject(.init(verificationState: .verified, recoveryState: recoveryState)).asCurrentValuePublisher()
        if let signInMethods {
            let service = AgentPlatformServiceMock()
            service.fetchSignInMethodsReturnValue = .success(signInMethods)
            userSession.agentPlatformService = service
        }
        return SecuritySettingsScreenViewModel(userSession: userSession, appSettings: .volatile())
    }
}

// AGENT-PLATFORM (1.0.4, G7): each provider's row.
private extension SignInProvider {
    var rowTitle: String {
        switch self {
        case .apple: UntranslatedL10n.screenSettingsAppleTitle
        case .google: UntranslatedL10n.screenSettingsGoogleTitle
        }
    }
    
    var connectedTitle: String {
        switch self {
        case .apple: UntranslatedL10n.screenSettingsAppleConnected
        case .google: UntranslatedL10n.screenSettingsGoogleConnected
        }
    }
    
    var addTitle: String {
        switch self {
        case .apple: UntranslatedL10n.screenSettingsAppleAddTitle
        case .google: UntranslatedL10n.screenSettingsGoogleAddTitle
        }
    }
    
    /// Compound has no Apple glyph; the SF Symbol drawn like its neighbours (decision 320). Google's G only in its
    /// standard colours (Google's branding rules), inset in its asset to the size of the symbols beside it.
    var icon: CompoundIcon {
        switch self {
        case .apple: CompoundIcon(systemName: "apple.logo", label: "Apple")
        case .google: CompoundIcon(customImage: Image(asset: Asset.Images.googleG))
        }
    }
    
    var accessibilityIdentifier: String {
        switch self {
        case .apple: A11yIdentifiers.securitySettingsScreen.apple
        case .google: A11yIdentifiers.securitySettingsScreen.google
        }
    }
}
