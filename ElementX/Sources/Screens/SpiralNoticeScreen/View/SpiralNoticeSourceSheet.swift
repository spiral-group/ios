//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): see `SpiralNoticeScreenModels.swift`.

import Compound
import SwiftUI

/// «Where this comes from»: who gives the age range, and whom to write to. No steps to change an age: the laws forbid
/// suggesting it (age-signal-check.md § 12).
struct SpiralNoticeSourceSheet: View {
    let supportURL: URL?
    
    @State private var sheetHeight: CGFloat = .zero
    private let topPadding: CGFloat = 19
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CompoundDesignTokens.space2X) {
                Text(UntranslatedL10n.screenAgeCheckSourceTitle)
                    .font(.compound.headingSMSemibold)
                    .foregroundStyle(.compound.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                
                Text(message)
                    .font(.compound.bodyLG)
                    .foregroundStyle(.compound.textPrimary)
                    .tint(.compound.textActionAccent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(CompoundDesignTokens.space6X)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { sheetHeight = $0 + topPadding }
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(.top, topPadding)
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.visible)
        .presentationBackground(.compound.bgCanvasDefault)
    }
    
    /// The paragraph, with «Spiral Support», the same words in every language, opening a letter to it.
    private var message: AttributedString {
        var message = AttributedString(UntranslatedL10n.screenAgeCheckSourceMessage)
        if let supportURL, let range = message.range(of: "Spiral Support") {
            message[range].link = supportURL
        }
        return message
    }
}

// MARK: - Previews

struct SpiralNoticeSourceSheet_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static var previews: some View {
        SpiralNoticeSourceSheet(supportURL: "mailto:support@spiral.md")
    }
}
