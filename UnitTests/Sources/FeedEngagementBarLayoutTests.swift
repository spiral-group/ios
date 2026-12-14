//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SwiftUI
import Testing

/// The row under a post (stable UI, operator 2026-12-07). At regular text sizes a count keeps one digit's room, in the
/// locale's own digits, so a like, a comment or a share from 0 to 9 never moves the buttons after it; the empty likes'
/// slot likes. At accessibility sizes no room is kept, so a post with no counts stays one row. When the row stacks, only
/// the heart's target reaches into the margin, on the left or, right to left, on the right. The buttons sit one after
/// another, so a row of the same size is a row whose buttons stayed where they were.
@MainActor
struct FeedEngagementBarLayoutTests {
    /// The list's text column on a 393 pt phone, and a narrower one where the row is closer to wrapping.
    private static let widths = [317.0, 260.0]
    /// Room for a 44 pt target; a stacked row is three of them.
    private static let rowHeight = 44.0

    /// The largest regular size too: there a digit is wide enough that the like count's 32 pt minimum doesn't cover it.
    @Test("Likes from 0 to 9 leave the row's size as it was", arguments: [DynamicTypeSize.large, .xxxLarge])
    func likesKeepTheRow(dynamicTypeSize: DynamicTypeSize) {
        for width in Self.widths {
            let none = size(of: Self.engagement(likes: 0), width: width, dynamicTypeSize: dynamicTypeSize)
            for likes in [1, 9] {
                #expect(size(of: Self.engagement(likes: likes), width: width, dynamicTypeSize: dynamicTypeSize) == none,
                        "\(likes) likes at \(width) pt")
                #expect(size(of: Self.engagement(likes: likes, isLiked: true), width: width, dynamicTypeSize: dynamicTypeSize) == none,
                        "\(likes) likes, liked, at \(width) pt")
            }
        }
    }

    @Test("Comments and shares from 0 to 9 leave the row's size as it was", arguments: [DynamicTypeSize.large, .xxxLarge])
    func commentsAndSharesKeepTheRow(dynamicTypeSize: DynamicTypeSize) {
        for width in Self.widths {
            let none = size(of: Self.engagement(), width: width, dynamicTypeSize: dynamicTypeSize)
            for count in [1, 9] {
                #expect(size(of: Self.engagement(comments: count), width: width, dynamicTypeSize: dynamicTypeSize) == none,
                        "\(count) comments at \(width) pt")
                #expect(size(of: Self.engagement(shares: count), width: width, dynamicTypeSize: dynamicTypeSize) == none,
                        "\(count) shares at \(width) pt")
            }
        }
    }

    @Test("An empty count keeps the room of one of the locale's own digits",
          arguments: ["en-GB", "ar-EG"])
    func emptySlotKeepsOneDigit(localeIdentifier: String) {
        let locale = Locale(identifier: localeIdentifier)
        let empty = slotSize(count: 0, reservesDigit: true, locale: locale)
        #expect(empty.width > 0)
        for count in [1, 9] {
            #expect(slotSize(count: count, reservesDigit: true, locale: locale) == empty, "\(count) in \(localeIdentifier)")
        }
        #expect(slotSize(count: 0, reservesDigit: false, locale: locale).width == 0, "no room kept at accessibility sizes")
    }

    /// Burmese digits are not a Latin zero's width (Arabic-Indic ones happen to be), so a Latin placeholder fails here.
    /// Burmese digits also differ among themselves, so the 0 to 9 check above can't run in Burmese.
    @Test("An empty count's room is a zero in the locale's own digits")
    func emptySlotIsTheLocalesZero() {
        let locale = Locale(identifier: "my-MM")
        let localeZero = textSize(Text(0, format: .number), locale: locale).width
        #expect(localeZero != textSize(Text(verbatim: "0"), locale: locale).width, "the check can tell the two apart")
        #expect(slotSize(count: 0, reservesDigit: true, locale: locale).width == localeZero)
    }

    @Test("The likes' slot likes while empty and opens who liked once it counts")
    func likesSlotSendsOneAction() {
        #expect(FeedEngagementBar.likesSlotAction(likes: 0, showsLikers: true) == .like)
        #expect(FeedEngagementBar.likesSlotAction(likes: 0, showsLikers: false) == .like)
        #expect(FeedEngagementBar.likesSlotAction(likes: 3, showsLikers: true) == .openLikers)
        #expect(FeedEngagementBar.likesSlotAction(likes: 3, showsLikers: false) == .like)
    }

    @Test("At accessibility sizes no room is kept, so a post with no counts is one row",
          arguments: [DynamicTypeSize.accessibility3, .accessibility5])
    func accessibilitySizesKeepNoRoom(dynamicTypeSize: DynamicTypeSize) {
        let width = Self.widths[0]
        let none = size(of: Self.engagement(), width: width, dynamicTypeSize: dynamicTypeSize)
        #expect(none.height < 2 * Self.rowHeight, "no counts at \(width) pt is one row")
        // Wide enough for one row either way, so the widths compare.
        let wide = 600.0
        let liked = size(of: Self.engagement(likes: 1), width: wide, dynamicTypeSize: dynamicTypeSize)
        #expect(liked.width > size(of: Self.engagement(), width: wide, dynamicTypeSize: dynamicTypeSize).width,
                "the first like takes its room only when it comes")
    }

    @Test("Stacked, nothing but the heart's target reaches into the margin, in either direction",
          arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func stackedRowStaysInsideTheMargin(layoutDirection: LayoutDirection) throws {
        let margin = 40
        let barWidth = 180.0
        let engagement = Self.engagement(likes: 12, comments: 34, shares: 5)
        #expect(size(of: engagement, width: barWidth, dynamicTypeSize: .accessibility5).height >= 3 * Self.rowHeight,
                "the row stacks at this width")

        // The text's leading edge is `margin` in from the image's leading side: the left in LTR, the right in RTL.
        let renderer = ImageRenderer(content: FeedEngagementBar(engagement: engagement, canShare: true) { _ in }
            .padding(.leading, CGFloat(margin))
            .environment(\.dynamicTypeSize, .accessibility5)
            .environment(\.layoutDirection, layoutDirection))
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: barWidth + Double(margin), height: nil)
        let image = try #require(renderer.cgImage)
        let alpha = try #require(Self.alpha(of: image))

        let inkInMargin = alpha.rows.contains { row in
            let marginColumns = layoutDirection == .leftToRight ? row.prefix(margin) : row.suffix(margin)
            return marginColumns.contains { $0 > 0 }
        }
        #expect(!inkInMargin, "no glyph or count is drawn past the text's leading edge")
        let lowerHalf = alpha.rows.suffix(alpha.rows.count / 2)
        #expect(lowerHalf.contains { row in row.contains { $0 > 0 } }, "Comment and Share are drawn below the heart")
    }

    // MARK: - Helpers

    private func size(of engagement: FeedPostCardModel.Engagement, width: CGFloat,
                      dynamicTypeSize: DynamicTypeSize = .large) -> CGSize {
        let bar = FeedEngagementBar(engagement: engagement, canShare: true) { _ in }
            .environment(\.dynamicTypeSize, dynamicTypeSize)
        return UIHostingController(rootView: bar).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    private func slotSize(count: Int, reservesDigit: Bool, locale: Locale) -> CGSize {
        textSize(FeedCountSlot(count: count, reservesDigit: reservesDigit), locale: locale)
    }

    /// Sized as a count is drawn under a post.
    private func textSize(_ view: some View, locale: Locale) -> CGSize {
        let sized = view
            .monospacedDigit()
            .font(.compound.bodyMD)
            .environment(\.locale, locale)
        return UIHostingController(rootView: sized).sizeThatFits(in: CGSize(width: 300.0, height: CGFloat.greatestFiniteMagnitude))
    }

    private static func engagement(likes: Int = 0, isLiked: Bool = false, comments: Int = 0, shares: Int = 0) -> FeedPostCardModel.Engagement {
        FeedPostCardModel.Engagement(likes: likes, isLiked: isLiked, comments: comments, shares: shares,
                                     commentsEnabled: true, canHide: true, canReport: true)
    }

    /// The image's alpha, row by row.
    private static func alpha(of image: CGImage) -> (rows: [[UInt8]], width: Int)? {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let rows = (0..<height).map { y in (0..<width).map { x in pixels[(y * width + x) * 4 + 3] } }
        return (rows, width)
    }
}
