//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SpiralComponents
import SpiralTokens
import SwiftUI

/// A person of Contacts: a tap opens their profile, the buttons at the end call them. The rows are as those of the calls beside
/// them (`CallsRowView`). To VoiceOver it is one element, with the calls as its actions.
struct ContactRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.redactionReasons) private var redactionReasons
    /// As `CompoundIcon` scales it.
    @ScaledMetric(relativeTo: .body) private var iconSize = CompoundIcon.Size.medium.value
    
    /// A button's target: 44 pt, and more once its icon has grown.
    private var buttonSize: CGFloat {
        max(CompoundDesignTokens.space11X, iconSize + CompoundDesignTokens.space3X)
    }
    
    /// From the last button's target to the screen's edge: its icon ends on the screen's margin.
    private var buttonsMargin: CGFloat {
        CompoundDesignTokens.space4X - (buttonSize - iconSize) / 2
    }
    
    let person: ContactPerson
    /// Their profile is the one open beside the list.
    var isOpen = false
    let mediaProvider: MediaProviderProtocol?
    let action: (ContactsScreenViewAction) -> Void
    
    var body: some View {
        content
            .overlay(alignment: .bottom) {
                CallsListDivider(isFaceShown: isAvatarShown)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([person.title, subtitle].compactMap(\.self).joined(separator: ", "))
            .accessibilityInputLabels([person.title])
            .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(L10n.screenBottomSheetManageRoomMemberMemberUserInfo)
            .accessibilityAction { action(.openProfile(userID: person.userID)) }
            .accessibilityActions {
                Button(L10n.actionVoiceCall) { call(isVoiceCall: true, byFinger: false) }
                Button(L10n.actionVideoCall) { call(isVoiceCall: false, byFinger: false) }
            }
            .accessibilityIdentifier(A11yIdentifiers.contactsScreen.row)
            .accessibilityHidden(redactionReasons.contains(.placeholder))
            .onAppear {
                // A picture that isn't known is asked for only in sight; the letter keeps its place.
                if person.avatarURL == nil { action(.seen(userID: person.userID)) }
            }
    }
    
    private var subtitle: String? {
        switch person.kind {
        case .assistant: UntranslatedL10n.screenProfileAgentKindAssistant
        case .agent: UntranslatedL10n.screenProfileAgentKindAgent
        case .person: person.name == nil ? nil : person.handle
        }
    }
    
    private var isAvatarShown: Bool {
        dynamicTypeSize < .accessibility3
    }
    
    /// At accessibility sizes the buttons go under the words, so that a name has the row's whole width.
    @ViewBuilder
    private var content: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                profile
                    .padding(.trailing, CompoundDesignTokens.space4X)
                buttons
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.vertical, CompoundDesignTokens.space2X)
            .background { openButton }
        } else {
            HStack(spacing: 0) {
                profile
                buttons
            }
            .background { openButton }
        }
    }
    
    /// Under the words and the space around them, so that the whole row but its buttons opens the profile.
    private var openButton: some View {
        Button { action(.openProfile(userID: person.userID)) } label: {
            Color.clear
                .contentShape(.rect)
        }
        .buttonStyle(CallsListRowButtonStyle())
    }
    
    private var profile: some View {
        HStack(spacing: 0) {
            CallsListMargin()
            
            if isAvatarShown {
                LoadableAvatarImage(url: person.avatarURL,
                                    name: person.name,
                                    contentID: person.userID,
                                    avatarSize: .custom(SpiralAvatarSize.medium),
                                    mediaProvider: mediaProvider)
                    .dynamicTypeSize(dynamicTypeSize < .accessibility1 ? dynamicTypeSize : .accessibility1)
                    .padding(.trailing, CallsListMetrics.faceSpacing)
            }
            
            VStack(alignment: .leading, spacing: CompoundDesignTokens.space0_5X) {
                name
                    .font(.compound.bodyLGSemibold)
                    .foregroundStyle(.compound.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.compound.bodyMD)
                        .foregroundStyle(.compound.textSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, CallsListMetrics.rowInset)
        .allowsHitTesting(false)
    }
    
    @ViewBuilder
    private var name: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text(person.title)
                .lineLimit(redactionReasons.contains(.placeholder) ? 1 : 4)
        } else {
            SpiralAgentNameLine(person.title)
        }
    }
    
    private var buttons: some View {
        HStack(spacing: 0) {
            callButton(\.voiceCall, isVoiceCall: true)
            callButton(\.videoCall, isVoiceCall: false)
        }
        .padding(.trailing, buttonsMargin)
    }
    
    private func callButton(_ icon: KeyPath<CompoundIcons, Image>, isVoiceCall: Bool) -> some View {
        Button { call(isVoiceCall: isVoiceCall, byFinger: true) } label: {
            Group {
                if redactionReasons.contains(.placeholder) {
                    // Redaction draws an icon as a square; these keep their place as circles.
                    Image(systemSymbol: .circleFill)
                        .resizable()
                        .foregroundStyle(.compound.textSecondary)
                        .frame(width: iconSize * 0.8, height: iconSize * 0.8)
                        .clipShape(.circle)
                } else {
                    CompoundIcon(icon)
                        .foregroundStyle(.compound.iconSecondary)
                }
            }
            .frame(width: buttonSize, height: buttonSize)
            .contentShape(.rect)
        }
        .buttonStyle(ContactCallButtonStyle())
    }
    
    private func call(isVoiceCall: Bool, byFinger: Bool) {
        action(.call(userID: person.userID, isVoiceCall: isVoiceCall, byFinger: byFinger))
    }
}

private struct ContactCallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.4 : 1)
    }
}

/// Rows on their way, at the size they will have.
struct ContactPlaceholderRows: View {
    let count: Int
    
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                ContactRowView(person: .placeholder(index), mediaProvider: nil) { _ in }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private extension ContactPerson {
    /// Digits that redaction draws as bars: never shown and never read.
    static func placeholder(_ index: Int) -> ContactPerson {
        let lengths = [(14, 9), (10, 7), (16, 10), (12, 8)][index % 4]
        return ContactPerson(userID: "@" + String(repeating: "0", count: lengths.1),
                             name: String(repeating: "0", count: lengths.0),
                             ownName: nil,
                             avatarURL: nil)
    }
}
