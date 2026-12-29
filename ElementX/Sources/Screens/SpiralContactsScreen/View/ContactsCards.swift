//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SpiralComponents
import SpiralTokens
import SwiftUI

/// What comes before the people of the phone book: one's own number, our words before the system's question, or the way to
/// Settings.
struct ContactsCardView: View {
    @State private var isPrivacyShown = false
    
    let card: ContactsCard
    let action: () -> Void
    
    var body: some View {
        switch card {
        case .addNumber:
            ContactsNote(icon: .number,
                         title: UntranslatedL10n.screenContactsAddNumberTitle,
                         texts: [UntranslatedL10n.screenContactsAddNumberMessage],
                         button: UntranslatedL10n.screenPhoneNumberAdd,
                         isPrimary: true,
                         action: action)
        case .findPeople:
            ContactsNote(icon: .phoneBook,
                         title: UntranslatedL10n.screenContactsFindTitle,
                         texts: [UntranslatedL10n.screenContactsFindMessage],
                         button: L10n.actionContinue,
                         isPrimary: true,
                         learnMore: { isPrivacyShown = true },
                         action: action)
                .sheet(isPresented: $isPrivacyShown) { ContactsPrivacySheet() }
        case .noAccess:
            ContactsNote(icon: .phoneBook,
                         title: UntranslatedL10n.screenContactsDeniedTitle,
                         texts: [UntranslatedL10n.screenContactsDeniedMessage],
                         button: UntranslatedL10n.screenNativeCallCameraDeniedSettings,
                         action: action)
        }
    }
}

/// A row among the people's, with a round glyph where they have a face: what is so, and the one thing to do about it.
struct ContactsNote: View {
    enum Icon {
        case number, phoneBook, invite, failure
    }
    
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    let icon: Icon
    let title: String
    var texts = [String]()
    let button: String
    /// The step the whole half waits for is a filled button; any other is a line of its own.
    var isPrimary = false
    /// What the button asked for goes on.
    var isWaiting = false
    /// Behind an ⓘ at the title's end: more of what is said here.
    var learnMore: (() -> Void)?
    let action: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space3X) {
            HStack(alignment: .top, spacing: 0) {
                CallsListMargin()
                
                // Where the faces go, for want of room, it goes too.
                if dynamicTypeSize < .accessibility3 {
                    glyph
                        .padding(.trailing, CallsListMetrics.faceSpacing)
                }
                
                words
            }
            
            if isPrimary {
                // From under the glyph: beside it, the sidebar has no room for the words of a button.
                HStack(spacing: 0) {
                    CallsListMargin()
                    Button(action: action) {
                        label
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.compound(.primary, size: .medium))
                }
            }
        }
        .disabled(isWaiting)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.trailing, CompoundDesignTokens.space4X)
        .padding(.vertical, CallsListMetrics.rowInset)
    }
    
    private var words: some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space1X) {
            HStack(alignment: .top, spacing: CompoundDesignTokens.space2X) {
                Text(title)
                    .font(.compound.bodyLGSemibold)
                    .foregroundStyle(.compound.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let learnMore { infoButton(learnMore) }
            }
            
            ForEach(texts, id: \.self) { text in
                Text(text)
                    .font(.compound.bodyMD)
                    .foregroundStyle(.compound.textSecondary)
            }
            
            if !isPrimary {
                Button(action: action) {
                    label
                        .font(.compound.bodyMDSemibold)
                        .frame(minHeight: CompoundDesignTokens.space11X)
                        .contentShape(.rect)
                }
                .buttonStyle(ContactsNoteLinkStyle())
                // The words stand closer to it than its target's edge.
                .padding(.vertical, -CompoundDesignTokens.space2X)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    /// On the line and in the grey of the calls' ⓘ. Its target is larger than its place, so that it moves no words.
    /// Its ink ends 2 pt inside its frame, that of the call buttons under it at theirs.
    private func infoButton(_ learnMore: @escaping () -> Void) -> some View {
        Button(action: learnMore) {
            CompoundIcon(\.info)
                .foregroundStyle(.compound.iconSecondary)
                .padding(CompoundDesignTokens.space3X)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.actionLearnMore)
        .padding(.leading, -CompoundDesignTokens.space3X)
        .padding([.vertical, .trailing], -(CompoundDesignTokens.space3X + 2))
    }
    
    /// Keeps its size while it waits.
    private var label: some View {
        Text(button)
            .fixedSize(horizontal: false, vertical: true) // On a second line rather than cut.
            .opacity(isWaiting ? 0 : 1)
            .overlay { if isWaiting { ProgressView() } }
    }
    
    private var glyph: some View {
        Group {
            switch icon {
            case .number: CompoundIcon(\.voiceCall)
            case .phoneBook: CompoundIcon(systemName: "person.crop.rectangle", label: "")
            case .invite: CompoundIcon(\.userAdd)
            case .failure: CompoundIcon(systemName: "exclamationmark", label: "")
            }
        }
        .foregroundStyle(.compound.iconAccentPrimary)
        .callsFacePlace()
        .background(.compound.bgAccentSelected, in: .circle)
        .accessibilityHidden(true)
    }
}

/// Compound's text link is black; this one stands among black words.
private struct ContactsNoteLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.compound.textActionAccent)
            .opacity(configuration.isPressed ? 0.4 : 1)
    }
}

/// What is sent of the contacts, and what never is.
struct ContactsPrivacySheet: View {
    @Environment(\.dismiss) private var dismiss
    
    @State private var barHeight: CGFloat = .zero
    @State private var contentHeight: CGFloat = .zero
    
    var body: some View {
        ElementNavigationStack {
            ScrollView {
                VStack(spacing: CompoundDesignTokens.space2X) {
                    Text(UntranslatedL10n.screenContactsFindTitle)
                        .font(.compound.headingMDBold)
                        .foregroundStyle(.compound.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(UntranslatedL10n.screenContactsFindPrivacy)
                        .font(.compound.bodyMD)
                        .foregroundStyle(.compound.textSecondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, CompoundDesignTokens.space6X)
                .padding(.top, CompoundDesignTokens.space2X)
                .padding(.bottom, CompoundDesignTokens.space6X)
                .readHeight($contentHeight)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { barHeight = $0 }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    ToolbarButton(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([contentHeight > 0 ? .height(barHeight + contentHeight) : .medium])
        .presentationDragIndicator(.hidden)
        .presentationBackground(.compound.bgCanvasDefault)
    }
}

/// «No contacts yet»; one's assistants may follow it.
struct ContactsEmptyView: View {
    let reason: ContactsEmpty
    let invite: () -> Void
    
    var body: some View {
        Group {
            switch reason {
            case .nobody:
                SpiralEmptyState(symbol: .person2,
                                 title: UntranslatedL10n.screenContactsEmptyTitle,
                                 message: UntranslatedL10n.screenContactsEmptyMessage,
                                 action: .init(UntranslatedL10n.screenInvitePeopleTitle, perform: invite))
            case .notKnown:
                // No title: it isn't known that there are none.
                ContentUnavailableView {
                    Image(systemSymbol: .person2)
                        .foregroundStyle(.compound.iconSecondary)
                } description: {
                    Text(UntranslatedL10n.screenContactsEmptyMessage)
                        .font(.compound.bodyMD)
                        .foregroundStyle(.compound.textSecondary)
                } actions: {
                    Button(UntranslatedL10n.screenInvitePeopleTitle, action: invite)
                        .buttonStyle(.compound(.primary, size: .medium))
                }
            }
        }
        .padding(.vertical, CompoundDesignTokens.space8X)
        .accessibilityIdentifier(A11yIdentifiers.contactsScreen.empty)
    }
}

/// Over the list while a chat is found or made: with a slow network that is half a minute, so there is a way out.
struct StartingChatView: View {
    let cancel: () -> Void
    
    var body: some View {
        VStack(spacing: CompoundDesignTokens.space3X) {
            ProgressView()
            Text(L10n.commonStartingChat)
                .font(.compound.bodyLG)
                .foregroundStyle(.compound.textPrimary)
                .multilineTextAlignment(.center)
            Button(L10n.actionCancel, role: .cancel, action: cancel)
                .buttonStyle(.compound(.tertiary, size: .medium))
        }
        .padding(CompoundDesignTokens.space4X)
        .frame(minWidth: 150)
        .background(.compound.bgSubtlePrimary, in: .rect(cornerRadius: SpiralRadius.block, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
        .padding(CompoundDesignTokens.space4X)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.black.opacity(0.1).ignoresSafeArea() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, cancel)
    }
}
