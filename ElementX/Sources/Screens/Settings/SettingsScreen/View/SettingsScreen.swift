//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Compound
import SFSafeSymbols
import SpiralComponents // AGENT-PLATFORM (1.0.4): Text(identifier:)
import SwiftUI

struct SettingsScreen: View {
    // AGENT-PLATFORM (Brief 0083, decision 349)
    private static let maxContentWidth: CGFloat = 640
    
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass // AGENT-PLATFORM (Brief 0083, decision 349)
    
    @Bindable var context: SettingsScreenViewModel.Context
    
    @State private var width: CGFloat = 0 // AGENT-PLATFORM (Brief 0083, decision 349)
    
    var body: some View {
        // AGENT-PLATFORM (Brief 0083, decision 357): the person's field, as on a profile. The title stays in the bar.
        SpiralProfilePage(picture: .user(context.viewState.userProfile), mediaProvider: context.mediaProvider) {
            userSection
            
            if context.viewState.showUserStatusInput {
                userStatusSection
            }
            
            // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the accounts on this phone, under the one shown. Always there
            // (Q9): with one account, it is Add account alone.
            accountsSection
            
            // AGENT-PLATFORM (decisions 187, 188): one row per domain, no
            // section headers. The account and security rows are in the
            // Security hub, the consent and visibility rows in Privacy, and
            // Labs has no row (threads are always on).
            
            // AGENT-PLATFORM (Brief 0073 / ADR-0008): registration is by
            // invitation, so the link is a first-class setting.
            invitePeopleSection
            
            accountSection
            
            appSection
            
            signOutSection
            
            if context.viewState.showAccountDeactivation {
                deleteAccountSection
            }
        }
        .navigationTitle(L10n.commonSettings)
        .toolbarVisibility(context.viewState.navigationBarVisibility, for: .navigationBar)
        .toolbar { toolbar } // AGENT-PLATFORM (1.0.3): share my profile.
        // AGENT-PLATFORM (Brief 0083, decision 349): a tab's root, so there is nothing to close, and full width on iPad.
        .contentMargins(.horizontal, sideMargin, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        // AGENT-PLATFORM (1.0.5, operator 2026-12-18): «Report a problem» with no rageshake server, see `SpiralLogReport`.
        .sheet(item: $context.logReport,
               onDismiss: { context.send(viewAction: .logReportClosed) },
               content: logReportSheet)
    }
    
    // AGENT-PLATFORM (1.0.5): Mail to support with the log archive, or the share sheet with it.
    @ViewBuilder
    private func logReportSheet(_ report: SpiralLogReport) -> some View {
        switch report.delivery {
        case .mail(let recipient, let attachment):
            SpiralLogMailView(recipient: recipient,
                              subject: SpiralLogReport.mailSubject,
                              body: SpiralLogReport.mailBody,
                              archiveURL: report.archiveURL,
                              attachment: attachment) {
                context.logReport = nil
            }
            .ignoresSafeArea()
        case .share:
            AppActivityView(activityItems: [report.archiveURL],
                            onCancel: { context.logReport = nil },
                            onComplete: { _ in context.logReport = nil })
                .ignoresSafeArea(edges: .bottom)
                .presentationDetents([.medium, .large])
        }
    }
    
    // AGENT-PLATFORM (1.0.3, operator 2026-11-19): the owner's own spiral.md link, as a profile's Share shares it.
    // The tab's root has no Done button.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // AGENT-PLATFORM (1.0.4, operator 2026-12-13): Edit leads the bar, opposite Share and built as it is. A pencil,
        // as on Android: «Редагувати» as text pushed the title off centre. The header still opens the same screen.
        ToolbarItem(placement: .topBarLeading) {
            Button {
                context.send(viewAction: .userDetails)
            } label: {
                CompoundIcon(\.edit)
                    .spiralToolbarInk()
                    .accessibilityHidden(true)
            }
            .accessibilityLabel(L10n.actionEdit)
            .accessibilityIdentifier(A11yIdentifiers.settingsScreen.editProfile)
        }

        if let shareLink = context.viewState.shareLink {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: shareLink) {
                    CompoundIcon(\.shareIos)
                        .spiralToolbarInk() // AGENT-PLATFORM (1.0.4): the same ink as Edit.
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(UntranslatedL10n.a11ySettingsShareProfile) // AGENT-PLATFORM (1.0.3): not a bare «Share».
                .accessibilityIdentifier(A11yIdentifiers.settingsScreen.shareProfile)
            }
        }
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 349): iPad's cards stay a readable width; `nil` keeps the system's margins on iPhone.
    private var sideMargin: CGFloat? {
        horizontalSizeClass == .regular ? max((width - Self.maxContentWidth) / 2, CompoundDesignTokens.space4X) : nil
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 357): the avatar centred over the name and the Matrix ID, on the page's
    // field. It was a white card, and before that Element's row of a 52 pt avatar, the name and a chevron. Only the ink
    // stands on the field (340): the grey and the accent drop under 4.5:1 there. Edit is in the bar (1.0.4).
    private var userSection: some View {
        Section {
            Button {
                context.send(viewAction: .userDetails)
            } label: {
                VStack(spacing: CompoundDesignTokens.space1X) {
                    LoadableAvatarImage(url: context.viewState.userProfile.avatarURL,
                                        name: context.viewState.userProfile.displayName,
                                        contentID: context.viewState.userProfile.id,
                                        avatarSize: .user(on: .settings),
                                        mediaProvider: context.mediaProvider)
                        .accessibilityHidden(true)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // At AX3 it filled the screen.
                        .padding(.bottom, CompoundDesignTokens.space2X)
                    
                    HStack(spacing: CompoundDesignTokens.space1_5X) {
                        Text(context.viewState.userProfile.displayName ?? "")
                        
                        if let statusEmoji = context.viewState.userProfile.status.displayed?.emoji {
                            Text(String(statusEmoji))
                        }
                    }
                    .font(.compound.headingMDBold)
                    .foregroundColor(.compound.textPrimary)
                    
                    Text(identifier: Self.lineBreakable(context.viewState.userProfile.id)) // AGENT-PLATFORM (1.0.4): iOS 27 hyphenated a part too long for a line.
                        .font(.compound.bodyMD)
                        .foregroundColor(.compound.textPrimary)
                        .accessibilityLabel(context.viewState.userProfile.id) // The raw ID, without U+200B.
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, ListRowPadding.horizontal)
                .padding(.top, CompoundDesignTokens.space4X)
                .padding(.bottom, CompoundDesignTokens.space3X)
                .contentShape(Rectangle())
                .spiralProfileFieldEdge()
            }
            .buttonStyle(.spiralProfileAction)
            .accessibilityIdentifier(A11yIdentifiers.settingsScreen.account)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
        }
    }
    
    private var userStatusSection: some View {
        Section {
            SettingsScreenUserStatusRow(mode: context.viewState.userStatusRowMode) { action in
                context.send(viewAction: .userStatus(action))
            }
            .sheet(isPresented: $context.isPresentingStatusPicker) {
                SettingsScreenUserStatusPickerView { action in
                    context.send(viewAction: .userStatus(action))
                }
                .presentationDetents([.medium]) // Stop using a List and calculate the exact height?
                // AGENT-PLATFORM (1.0.4 user status): the background of the picker's inset list.
                .presentationBackground(.compound.bgSubtleSecondaryLevel0)
            }
        }
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account; operator 2026-11-30, concept A «Others only»): upstream's
    // `switchAccountsSection` as a plain list: the other accounts, then Add account, in the rows the Settings tab's
    // accounts sheet draws too. With one account the card is Add account alone, with no header; with others, upstream's
    // «Switch accounts» names them. There is no collapsing, so it needs none of upstream's stacked avatars.
    private var accountsSection: some View {
        Section {
            AccountSwitcherRows(placement: .settings,
                                accounts: context.viewState.otherAccounts,
                                shownProfile: context.viewState.userProfile) { userID in
                context.send(viewAction: .switchAccount(userID: userID))
            } onAddAccount: {
                context.send(viewAction: .addAccount)
            }
        } header: {
            if !context.viewState.otherAccounts.isEmpty {
                Text(L10n.commonSwitchAccounts)
                    .compoundListSectionHeader()
            }
        }
    }
    
    // AGENT-PLATFORM (Brief 0073 / ADR-0008).
    private var invitePeopleSection: some View {
        Section {
            ListRow(label: .default(title: UntranslatedL10n.screenInvitePeopleTitle,
                                    icon: \.userAdd),
                    kind: .navigationLink {
                        context.send(viewAction: .invitePeople)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.invitePeople)
        }
    }
    
    // AGENT-PLATFORM (decision 187).
    private var accountSection: some View {
        Section {
            ListRow(label: .default(title: L10n.commonSecurity,
                                    icon: \.shield),
                    details: context.viewState.showSecuritySectionBadge ? .icon(securitySectionBadge) : nil,
                    kind: .navigationLink {
                        context.send(viewAction: .security)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.security)
            
            // AGENT-PLATFORM (1.0.5, Brief 0088): only where the server has phone numbers.
            if context.viewState.showPhoneNumber {
                ListRow(label: .default(title: UntranslatedL10n.screenPhoneNumberTitle,
                                        icon: \.mobile),
                        kind: .navigationLink {
                            context.send(viewAction: .phoneNumber)
                        })
                        .accessibilityIdentifier(A11yIdentifiers.settingsScreen.phoneNumber)
            }
            
            ListRow(label: .default(title: UntranslatedL10n.screenSettingsPrivacyTitle,
                                    icon: \.visibilityOn),
                    kind: .navigationLink {
                        context.send(viewAction: .privacy)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.privacy)
            
            ListRow(label: .default(title: L10n.screenNotificationSettingsTitle,
                                    icon: \.notifications),
                    kind: .navigationLink {
                        context.send(viewAction: .notifications)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.notifications)
            
            // AGENT-PLATFORM (Brief 0078): the account export and one call's export.
            if context.viewState.showYourData {
                ListRow(label: .default(title: UntranslatedL10n.screenYourDataTitle,
                                        icon: \.exportArchive),
                        kind: .navigationLink {
                            context.send(viewAction: .yourData)
                        })
                        .accessibilityIdentifier(A11yIdentifiers.settingsScreen.yourData) // AGENT-PLATFORM (decision 146)
            }
        }
    }
    
    // AGENT-PLATFORM (decision 187).
    private var appSection: some View {
        Section {
            ListRow(label: .default(title: UntranslatedL10n.screenSettingsAppearanceMediaTitle,
                                    icon: \.theme),
                    kind: .navigationLink {
                        context.send(viewAction: .appearanceAndMedia)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.appearanceAndMedia)
            
            ListRow(label: .default(title: L10n.commonAbout,
                                    icon: \.info),
                    kind: .navigationLink {
                        context.send(viewAction: .about)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.about)
            
            // AGENT-PLATFORM (1.0.5): always shown; by email when there is no rageshake server.
            ListRow(label: .default(title: L10n.commonReportAProblem,
                                    icon: \.chatProblem),
                    kind: .navigationLink {
                        context.send(viewAction: .reportBug)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.reportBug)
            
            if context.viewState.showAnalyticsSettings {
                ListRow(label: .default(title: L10n.commonAnalytics,
                                        icon: \.chart),
                        kind: .navigationLink {
                            context.send(viewAction: .analytics)
                        })
                        .accessibilityIdentifier(A11yIdentifiers.settingsScreen.analytics)
            }
            
            if context.viewState.showDeveloperOptions {
                ListRow(label: .default(title: L10n.commonDeveloperOptions,
                                        icon: \.code),
                        kind: .navigationLink {
                            context.send(viewAction: .developerOptions)
                        })
                        .accessibilityIdentifier(A11yIdentifiers.settingsScreen.developerOptions)
            }
        }
    }
    
    private var signOutSection: some View {
        Section {
            // AGENT-PLATFORM (decision 187): «Sign out», not upstream's «Remove this device».
            // AGENT-PLATFORM (Brief 0083, lane settings): red titles centred without a glyph, as iOS's account
            // page signs out. Both confirmations are unchanged.
            ListRow(label: .centeredAction(title: UntranslatedL10n.screenSignoutPreferenceItemSpiral,
                                           icon: EmptyView(),
                                           role: .destructive),
                    kind: .button {
                        context.send(viewAction: .logout)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.logout)
        } footer: {
            if !context.viewState.showAccountDeactivation {
                versionSection
            }
        }
    }
    
    // AGENT-PLATFORM (Brief 0083, lane settings): its own card under Sign out, with the version under it.
    private var deleteAccountSection: some View {
        Section {
            ListRow(label: .centeredAction(title: L10n.actionDeleteAccount,
                                           icon: EmptyView(),
                                           role: .destructive),
                    kind: .button {
                        context.send(viewAction: .deactivateAccount)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.settingsScreen.deleteAccount) // AGENT-PLATFORM (decision 146)
        } footer: {
            versionSection
        }
    }
    
    private var versionSection: some View {
        VStack(spacing: 0) {
            versionText
                .frame(maxWidth: .infinity)
            
            if let deviceID = context.viewState.deviceID {
                Text(identifier: deviceID) // AGENT-PLATFORM (1.0.4): an ID, never hyphenated.
            }
        }
        .compoundListSectionFooter()
        .textSelection(.enabled)
        .padding(.top, 24)
        .onTapGesture(count: 7) {
            context.send(viewAction: .enableDeveloperOptions)
        }
    }
    
    private var versionText: Text {
        // AGENT-PLATFORM (Brief 0084): a Staging build says so here.
        Text(SpiralEnvironment.current.markedVersionLine(L10n.settingsVersionNumber(InfoPlistReader.main.bundleShortVersionString, InfoPlistReader.main.bundleVersion)))
    }
    
    @ViewBuilder
    private var securitySectionBadge: some View {
        if context.viewState.showSecuritySectionBadge {
            BadgeView(size: 10)
        }
    }
    
    /// AGENT-PLATFORM (Brief 0083, lane settings): a Matrix ID breaks after ":" and "." first (at AX3 it read
    /// "example.-com"); a part too long for a line breaks at a character under `Text(identifier:)`.
    private static func lineBreakable(_ id: String) -> String {
        id.replacingOccurrences(of: ":", with: ":\u{200B}")
            .replacingOccurrences(of: ".", with: ".\u{200B}")
    }
}

// MARK: - Previews

// AGENT-PLATFORM (Brief 0083, lane settings): gated, and built for iOS 18's lane too.
struct SettingsScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let viewModel = makeViewModel()
    static let recoveryDisabledViewModel = makeViewModel(recoveryState: .disabled)
    static let photoViewModel = makeViewModel(avatarURL: .mockMXCUserAvatar)
    // AGENT-PLATFORM (1.0.4, multi-account iOS-5; iOS-6): multi-account is on for everyone, so the previews above show
    // Add account alone, as a person with one account sees it (concept A, operator 2026-11-30).
    static let twoAccountsViewModel = makeViewModel(otherAccounts: [studioAccount])
    static let threeAccountsViewModel = makeViewModel(otherAccounts: [studioAccount, bobAccount])
    static let phoneNumberViewModel = makeViewModel(phoneNumber: .missing(isReconfirmNeeded: false)) // AGENT-PLATFORM (1.0.5)
    
    static var previews: some View {
        // AGENT-PLATFORM (1.0.4 user status): every preview waits for the status row, which the support check adds
        // after the first render (the references had it in some variants and not others).
        ElementNavigationStack {
            SettingsScreen(context: viewModel.context)
        }
        .snapshotPreferences(expect: viewModel.context.observe(\.viewState.showUserStatusInput))
        .previewDisplayName("Default")
        
        // AGENT-PLATFORM (Brief 0083, decision 357): the field from a photo; "Default" has the monogram's.
        ElementNavigationStack {
            SettingsScreen(context: photoViewModel.context)
        }
        .snapshotPreferences(expect: photoViewModel.context.observe(\.viewState.showUserStatusInput))
        .previewDisplayName("With a photo")
        
        // AGENT-PLATFORM (decision 187): Element's recovery nudge, on the Security row.
        ElementNavigationStack {
            SettingsScreen(context: recoveryDisabledViewModel.context)
        }
        .snapshotPreferences(expect: recoveryDisabledViewModel.context.observe(\.viewState).map { $0.showSecuritySectionBadge && $0.showUserStatusInput })
        .previewDisplayName("Recovery not set up")
        
        ElementNavigationStack {
            SettingsScreen(context: twoAccountsViewModel.context)
        }
        .previewDisplayName("Two accounts")
        
        ElementNavigationStack {
            SettingsScreen(context: threeAccountsViewModel.context)
        }
        .previewDisplayName("Three accounts")
        
        // AGENT-PLATFORM (1.0.5, Brief 0088)
        ElementNavigationStack {
            SettingsScreen(context: phoneNumberViewModel.context)
        }
        .snapshotPreferences(expect: phoneNumberViewModel.context.observe(\.viewState.showUserStatusInput))
        .previewDisplayName("Phone number")
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): `otherAccounts` are listed beside the shown one.
    static func makeViewModel(recoveryState: SecureBackupRecoveryState = .enabled, avatarURL: URL? = nil,
                              otherAccounts: [UserSessionDetails] = [],
                              phoneNumber: OwnPhoneNumberState? = nil) -> SettingsScreenViewModel { // AGENT-PLATFORM (1.0.5)
        // AGENT-PLATFORM: no bug report row, as before upstream read it from the account's settings.
        let userSettings = UserSettings.mock()
        userSettings.account.bugReportRageshakeConfiguration.applyRemoteValue(.disabled)
        // AGENT-PLATFORM (1.0.3): an ID on Spiral's homeserver, so the bar shows the share button.
        let userSession = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:\(SpiralLink.serverName)",
                                                                                   deviceID: "AAAAAAAAAAA",
                                                                                   displayName: "Alice Liddell",
                                                                                   avatarURL: avatarURL,
                                                                                   status: .mockFocussing)),
                                                userSettings: userSettings))
        // AGENT-PLATFORM (decision 187): a Spiral account, which shows Your data and Delete account.
        userSession.agentPlatformService = AgentPlatformServiceMock()
        userSession.contacts = phoneNumber.map(SpiralContacts.mock) // AGENT-PLATFORM (1.0.5, Brief 0088)
        userSession.sessionSecurityStatePublisher = CurrentValueSubject(.init(verificationState: .verified, recoveryState: recoveryState)).asCurrentValuePublisher()
        return SettingsScreenViewModel(userSession: userSession,
                                       availableSessionsPublisher: .init([.init(userSession: userSession)] + otherAccounts),
                                       isInSecondaryWindow: false,
                                       userIndicatorController: UserIndicatorControllerMock())
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account iOS-5): two more of Alice's accounts' stand-ins.
    static let studioAccount = UserSessionDetails(userProfile: UserProfile(userID: "@alice.studio:\(SpiralLink.serverName)", displayName: "Alice — Studio"),
                                                  unreadCount: 3,
                                                  mediaProvider: MediaProviderMock(.init()))
    static let bobAccount = UserSessionDetails(userProfile: UserProfile(userID: "@bob:\(SpiralLink.serverName)", displayName: "Bob"),
                                               unreadCount: 0,
                                               mediaProvider: MediaProviderMock(.init()))
}
