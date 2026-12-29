//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): what the lists of the Calls tab share, its calls, its contacts and their search, with the list of who was invited. The measures are
// those of a Chats row (`HomeScreenRoomCell`), so that the tabs' lists stand on the same lines.
//

import Compound
import SpiralTokens
import SwiftUI

enum CallsListMetrics {
    /// Above and below a row's content.
    static let rowInset = CompoundDesignTokens.space3X
    /// Of a row at the text sizes at which the face decides it.
    static let rowHeight = SpiralAvatarSize.medium + 2 * rowInset
    /// From a face to its words.
    static let faceSpacing = CompoundDesignTokens.space3X
}

/// The column before the faces, where Chats has its unread dot: an outgoing call's arrow, and empty for all else. The arrow
/// only repeats the words of the line.
struct CallsListMargin: View {
    /// As the unread dot grows.
    @ScaledMetric(relativeTo: .subheadline) private var scaledSize = 10.0
    
    var isOutgoing = false
    
    var body: some View {
        ZStack {
            if isOutgoing {
                Image(systemSymbol: .arrowUpForward)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .foregroundStyle(.compound.iconSecondary)
            }
        }
        .frame(width: min(scaledSize, 14), height: min(scaledSize, 14))
        .padding(.leading, CompoundDesignTokens.space1_5X)
        .padding(.trailing, CompoundDesignTokens.space2X)
        .accessibilityHidden(true)
    }
}

/// Under a row, from its words to the screen's edge, as in Chats.
struct CallsListDivider: View {
    let isFaceShown: Bool
    
    var body: some View {
        // At its foot, or the arrow's column would lift the line off the row's.
        HStack(alignment: .bottom, spacing: 0) {
            CallsListMargin()
            if isFaceShown {
                Color.clear
                    .callsFacePlace()
                    .padding(.trailing, CallsListMetrics.faceSpacing)
            }
            Color.clear
                .rowDivider()
        }
        .frame(height: 0, alignment: .bottom)
    }
}

/// A row under the finger.
struct CallsListRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.compound.bgSubtleSecondary : .clear)
    }
}

/// The small grey heading over a group of rows, on the faces' line. The first of a screen says at its end that the app is
/// connecting: its place is there already, so nothing moves.
struct CallsListHeading<Title: View>: View {
    var isConnecting = false
    @ViewBuilder let title: Title
    
    var body: some View {
        HStack(spacing: 0) {
            CallsListMargin()
            title
                .layoutPriority(1)
            Spacer(minLength: CompoundDesignTokens.space2X)
            if isConnecting {
                CallsConnectingLabel()
                    .callsHeadingPlace()
                    .padding(.trailing, CompoundDesignTokens.space4X)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension CallsListHeading where Title == CallsHeadingText {
    init(_ title: String, isConnecting: Bool = false) {
        self.init(isConnecting: isConnecting) { CallsHeadingText(title: title) }
    }
}

struct CallsHeadingText: View {
    let title: String
    /// What the heading names leaves something out.
    var isFiltering = false
    
    var body: some View {
        Text(title)
            .font(.compound.bodyMDSemibold)
            .foregroundStyle(isFiltering ? .compound.textActionAccent : .compound.textSecondary)
            .callsHeadingPlace()
            .accessibilityAddTraits(.isHeader)
    }
}

/// As large as the faces are at the text size (`LoadableAvatarImage`).
private struct CallsFacePlace: ViewModifier {
    @ScaledMetric private var size = SpiralAvatarSize.medium
    
    func body(content: Content) -> some View {
        content.frame(width: size, height: size)
    }
}

extension View {
    /// The place of a face: what stands there instead of one is as wide, so that the words keep their line. It grows no
    /// further than the letters on the faces do.
    func callsFacePlace() -> some View {
        modifier(CallsFacePlace())
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    
    /// 44 pt at the default text size, of which the heading's menu takes a touch anywhere.
    func callsHeadingPlace() -> some View {
        padding(.top, CompoundDesignTokens.space5X)
            .padding(.bottom, CompoundDesignTokens.space1X)
    }
    
    /// Edge to edge, with rows as low as they draw themselves.
    func callsList() -> some View {
        listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 0)
    }
    
    /// A row of these lists draws its own margins, divider and background.
    /// - Parameter isOpen: What it is of is open beside the list: marked as Chats marks the open room.
    func callsListRow(isOpen: Bool = false) -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(isOpen ? Color.compound.bgSubtleSecondary : .compound.bgCanvasDefault)
    }
}

/// «Connecting…» with its spinner, or the spinner alone beside a heading that needs the width.
struct CallsConnectingLabel: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CompoundDesignTokens.space1_5X) {
                spinner
                Text(UntranslatedL10n.screenRoomHeaderConnecting)
                    .font(.compound.bodyMD)
                    .foregroundStyle(.compound.textSecondary)
                    .fixedSize()
            }
            spinner
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UntranslatedL10n.screenRoomHeaderConnecting)
    }
    
    /// Of no height, so that it doesn't make the heading's line taller than its words.
    private var spinner: some View {
        ProgressView()
            .controlSize(.small)
            .frame(height: 0)
    }
}

/// Under the rows: what is being done for more of them, or why nothing is.
struct CallsProgressLine: View {
    let title: String
    var isInProgress = true
    
    var body: some View {
        HStack(spacing: CompoundDesignTokens.space2X) {
            if isInProgress {
                ProgressView()
                    .controlSize(.small)
            }
            Text(title)
                .font(.compound.bodyMD)
                .foregroundStyle(.compound.textSecondary)
        }
        .padding(CompoundDesignTokens.space3X)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
