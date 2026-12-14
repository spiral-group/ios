//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import SwiftUI

/// A name on one line that, when it names an agent the platform's way («Olena Kovalenko · assistant»), gives way in the
/// owner's part and keeps the role whole: «Olena Kov… · assistant», never «Olena Kovalenko · assi…». Any other name is
/// one line cut at its end, as before. It takes the font and colour around it. The two parts read in the name's own
/// direction, not the screen's: a Latin name in an Arabic screen still reads «Olena · assistant», and an Arabic name in an
/// English screen keeps its role after it.
public struct SpiralAgentNameLine: View {
    private let name: String
    private let parts: (owner: String, role: String)?

    public init(_ name: String) {
        self.name = name
        parts = Self.parts(of: name)
    }

    public var body: some View {
        if let parts {
            AgentNameLayout {
                Text(parts.owner)
                    .lineLimit(1)
                    .agentNameSlot()
                // The dot is a text of its own: a text's leading spaces and dot go where the screen's language puts them,
                // so in an Arabic name they stood at the far end. It is the same both ways, so it is laid out left to
                // right: laid out right to left, its two spaces went to one side and the dot touched an Arabic name.
                Self.dot
                    .environment(\.layoutDirection, .leftToRight)
                    .agentNameSlot()
                Text(parts.role)
                    .lineLimit(1)
                    .agentNameSlot()
                // Never drawn: the least of the owner's name shown, a few letters and «…».
                Text(Self.leastOwner(parts.owner))
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                // The whole line cut at its end, for a place too narrow for the role and the least of the name.
                Text(name)
                    .lineLimit(1)
                    .agentNameSlot()
                // Never drawn: how wide the owner's name is where it is cut, so the dot follows its «…».
                Text(parts.owner)
                    .lineLimit(1)
                    .hidden()
            }
            .environment(\.layoutDirection, Self.layoutDirection(of: name))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
        } else {
            Text(name)
                .lineLimit(1)
        }
    }

    /// The dot between the owner's name and the role, as it is, never looked up as words: written as a literal it was a
    /// key for a translation, which the doubled pseudo-language drew as two dots («App Revi… ·  · assistant»).
    public static var dot: Text {
        Text(verbatim: "\u{00A0}·\u{00A0}")
    }

    /// How the line is laid out in `width`.
    public enum Arrangement: Equatable {
        /// The owner's name in `ownerWidth`, cut with «…» when it is less than the name's, then the dot and the role whole.
        case split(ownerWidth: CGFloat)
        /// The whole line cut at its end, as any other name.
        case whole
    }

    /// The role is kept whole and the owner's name gives way, down to a few letters and «…» (`leastOwnerWidth`); where
    /// even that doesn't fit, the whole line is cut at its end, as before the split. A name is never drawn in less than
    /// its «…»: a text given less shows a sliver of its first letter (dev walk review, 2026-12-07).
    ///
    /// The layout measures the line and decides again when it places it, from the width it measured: both go through
    /// `lineWidth`, one sum, and a width within half a point of it counts as it. Two sums of the same widths in another
    /// order differ in their last bit, and a strict comparison then cut a name that fits («Olena Kovalenk…») or turned
    /// the narrowest name with its role into the whole line (review, 2026-12-07).
    public static func arrangement(width: CGFloat?, ownerWidth: CGFloat, leastOwnerWidth: CGFloat, dotWidth: CGFloat,
                                   roleWidth: CGFloat) -> Arrangement {
        let leastWidth = min(leastOwnerWidth, ownerWidth)
        guard let width,
              width < lineWidth(ownerWidth: ownerWidth, dotWidth: dotWidth, roleWidth: roleWidth) - widthTolerance else {
            return .split(ownerWidth: ownerWidth)
        }
        guard width >= lineWidth(ownerWidth: leastWidth, dotWidth: dotWidth, roleWidth: roleWidth) - widthTolerance else {
            return .whole
        }
        return .split(ownerWidth: max(width - (dotWidth + roleWidth), leastWidth))
    }

    /// How wide the line is with the owner's name `ownerWidth` wide, the dot and the role: the one sum the layout measures
    /// the line with and decides from.
    public static func lineWidth(ownerWidth: CGFloat, dotWidth: CGFloat, roleWidth: CGFloat) -> CGFloat {
        ownerWidth + (dotWidth + roleWidth)
    }

    /// Less than any letter: a width this close to a sum is that sum.
    private static let widthTolerance: CGFloat = 0.5

    /// A few letters of the owner's name and «…»: as little of it as is shown.
    public static func leastOwner(_ owner: String) -> String {
        owner.count > leastOwnerLetters ? String(owner.prefix(leastOwnerLetters)) + "…" : owner
    }

    private static let leastOwnerLetters = 3

    /// The owner's part and the role, split at the last « · »; `nil` when there is no such split.
    public static func parts(of name: String) -> (owner: String, role: String)? {
        guard let dot = name.range(of: " · ", options: .backwards) ?? name.range(of: "\u{00A0}· ", options: .backwards) else {
            return nil
        }
        let owner = name[..<dot.lowerBound].trimmingCharacters(in: .whitespaces)
        let role = name[dot.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !owner.isEmpty, !role.isEmpty else { return nil }
        return (owner, role)
    }

    /// The direction the name's two parts are laid out in, whatever the screen's.
    public static func layoutDirection(of name: String) -> LayoutDirection {
        isRightToLeft(name) ? .rightToLeft : .leftToRight
    }

    /// Whether the name reads right to left: its first letter's script does (Hebrew, Arabic, Syriac, Thaana, N'Ko and the
    /// like), as a paragraph takes its direction from its first strong character. A name with no letter reads left to right.
    public static func isRightToLeft(_ name: String) -> Bool {
        guard let letter = name.unicodeScalars.first(where: \.properties.isAlphabetic) else { return false }
        switch letter.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
            return true
        default:
            return false
        }
    }
}

/// The owner's name, the dot and the role on one line as `SpiralAgentNameLine.arrangement` says; the subviews are the owner's
/// name, the dot, the role, the least of the owner's name, the whole line and the owner's name to measure. What isn't shown gets no room, and a slot with
/// no room draws nothing (`agentNameSlot`). It is mirrored in a right-to-left name as any layout is.
private struct AgentNameLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        switch arrangement(proposal.width, sizes) {
        case .split(let ownerWidth):
            return CGSize(width: SpiralAgentNameLine.lineWidth(ownerWidth: shownWidth(ofOwnerIn: ownerWidth, subviews),
                                                               dotWidth: sizes[1].width, roleWidth: sizes[2].width),
                          height: sizes[0...2].map(\.height).max() ?? 0)
        case .whole:
            return subviews[4].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        switch arrangement(placedWidth(bounds, proposal), sizes) {
        case .split(let ownerWidth):
            var x = bounds.minX
            for (index, width) in [(0, shownWidth(ofOwnerIn: ownerWidth, subviews)), (1, sizes[1].width), (2, sizes[2].width)] {
                subviews[index].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                                      proposal: ProposedViewSize(width: width, height: sizes[index].height))
                x += width
            }
            [3, 4, 5].forEach { hide(subviews[$0], in: bounds) }
        case .whole:
            subviews[4].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
            [0, 1, 2, 3, 5].forEach { hide(subviews[$0], in: bounds) }
        }
    }

    /// The text baselines are the shown text's, so a row that lines the name up with a time by its baseline still does.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline || guide == .lastTextBaseline else { return nil }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let shown = switch arrangement(placedWidth(bounds, proposal), sizes) {
        case .split(let ownerWidth):
            subviews[0].dimensions(in: ProposedViewSize(width: ownerWidth, height: sizes[0].height))
        case .whole:
            subviews[4].dimensions(in: ProposedViewSize(width: bounds.width, height: nil))
        }
        return bounds.midY - shown.height / 2 + shown[guide]
    }

    /// The width a placed line is arranged for: the width it was measured for, as `sizeThatFits` decided, or the room it
    /// was given when that is more. Its bounds alone are the width it measured itself at, which may be less.
    private func placedWidth(_ bounds: CGRect, _ proposal: ProposedViewSize) -> CGFloat {
        max(bounds.width, proposal.width ?? 0)
    }

    private func arrangement(_ width: CGFloat?, _ sizes: [CGSize]) -> SpiralAgentNameLine.Arrangement {
        SpiralAgentNameLine.arrangement(width: width, ownerWidth: sizes[0].width, leastOwnerWidth: sizes[3].width,
                                        dotWidth: sizes[1].width, roleWidth: sizes[2].width)
    }

    /// The owner's name cut to `width` is narrower than it by part of a letter: the dot follows what is drawn.
    private func shownWidth(ofOwnerIn width: CGFloat, _ subviews: Subviews) -> CGFloat {
        min(width, subviews[5].sizeThatFits(ProposedViewSize(width: width, height: nil)).width)
    }

    private func hide(_ subview: LayoutSubview, in bounds: CGRect) {
        subview.place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
    }
}

private extension View {
    /// A part of the line that takes exactly the width it's given, and draws nothing when given none: a text given less
    /// than it needs still draws a sliver of itself.
    func agentNameSlot() -> some View {
        frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipShape(AgentNameSlotShape())
    }
}

/// Its rect, with room above, below and a little to the sides for what a letter's marks reach past its line; nothing for a
/// rect with no width.
private nonisolated struct AgentNameSlotShape: Shape {
    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        return Path(rect.insetBy(dx: -2, dy: -rect.height))
    }
}
