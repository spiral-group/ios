//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): see `SpiralNoticeScreenModels.swift`.

import Compound
import SpiralComponents
import SwiftUI

/// What an account can still do in a closed app: a card for each account, under its name when there are several.
struct SpiralNoticeAccountCards: View {
    let context: SpiralNoticeScreenViewModel.Context
    
    var body: some View {
        VStack(spacing: CompoundDesignTokens.space6X) {
            ForEach(context.viewState.accounts) { account in
                VStack(alignment: .leading, spacing: CompoundDesignTokens.space2X) {
                    if context.viewState.accounts.count > 1 {
                        Text(account.name)
                            .font(.compound.bodyMDSemibold)
                            .foregroundStyle(.compound.textPrimary)
                            .padding(.horizontal, CompoundDesignTokens.space4X)
                            .accessibilityAddTraits(.isHeader)
                    }
                    
                    SpiralCard {
                        SpiralNoticeRow(title: UntranslatedL10n.screenYourDataExportAccount, showsSeparator: true) {
                            context.send(viewAction: .exportData(userID: account.userID))
                        }
                        .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.export)
                        
                        SpiralNoticeRow(title: UntranslatedL10n.screenSignoutPreferenceItemSpiral, showsSeparator: true) {
                            context.send(viewAction: .signOut(userID: account.userID))
                        }
                        .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.signOut)
                        
                        SpiralNoticeRow(title: UntranslatedL10n.screenAgeCheckDeleteAccount, color: .compound.textCriticalPrimary) {
                            context.send(viewAction: .deleteAccount(userID: account.userID))
                        }
                        .accessibilityIdentifier(A11yIdentifiers.spiralNoticeScreen.deleteAccount)
                    }
                    .disabled(!account.isReady)
                }
            }
        }
    }
}

struct SpiralNoticeRow: View {
    let title: String
    var color: Color = .compound.textPrimary
    var showsSeparator = false
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            SpiralCardRow(showsSeparator: showsSeparator) {
                Text(title)
                    .font(.compound.bodyLG)
                    .foregroundStyle(color)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.spiralCardRow)
    }
}
