//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SwiftUI

// AGENT-PLATFORM (Brief 0083 L1c): keeps Spiral's gates running before any real
// screen opts in, so a gate that broke can't pass by having nothing to check.
// Nothing in the app shows it; only its preview is used, by the tests.

/// A stand-in screen for Spiral's gates, built from Compound tokens only.
struct SpiralGatesFixture: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Spiral's gates")
                .font(.compound.headingMDBold)
                .foregroundStyle(.compound.textPrimary)

            Text("Contrast and clipping audits, dark and large text snapshots, and the look of iOS 18.")
                .font(.compound.bodyMD)
                .foregroundStyle(.compound.textSecondary)

            // .secondary as recorded. A .primary label is 4.81:1 in dark since decision 306 (3.65:1 on #0A84FF before).
            Button("Continue") { }
                .buttonStyle(.compound(.secondary))
                .padding(.top, 8)
        }
        .padding(16)
        .background(.compound.bgCanvasDefault)
    }
}

/// The fixture as a whole screen, the way most of the reviewer path is laid out: a navigation
/// bar with a text button, and a primary button that is disabled until there is something to send.
struct SpiralGatesFixtureScreen: View {
    /// Adds what the gates must still fail beside what they exempt: faint text in the content, a
    /// glass-prominent confirm in the navigation bar, and in a toolbar white on #0A84FF (3.65:1) and a
    /// status in two colours of text, which the bars' pixels can't read as one. AccessibilityTests
    /// expect each of those to fail.
    var failsContrast = false

    private static let lowContrastBlue = Color(red: 10 / 255, green: 132 / 255, blue: 1)

    private static var twoColourStatus: AttributedString {
        var title = AttributedString("Spiral's gates: ")
        title.foregroundColor = .compound.textPrimary
        var subtitle = AttributedString("low contrast")
        subtitle.foregroundColor = .compound.textSecondary
        return title + subtitle
    }

    var body: some View {
        ElementNavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("A navigation bar's text button and a disabled primary button.")
                    .font(.compound.bodyMD)
                    .foregroundStyle(.compound.textSecondary)

                Button("Continue") { }
                    .buttonStyle(.compound(.primary))
                    .disabled(true)

                if failsContrast {
                    Text("Faint text that must fail")
                        .font(.compound.bodyMD)
                        .foregroundStyle(Color(uiColor: .systemGray5))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.compound.bgCanvasDefault)
            .navigationTitle("Spiral's gates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if failsContrast {
                        // Styled the way ArmTool's confirm is (decision 306), in a blue that fails. Its white is its own:
                        // the system's label was black in dark on iOS 27.0 and is white on 27.2.
                        Button { } label: {
                            Text("Save")
                                .backportProminentLabelColor(.white)
                        }
                        .backportButtonStyleGlassProminent(tint: Self.lowContrastBlue)
                    } else {
                        Button("Done") { }
                    }
                }

                if failsContrast {
                    ToolbarItem(placement: .bottomBar) {
                        // One element: a bar shows each `Text` of a stack, or of a button's label, as its own.
                        Text(Self.twoColourStatus)
                            .font(.compound.bodyMD)
                    }

                    ToolbarItem(placement: .bottomBar) {
                        Button { } label: {
                            Text("Send")
                                .font(.compound.bodyLGSemibold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(Self.lowContrastBlue, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Titles beside an avatar in the navigation bar, each one element as large as its capsule, as an assistant's header is. The
/// runner can't read such an element whole, so it reads it again without the avatar (`checkBarContrast`), and that second
/// reading must still fail a faint title as faint and one in two colours as unreadable.
struct SpiralGatesHeaderFixture: View {
    private static var twoColours: AttributedString {
        var first = AttributedString("Two ")
        first.foregroundColor = .compound.textPrimary
        var second = AttributedString("colours")
        second.foregroundColor = .compound.textCriticalPrimary
        return first + second
    }

    var body: some View {
        ElementNavigationStack {
            Color.compound.bgCanvasDefault
                .ignoresSafeArea()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        header(Text("Faint title").foregroundStyle(.compound.textPrimary.opacity(0.35)))
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        header(Text(Self.twoColours))
                    }
                }
        }
    }

    /// Built as `RoomHeaderView` builds its capsule, which is what makes the title's element as large as the capsule.
    private func header(_ title: some View) -> some View {
        HStack(spacing: 8) {
            Text("G")
                .font(.compound.bodyMDSemibold)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color(red: 76 / 255, green: 70 / 255, blue: 95 / 255), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            title
                .font(.compound.bodyMDSemibold)
                .lineLimit(1)
        }
        .fixedSize()
        .padding(6)
        .contentShape(.rect)
        .onTapGesture { }
        .accessibilityAddTraits(.isButton)
    }
}

/// What contrast triage K (the runner's reading of an element's own pixels) must not rescue: each is under 4.5:1, so
/// Apple's audit fails it and the runner must let the failure stand (review of the harness lane, 2026-11-14).
struct SpiralGatesPixelFixture: View {
    /// About 4:1 on the Mist where it sits (#DFEAFB light, #2649A0 dark).
    private static let mistText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 175 / 255, green: 175 / 255, blue: 175 / 255, alpha: 1)
            : UIColor(red: 113 / 255, green: 113 / 255, blue: 113 / 255, alpha: 1)
    })
    /// White on it is 4.05:1.
    private static let squareButtonFill = Color(red: 126 / 255, green: 126 / 255, blue: 126 / 255)
    /// On white, 3.55:1.
    private static let largeishText = Color(red: 136 / 255, green: 136 / 255, blue: 136 / 255)
    private static let faintFace = Color(red: 172 / 255, green: 172 / 255, blue: 172 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Small text straight on the Mist's gradient.
            Text("Small text on the Mist")
                .font(.compound.bodyMD)
                .foregroundStyle(Self.mistText)

            // A square button whose label is text, not a glyph: 4.5:1, not a graphic's 3:1.
            Button { } label: {
                Text("OK")
                    .font(.compound.bodyMDSemibold)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Self.squareButtonFill)
            }
            .buttonStyle(.plain)

            // 17 pt text with a glyph of its colour mid-line, parentheses and an accented capital, which take its ink past
            // 18 pt text's (the reader measures the middle 70 % of a line): still text, at 4.5:1.
            (Text("Seventeen ") + Text(Image(systemName: "rectangle.portrait.fill")).font(.system(size: 20)) + Text(" (Ї) points"))
                .font(.system(size: 17))
                .accessibilityLabel("Seventeen (Ї) points")
                .foregroundStyle(Self.largeishText)
                .padding(8)
                .background(Color.white)

            // One letter of 17 pt text, as wide as a letter gets: 16.7 by 20.3 pt, just under an avatar's size and no square,
            // so it needs text's 4.5:1 and not a monogram's 3:1.
            Text("W")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Self.largeishText)
                .padding(8)
                .background(Color.white)

            // A small face, 16 pt square: a graphic, whose letter still needs 3:1. White on it is 2.3:1.
            Text("J")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Self.faintFace, in: Circle())
                .accessibilityElement(children: .combine)

            // Disabled text that is no button's label: WCAG exempts an inactive control, not this.
            Text("Off, but no button")
                .font(.compound.bodyMD)
                .foregroundStyle(Self.largeishText)
                .padding(8)
                .background(Color.white)
                .disabled(true)

            // Information on a button that is off, as a pinned message that loads: not an action's label. Built as that one is, with
            // a hidden icon and a value, or the audit names the button instead of its text.
            Button { } label: {
                HStack(spacing: 8) {
                    CompoundIcon(\.pinSolid, size: .small, relativeTo: .compound.bodyMD)
                        .accessibilityHidden(true)
                    Text("Off, but it informs")
                        .font(.compound.bodyMD)
                        .foregroundStyle(Self.largeishText)
                }
                .padding(8)
                .background(Color.white)
            }
            .disabled(true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Off, but it informs")
            .accessibilityValue("1 of 2")
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .chatBackground()
    }
}

// MARK: - Previews

struct SpiralGatesFixture_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static var previews: some View {
        SpiralGatesFixture()
            .previewLayout(.sizeThatFits)
            .previewDisplayName("Fixture")

        SpiralGatesFixtureScreen()
            .previewDisplayName("Screen")

        SpiralGatesFixtureScreen(failsContrast: true)
            .previewDisplayName("Low contrast")

        SpiralGatesHeaderFixture()
            .previewDisplayName("Titles beside an avatar")

        SpiralGatesPixelFixture()
            .previewDisplayName("Pixels can't rescue")
    }
}
