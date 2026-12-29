//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): see `SpiralNoticeScreenModels.swift`.

import Compound
import MatrixRustSDK
import SpiralComponents
import SwiftUI

/// The closed app (sketch A): Spark with the shield, why, and «Check again» or «Share». What an account can still do is
/// on the refused page itself, and behind «Data and account» while the age isn't known.
struct SpiralNoticeScreen: View {
    @Bindable var context: SpiralNoticeScreenViewModel.Context
    
    var body: some View {
        FullscreenDialog(topPadding: CompoundDesignTokens.space4X,
                         horizontalPadding: CompoundDesignTokens.space6X,
                         bottomHorizontalPadding: CompoundDesignTokens.space6X,
                         scrollsBottomContentWithContent: isRefused) {
            VStack(spacing: CompoundDesignTokens.space4X) {
                OnboardingSparkHalo(image: Asset.Images.sparkShield, scale: 0.55)
                header
                if isRefused {
                    refusedContent
                }
            }
        } bottomContent: {
            if !isRefused {
                shareButtons
            }
        }
        .background()
        .backgroundStyle(.compound.bgCanvasDefault)
        .overlay(alignment: .topTrailing) { developerOptionsButton }
        .navigationBarHidden(true)
        .alert(item: $context.alertInfo)
        .sheet(isPresented: $context.isSourceShown) {
            SpiralNoticeSourceSheet(supportURL: context.viewState.supportURL)
        }
    }
    
    private var isRefused: Bool {
        context.viewState.reason == .refused
    }
    
    private var header: some View {
        VStack(spacing: CompoundDesignTokens.space2X) {
            Text(isRefused ? UntranslatedL10n.screenAgeCheckClosedTitle : UntranslatedL10n.screenAgeCheckShareTitle)
                .font(.compound.headingXLBold)
                .foregroundStyle(.compound.textPrimary)
                .accessibilityAddTraits(.isHeader)
            
            Text(isRefused ? UntranslatedL10n.screenAgeCheckClosedMessage : UntranslatedL10n.screenAgeCheckShareMessage)
                .font(.compound.bodyMD)
                .foregroundStyle(.compound.textSecondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true) // Wraps rather than ends in «…» when the screen is tight.
    }
    
    private var refusedContent: some View {
        VStack(spacing: CompoundDesignTokens.space6X) {
            VStack(spacing: CompoundDesignTokens.space2X) {
                checkButton(title: UntranslatedL10n.screenAgeCheckAgain)
                
                Button { context.send(viewAction: .showSource) } label: {
                    Text(UntranslatedL10n.screenAgeCheckSourceTitle)
                        .foregroundStyle(.compound.textActionAccent)
                }
                .buttonStyle(.compound(.tertiary))
                .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.source)
            }
            
            if context.viewState.accounts.isEmpty {
                SpiralCard {
                    SpiralNoticeRow(title: UntranslatedL10n.screenAgeCheckSignIn) {
                        context.send(viewAction: .signIn)
                    }
                    .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.signIn)
                }
            } else {
                VStack(spacing: CompoundDesignTokens.space3X) {
                    SpiralNoticeAccountCards(context: context)
                    
                    Text(UntranslatedL10n.screenAgeCheckAccountKept)
                        .font(.compound.bodySM)
                        .foregroundStyle(.compound.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(.top, CompoundDesignTokens.space2X)
    }
    
    private var shareButtons: some View {
        VStack(spacing: CompoundDesignTokens.space2X) {
            checkButton(title: L10n.actionShare)
            
            if context.viewState.accounts.isEmpty {
                Button(UntranslatedL10n.screenAgeCheckSignIn) { context.send(viewAction: .signIn) }
                    .buttonStyle(.compound(.tertiary))
                    .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.signIn)
            } else {
                Button(UntranslatedL10n.screenAgeCheckDataAndAccount) { context.send(viewAction: .showAccounts) }
                    .buttonStyle(.compound(.tertiary))
                    .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.accounts)
            }
        }
    }
    
    private func checkButton(title: String) -> some View {
        Button { context.send(viewAction: .checkAgain) } label: {
            HStack(spacing: CompoundDesignTokens.space2X) {
                if context.viewState.isChecking {
                    ProgressView()
                }
                Text(title)
            }
        }
        .buttonStyle(.compound(.primary))
        .disabled(context.viewState.isChecking)
        .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.checkAgain)
    }
    
    /// As on the start screen: never in a store build.
    @ViewBuilder
    private var developerOptionsButton: some View {
        if context.viewState.showsDeveloperOptions {
            Button { context.send(viewAction: .developerOptions) } label: {
                CompoundIcon(\.code)
                    .foregroundStyle(.compound.iconSecondary)
                    .padding(CompoundDesignTokens.space3X)
            }
            .accessibilityLabel(L10n.commonDeveloperOptions)
            .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.developerOptions)
        }
    }
}

// MARK: - Previews

struct SpiralNoticeScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let account = SpiralNoticeAccount(userID: "@olena:spiral.md", name: "Olena Kovalenko", isReady: true)
    static let twoAccounts = [account, SpiralNoticeAccount(userID: "@studio:spiral.md", name: "Studio", isReady: true)]
    
    static let refusedViewModel = makeViewModel(.refused, accounts: [account])
    static let twoAccountsViewModel = makeViewModel(.refused, accounts: twoAccounts)
    static let noAccountViewModel = makeViewModel(.refused, accounts: [])
    static let shareViewModel = makeViewModel(.notShared, accounts: [account])
    static let shareNoAccountViewModel = makeViewModel(.notShared, accounts: [])
    
    static var previews: some View {
        SpiralNoticeScreen(context: refusedViewModel.context)
            .previewDisplayName("Refused")
        SpiralNoticeScreen(context: twoAccountsViewModel.context)
            .previewDisplayName("Refused, two accounts")
        SpiralNoticeScreen(context: noAccountViewModel.context)
            .previewDisplayName("Refused, no account")
        SpiralNoticeScreen(context: shareViewModel.context)
            .previewDisplayName("Share")
        SpiralNoticeScreen(context: shareNoAccountViewModel.context)
            .previewDisplayName("Share, no account")
    }
    
    static func makeViewModel(_ reason: SpiralAgeClosedReason, accounts: [SpiralNoticeAccount]) -> SpiralNoticeScreenViewModel {
        SpiralNoticeScreenViewModel(closedReasonPublisher: .init(reason),
                                    accountsPublisher: .init(accounts),
                                    supportURL: "mailto:support@spiral.md") { true }
    }
}
