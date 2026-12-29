//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the start screen's words for an invitation that can't be used, in the place and the size of the
// banner of one that can, so that nothing jumps when the server's answer comes.
//

import Compound
import SpiralTokens
import SwiftUI

/// Says why the invitation can't be used and what to do, and is in nobody's way: signing in and signing up, where another one
/// is asked for, stay under it.
struct DeadInvitationNote: View {
    let invitation: DeadInvitation
    
    var body: some View {
        HStack(spacing: CompoundDesignTokens.space3X) {
            CompoundIcon(\.info, size: .medium, relativeTo: .compound.bodyMD)
                .foregroundStyle(.white)
                .scaledFrame(size: 40, relativeTo: .compound.bodyMD)
                .background(.white.opacity(0.2), in: Circle())
                .accessibilityHidden(true)
            
            Text(invitation.message)
                .font(.compound.bodyMD)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Beside the stories, which take what height there is, the last line was cut («Ask fo…»).
                .fixedSize(horizontal: false, vertical: true)
        }
        .startScreenCard()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(A11yIdentifiers.authenticationStartScreen.deadInvitation)
        .onAppear { AccessibilityNotification.Announcement(invitation.message).post() }
    }
}

extension DeadInvitation {
    /// The sign-in page's own words, letter for letter (identity-login, `invite.state.*`).
    var message: String {
        switch reason {
        case .expired: UntranslatedL10n.screenStartInvitationExpired
        case .usedUp: UntranslatedL10n.screenStartInvitationUsedUp
        case .unknown: UntranslatedL10n.screenStartInvitationUnknown
        }
    }
}

extension View {
    /// The blue's own deep end on the start screen, for what is said of an invitation: white at 0.16 over the blue left the
    /// card's white text at 3.1:1 to 3.4:1 in light, this gives 4.7:1 or more (operator, 2026-12-29). Android's is the same.
    func startScreenCard() -> some View {
        padding(.horizontal, CompoundDesignTokens.space4X)
            .padding(.vertical, CompoundDesignTokens.space3X)
            .background(Asset.Colors.onboardingBlueBottom.swiftUIColor, in: RoundedRectangle(cornerRadius: SpiralRadius.listCard, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: SpiralRadius.listCard, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
            }
    }
}

// MARK: - Previews

/// The start screen's own snapshots end above its buttons, where the note is.
struct DeadInvitationNote_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let viewModel = {
        let appSettings = AppSettings.volatile()
        appSettings.deadInvitation = .init(token: "Qz8Hf72Kd91", reason: .usedUp)
        return AuthenticationStartScreenViewModel(authenticationService: AuthenticationService.mock,
                                                  isAddingAccount: false,
                                                  appSettings: appSettings,
                                                  userIndicatorController: UserIndicatorControllerMock())
    }()
    
    static var previews: some View {
        VStack(spacing: CompoundDesignTokens.space3X) {
            ForEach(DeadInvitation.Reason.allCases, id: \.self) { reason in
                DeadInvitationNote(invitation: .init(token: "Qz8Hf72Kd91", reason: reason))
            }
        }
        .padding(CompoundDesignTokens.space5X)
        .background(.onboardingBlue)
        .previewLayout(.sizeThatFits)
        .previewDisplayName("Expired, used up, unknown")
        
        AuthenticationStartScreen(context: viewModel.context).buttons
            .padding(CompoundDesignTokens.space5X)
            .background(.onboardingBlue)
            .previewLayout(.sizeThatFits)
            .previewDisplayName("Over the start screen's buttons")
    }
}
