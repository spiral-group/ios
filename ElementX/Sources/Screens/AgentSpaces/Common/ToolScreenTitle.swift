//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SwiftUI

/// The chat-tools screens' title: what the screen is, and under it the chat or the agent it is about.
struct ToolScreenTitle: View {
    let title: String
    let subtitle: String?
    
    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.compound.bodyLGSemibold)
                .foregroundStyle(.compound.textPrimary)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.compound.bodySM)
                    .foregroundStyle(.compound.textSecondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The chat-tools screens' «The assistant is joining this chat…» with a spinner (1.0.4, operator 2026-12-07: a joining
/// line, not a skeleton), centred in `placeholders`: the loading state's own shapes, never drawn, so the line holds the
/// place the list will take and nothing moves when it comes.
struct AgentJoiningLine<Placeholders: View>: View {
    @ViewBuilder let placeholders: Placeholders
    
    var body: some View {
        placeholders
            .hidden()
            .accessibilityHidden(true)
            .overlay {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(UntranslatedL10n.screenAddToolAgentJoining)
                        .font(.compound.bodyMD)
                        .foregroundStyle(.compound.textSecondary)
                }
                .padding(ListRowPadding.insets)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(UntranslatedL10n.screenAddToolAgentJoining)
                .accessibilityIdentifier(A11yIdentifiers.addToolScreen.agentJoining)
            }
    }
}
