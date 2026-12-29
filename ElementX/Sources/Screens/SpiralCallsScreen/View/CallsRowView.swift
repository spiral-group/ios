//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SpiralComponents
import SpiralTokens
import SwiftUI

/// A row of the call history, as a Chats row: who, what came of the call and when; a tap calls back or opens the chat, ⓘ opens
/// the chat. Red is a missed call's name, green a call that goes; everything else is grey, as a tap calls back whatever it was.
/// To VoiceOver it is one element, with everything it does as its actions.
struct CallsRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.redactionReasons) private var redactionReasons
    /// The name's cap height, for the arrow to stand at its first line where there is no face, as Chats' dot does.
    @ScaledMetric(relativeTo: .body) private var nameCapHeight = 12.0
    /// ⓘ as `CompoundIcon` scales it.
    @ScaledMetric(relativeTo: .body) private var infoSize = CompoundIcon.Size.medium.value
    
    /// From ⓘ's frame to the screen's edge: its ink ends 2 pt further in, on the screen's margin.
    private static let infoMargin = 14.0
    
    let row: CallsScreenRow
    var isEditing = false
    let mediaProvider: MediaProviderProtocol?
    let action: (CallsScreenViewAction) -> Void
    
    var body: some View {
        content
            .overlay(alignment: .bottom) {
                CallsListDivider(isFaceShown: isAvatarShown)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
            .accessibilityInputLabels([row.title])
            .modifier(RowActions(row: row, isEditing: isEditing, action: action))
            .accessibilityIdentifier(A11yIdentifiers.callsScreen.row)
            .accessibilityHidden(redactionReasons.contains(.placeholder))
    }
    
    /// The words' side calls or opens; ⓘ lies over its end, a target from edge to edge of the row, a little over the time.
    @ViewBuilder
    private var content: some View {
        if isEditing {
            // The list's own selection takes the tap.
            label
                .padding(.trailing, CompoundDesignTokens.space4X)
        } else {
            Button { action(.tap(rowID: row.id)) } label: {
                label
                    .padding(.trailing, Self.infoMargin + infoSize + CompoundDesignTokens.space1X)
                    .contentShape(.rect)
            }
            .buttonStyle(CallsListRowButtonStyle())
            .overlay(alignment: .trailing) {
                Button { action(.openChat(rowID: row.id)) } label: {
                    info
                        .padding(.trailing, Self.infoMargin)
                        .frame(minWidth: CompoundDesignTokens.space11X, maxHeight: .infinity, alignment: .trailing)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    @ViewBuilder
    private var info: some View {
        if redactionReasons.contains(.placeholder) {
            // Redaction draws an icon as a square; this one keeps its circle and its place.
            Image(systemSymbol: .circleFill)
                .resizable()
                .foregroundStyle(.compound.textSecondary)
                .frame(width: infoSize * 0.8, height: infoSize * 0.8)
                .clipShape(.circle)
                .frame(width: infoSize, height: infoSize)
        } else {
            CompoundIcon(\.info)
                .foregroundStyle(.compound.iconSecondary)
        }
    }
    
    private var isAvatarShown: Bool {
        dynamicTypeSize < .accessibility3
    }
    
    /// The picture, the words and the time, each centred on the row. The time stands at its own width, beside ⓘ.
    private var label: some View {
        let arrowOffset = nameCapHeight / 2
        return HStack(alignment: isAvatarShown ? .center : .firstTextBaseline, spacing: 0) {
            // While calls are chosen the list's ticks stand before it.
            CallsListMargin(isOutgoing: row.isOutgoing && !isEditing)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + arrowOffset }
            
            if isAvatarShown {
                RoomAvatarImage(avatar: row.avatar,
                                avatarSize: .custom(SpiralAvatarSize.medium),
                                mediaProvider: mediaProvider)
                    .dynamicTypeSize(dynamicTypeSize < .accessibility1 ? dynamicTypeSize : .accessibility1)
                    .accessibilityHidden(true)
                    .padding(.trailing, CallsListMetrics.faceSpacing)
            }
            
            VStack(alignment: .leading, spacing: CompoundDesignTokens.space0_5X) {
                name
                line
                // At accessibility sizes it moves under the call, so that neither is cut, as in Chats.
                if dynamicTypeSize.isAccessibilitySize { time }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            
            if !dynamicTypeSize.isAccessibilitySize {
                time
                    .padding(.leading, CompoundDesignTokens.space2X)
            }
        }
        .padding(.vertical, CallsListMetrics.rowInset)
    }
    
    /// The name gives way first, an agent's in its owner's part; the count never does.
    private var name: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Text(row.title)
                    .lineLimit(3)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: CompoundDesignTokens.space1X) {
                    SpiralAgentNameLine(row.displayName)
                    if row.callIDs.count > 1 {
                        Text(row.countText)
                            .fixedSize()
                    }
                }
            }
        }
        .font(.compound.bodyLGSemibold)
        .foregroundStyle(nameColor)
    }
    
    private var nameColor: Color {
        row.isMissed ? .compound.textCriticalPrimary : .compound.textPrimary
    }
    
    private var time: some View {
        Text(row.time)
            .font(.compound.bodyMD)
            .foregroundStyle(.compound.textSecondary)
            .lineLimit(1)
            .fixedSize()
    }
    
    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: CompoundDesignTokens.space1X) {
            if let symbol {
                Image(systemName: symbol)
                    .imageScale(.small)
            }
            // The length is at its end: a narrow screen takes a second line for it, and the row grows.
            Text(row.line.words)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .font(.compound.bodyMD)
        .foregroundStyle(row.line.isRunning ? .compound.textSuccessPrimary : .compound.textSecondary)
    }
    
    /// Only where it says what the words don't: a call that goes is joined by voice or by video, and a video call calls back so.
    private var symbol: String? {
        if row.line.isRunning { row.line.symbol } else { row.isVoiceCall ? nil : "video" }
    }
    
    /// What VoiceOver may do with the row. «Delete» is the swipe's own, which the list offers by itself.
    private struct RowActions: ViewModifier {
        let row: CallsScreenRow
        let isEditing: Bool
        let action: (CallsScreenViewAction) -> Void
        
        func body(content: Content) -> some View {
            if isEditing {
                content
            } else {
                content
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(row.tap == .openChat ? UntranslatedL10n.screenAgentInRoomOpenChat : UntranslatedL10n.screenNativeCallTileCallBack)
                    .accessibilityAction { action(.activate(rowID: row.id)) }
                    .accessibilityActions {
                        if case .callBack(let isVoiceCall) = row.tap {
                            Button(isVoiceCall ? L10n.actionVoiceCall : L10n.actionVideoCall) { action(.activate(rowID: row.id)) }
                        }
                        Button(UntranslatedL10n.screenAgentInRoomOpenChat) { action(.openChat(rowID: row.id)) }
                    }
            }
        }
    }
}

/// Rows on their way, at the size they will have.
struct CallsPlaceholderRows: View {
    let count: Int
    
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                CallsRowView(row: .placeholder(index), mediaProvider: nil) { _ in }
            }
        }
        .fixedSize(horizontal: false, vertical: true) // Not stretched over the screen: the rows that come aren't.
    }
}

private extension CallsScreenRow {
    /// Digits that redaction draws as bars: never shown and never read.
    static func placeholder(_ index: Int) -> CallsScreenRow {
        let lengths = [(14, 18), (10, 22), (16, 14), (12, 20)][index % 4]
        return CallsScreenRow(id: "\(index)",
                              callIDs: [],
                              roomID: "",
                              name: String(repeating: "0", count: lengths.0),
                              avatar: .direct(id: "", name: nil, avatarURL: nil),
                              line: .init(words: String(repeating: "0", count: lengths.1), symbol: "phone", tone: .secondary, isRunning: false),
                              time: "0:00",
                              spokenTime: "",
                              isMissed: false,
                              isOutgoing: false,
                              isVoiceCall: true,
                              tap: .openChat,
                              canDelete: false,
                              spokenDetails: [])
    }
}
