//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SpiralTokens
import SwiftUI
import Testing

/// What the call's voice drawings look like on screen, read from their pixels: the ring round the avatar at every text
/// size, and the edge of the corner tile.
@MainActor
struct NativeCallEffectsDrawingTests {
    // MARK: - The ring and the avatar

    /// The avatar grows with the text; the ring rests round it at the same distance, never under it.
    @Test(arguments: [120, 168, 64] as [CGFloat], [DynamicTypeSize.large, .xLarge, .xxxLarge] as [DynamicTypeSize])
    func theRestingRingIsOutsideTheAvatarAtEveryTextSize(size: CGFloat, textSize: DynamicTypeSize) throws {
        let ring = NativeCallSpeakingRing(userID: "@mira:example.org") {
            NativeCallLetterAvatar(userID: "@mira:example.org", profile: nil, fallbackName: "Mira", size: size, mediaProvider: nil)
        }
        .padding(60)
        .background(Color.white)
        .dynamicTypeSize(textSize)

        let picture = try render(ring)
        // From the left edge along the middle: white, the ring's line, white again, the avatar.
        let row = (0..<picture.width).map { picture.isWhite(x: $0, y: picture.height / 2) }
        let ringStart = try #require(row.firstIndex(of: false))
        let ringEnd = try #require(row[ringStart...].firstIndex(of: true))
        let avatarStart = try #require(row[ringEnd...].firstIndex(of: false))

        #expect(CGFloat(ringEnd - ringStart) / picture.scale < 4, "a line, not the avatar")
        let gap = CGFloat(avatarStart - ringEnd) / picture.scale
        let drawnSize = CGFloat(picture.width) / picture.scale - 120
        let expected = 7 * min(1, drawnSize / 120)
        #expect(gap > expected - 2 && gap < expected, "\(gap) pt between the avatar and the ring")
    }

    // MARK: - The strip's room

    /// The strip lets a ring out past the room it lays out: across it by the ring's own reach, along it by half the gap to
    /// the next page, whose tiles stay unseen.
    @Test
    func theStripCutsARingOnlyBeyondItsReach() async throws {
        let strip = NativeCallTileStrip(items: [Item(id: 0)], minimumTileLength: 80, spacing: 8,
                                        crossInset: 12, crossReach: NativeCallAuraRing.reach) { _, _ in
            Color.clear
                .frame(height: 40)
                .overlay { Color.blue.padding(-100) }
        }
        .frame(width: 80)
        .frame(width: 200, height: 300)
        .background(Color.white)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 200, height: 300)
        window.rootViewController = UIHostingController(rootView: strip.ignoresSafeArea())
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))

        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let picture = try #require(Pixels(image))
        let row = (0..<picture.width).filter { picture.isBlue(x: $0, y: picture.height / 2) }
        let column = (0..<picture.height).filter { picture.isBlue(x: picture.width / 2, y: $0) }
        #expect(abs(CGFloat(row.count) / picture.scale - (80 + 8)) < 1)
        #expect(abs(CGFloat(column.count) / picture.scale - (40 + 2 * 12 + 2 * NativeCallAuraRing.reach)) < 1)
    }

    /// At every text size and width of a strip, the ring's loudest peak keeps to its tile and half the gap beside it. The usual
    /// size has the faces it had.
    @Test(arguments: [0.9, 1, 1.12, 1.24, 1.36] as [CGFloat], [300, 327, 345, 382, 700] as [CGFloat])
    func aStripFaceLeavesItsRingItsRoom(textScale: CGFloat, stripLength: CGFloat) {
        for minimum in stride(from: 76 * min(1, textScale), through: 76 * textScale * 1.1, by: 2) {
            let count = NativeCallTileStrip<Item, EmptyView>.tilesPerRow(length: stripLength, minimumTileLength: minimum, spacing: 8)
            let width = (stripLength - CGFloat(count - 1) * 8) / CGFloat(count)
            let size = NativeCallStripFace.faceSize(width: width, textScale: textScale)
            let drawn = size * textScale
            #expect(drawn / 2 + NativeCallAuraRing.reach(diameter: drawn) <= (width + 8) / 2 + 0.001)
            if textScale == 1 {
                #expect(size == min(64, width - 24))
            }
        }
    }

    private struct Item: Identifiable {
        let id: Int
    }

    // MARK: - The corner tile

    /// The still white outline is gone: a corner tile whose person speaks, before the edge has a voice to draw, looks like
    /// one whose person doesn't.
    @Test
    func theCornerTileHasNoWhiteOutline() throws {
        let speaking = try render(cornerTile(isSpeaking: true))
        let silent = try render(cornerTile(isSpeaking: false))
        #expect(speaking.bytes == silent.bytes)
    }

    /// The corner tile wears the group's living edge, inside its own rounded corner, for a picture and for the avatar of a
    /// camera that is off.
    @Test(arguments: [true, false])
    func theCornerTileWearsTheLivingEdge(hasPicture: Bool) async throws {
        let voice = Voice()
        let content = cornerTile(isSpeaking: true, hasPicture: hasPicture)
            .environment(\.nativeCallVoiceLevels, voice)
            .environment(\.scenePhase, .active)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 200, height: 300)
        window.rootViewController = UIHostingController(rootView: content.ignoresSafeArea())
        window.isHidden = false
        defer { window.isHidden = true }

        func accents() -> (inside: Int, outside: Int) {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            guard let picture = Pixels(image) else { return (0, 0) }
            // The tile sits in the bottom trailing corner, 16 pt in.
            let size = NativeCallDraggableTile<EmptyView>.tileSize
            let tile = CGRect(x: 200 - 16 - size.width, y: 300 - 16 - size.height, width: size.width, height: size.height)
            let outline = RoundedRectangle(cornerRadius: SpiralRadius.bubble, style: .continuous).path(in: tile.insetBy(dx: -0.5, dy: -0.5))
            var counts = (inside: 0, outside: 0)
            for y in 0..<picture.height {
                for x in 0..<picture.width where picture.isBlue(x: x, y: y) {
                    let point = CGPoint(x: (CGFloat(x) + 0.5) / picture.scale, y: (CGFloat(y) + 0.5) / picture.scale)
                    if outline.contains(point) {
                        counts.inside += 1
                    } else {
                        counts.outside += 1
                    }
                }
            }
            return counts
        }

        try await Task.sleep(for: .milliseconds(300))
        #expect(accents().inside == 0, "silent: nothing is drawn")

        voice.level = 0.1
        var best = (inside: 0, outside: 0)
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            let now = accents()
            best = (max(best.inside, now.inside), max(best.outside, now.outside))
        }
        #expect(best.inside > 500, "the edge is drawn while the person speaks")
        #expect(best.outside == 0, "and stays inside the tile's rounded corner")
    }

    // MARK: - Helpers

    private final class Voice: NativeCallVoiceLevelReading {
        var level = 0.0

        func voiceLevel(forUserID userID: String) -> Double {
            level
        }

        var loudestVoiceLevel: Double {
            level
        }
    }

    /// A plain grey picture: nothing blue and nothing white in it.
    private final class Renderer: NativeCallVideoRendering {
        func videoView(for source: NativeCallVideoSource) -> AnyView? {
            AnyView(Color(white: 0.5))
        }

        func canRenderPictureInPictureVideo(for source: NativeCallVideoSource) -> Bool {
            false
        }

        func pictureInPictureVideoView(for source: NativeCallVideoSource, onDrawingChange: @escaping (Bool) -> Void) -> UIView? {
            nil
        }

        func tearDownPictureInPictureVideoView(_ view: UIView) { }
    }

    private func cornerTile(isSpeaking: Bool, hasPicture: Bool = true) -> some View {
        let person = NativeCallScreen_Previews.participant("@mira:example.org", isSpeaking: isSpeaking)
        let tile = NativeCallVideoTile(participant: person, source: hasPicture ? NativeCallScreen_Previews.videoSource(frame: 0) : nil)
        return NativeCallDraggableTile(tile: tile, renderer: Renderer(), displayName: "Mira", corner: .constant(.bottomTrailing), onSwap: nil)
            .frame(width: 200, height: 300)
            .background(Color(white: 0.5))
            .environment(\.colorScheme, .dark)
    }

    private func render(_ view: some View) throws -> Pixels {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let image = try #require(renderer.uiImage)
        return try #require(Pixels(image))
    }

    /// A picture's pixels as sRGB bytes.
    private struct Pixels {
        let width: Int
        let height: Int
        let scale: CGFloat
        let bytes: [UInt8]

        init?(_ image: UIImage) {
            guard let picture = image.cgImage else { return nil }
            width = picture.width
            height = picture.height
            scale = image.scale
            var bytes = [UInt8](repeating: 0, count: picture.width * picture.height * 4)
            let isDrawn = bytes.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: picture.width, height: picture.height, bitsPerComponent: 8,
                                              bytesPerRow: picture.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
                return true
            }
            guard isDrawn else { return nil }
            self.bytes = bytes
        }

        func isWhite(x: Int, y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return bytes[offset] > 250 && bytes[offset + 1] > 250 && bytes[offset + 2] > 250
        }

        /// Clearly the accent, not the avatar's grey-blue field.
        func isBlue(x: Int, y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return Int(bytes[offset + 2]) - Int(bytes[offset]) > 100
        }
    }
}
