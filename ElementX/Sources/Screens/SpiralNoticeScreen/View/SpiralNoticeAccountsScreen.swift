//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): see `SpiralNoticeScreenModels.swift`.

import Compound
import MatrixRustSDK
import SwiftUI

struct SpiralNoticeAccountsScreen: View {
    let context: SpiralNoticeScreenViewModel.Context
    
    var body: some View {
        ScrollView {
            SpiralNoticeAccountCards(context: context)
                .readableFrame()
                .padding(.horizontal, CompoundDesignTokens.space6X)
                .padding(.vertical, CompoundDesignTokens.space4X)
        }
        .background(.compound.bgCanvasDefault)
        .navigationTitle(UntranslatedL10n.screenAgeCheckDataAndAccount)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Previews

struct SpiralNoticeAccountsScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let viewModel = SpiralNoticeScreen_Previews.makeViewModel(.notShared, accounts: SpiralNoticeScreen_Previews.twoAccounts)
    
    static var previews: some View {
        ElementNavigationStack {
            SpiralNoticeAccountsScreen(context: viewModel.context)
        }
    }
}
