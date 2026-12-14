//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import SwiftUI

// AGENT-PLATFORM (1.0.4 cold start, operator 2026-12-12, «Так, лого + плавно»): the splash is the launch screen's logo,
// drawn over the first screen until it has handed off to it (`NavigationRootCoordinator.setLaunchCoordinator`).
@Observable
class SplashScreenCoordinator: CoordinatorProtocol {
    /// How long the logo takes to hand off to the first screen, in seconds.
    static let handOffDuration: TimeInterval = 0.3
    
    /// Whether the logo is handing off to the first screen.
    private(set) var isHandingOff = false
    
    /// Starts the hand-off and returns once it has played.
    func handOff() async {
        guard !isHandingOff else { return }
        isHandingOff = true
        // A frame more than the animation, which starts at the next frame.
        try? await Task.sleep(for: .seconds(Self.handOffDuration) + .milliseconds(20))
    }
    
    func toPresentable() -> AnyView {
        AnyView(SplashScreenCoordinatorView(coordinator: self))
    }
}

/// AGENT-PLATFORM (1.0.4 cold start): where the launch logo lands on the first screen, when that screen has a logo of
/// its own (`launchLogoLandingSpot()`: the start screen's brand, the placeholder's logo); a screen without one lets the
/// logo fade away in place.
@Observable
final class LaunchLogoLanding {
    /// The frame, in the window, of the first screen's logo.
    var frame: CGRect?
    /// Whether the launch logo is still on its way, so the first screen's logo stays hidden until it lands.
    var isAwaitingLogo = false
}

extension View {
    /// AGENT-PLATFORM (1.0.4 cold start): marks the logo the launch screen's logo lands in on a cold start, the tile
    /// itself (no shadow in its frame). It stays hidden until the launch logo has landed and replaced it; under Reduce
    /// Motion the launch logo fades in place, so it shows through.
    func launchLogoLandingSpot() -> some View {
        modifier(LaunchLogoLandingSpot())
    }
}

private struct LaunchLogoLandingSpot: ViewModifier {
    @Environment(LaunchLogoLanding.self) private var landing: LaunchLogoLanding?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    func body(content: Content) -> some View {
        content
            .opacity(!reduceMotion && landing?.isAwaitingLogo == true ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                guard let landing, landing.isAwaitingLogo else { return }
                landing.frame = frame
            }
            .onDisappear {
                guard let landing, landing.isAwaitingLogo else { return }
                landing.frame = nil
            }
    }
}

private struct SplashScreenCoordinatorView: View {
    let coordinator: SplashScreenCoordinator
    
    var body: some View {
        SplashScreen(isHandingOff: coordinator.isHandingOff)
            .environment(\.colorScheme, Self.systemColorScheme)
            .launchScreenStatusBar()
    }
    
    /// The system's appearance, which the system's launch screen follows whatever the app's own setting, the override
    /// the app's windows carry (`AppSettings.appAppearance`).
    private static var systemColorScheme: ColorScheme {
        UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }
}

/// The app's splash screen. This screen is shown after the LaunchScreen
/// until the app is ready to show the relevant coordinator. The design of
/// these 2 screens are matched.
struct SplashScreen: View {
    // AGENT-PLATFORM (1.0.4 cold start): the launch screen's canvas and logo, the same assets `UILaunchScreen` draws
    // (`target.yml`), the logo's edge and shadow baked into its image, so the first frame repeats the launch screen
    // exactly. Then the logo hands off: into the first screen's logo when it has one, otherwise it grows a little and
    // fades as the screen beneath shows through; under Reduce Motion it only fades.
    // The app draws it in the system's appearance, as the launch screen, and asks for the status bar's ink to match
    // (`SplashScreenCoordinatorView`); previews leave both to their variant.
    var isHandingOff = false
    
    @Environment(LaunchLogoLanding.self) private var landing: LaunchLogoLanding?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    /// Where the layer is on screen, so a landing spot outside it (a screen not shown) is left alone.
    @State private var layerFrame: CGRect = .zero
    
    /// The tile's side in the launch image, which leaves room around it for the shadow.
    private static let tileSide: CGFloat = 96
    
    var body: some View {
        GeometryReader { geometry in
            Image(asset: Asset.Images.launchLogo)
                .scaleEffect(logoScale)
                .opacity(logoOpacity)
                .position(logoCentre(in: geometry))
                .accessibilityHidden(true)
        }
        .background(Asset.Colors.backgroundColor.swiftUIColor.opacity(isHandingOff ? 0 : 1))
        .ignoresSafeArea()
        .allowsHitTesting(!isHandingOff)
        .animation(handOffAnimation, value: isHandingOff)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { layerFrame = $0 }
    }
    
    /// Where the logo moves into, unless Reduce Motion is on or the spot isn't on screen.
    private var landingFrame: CGRect? {
        guard !reduceMotion, let frame = landing?.frame, layerFrame.contains(frame) else { return nil }
        return frame
    }
    
    private var handOffAnimation: Animation {
        landingFrame == nil ? .easeOut(duration: SplashScreenCoordinator.handOffDuration) : .easeInOut(duration: SplashScreenCoordinator.handOffDuration)
    }
    
    private var logoScale: CGFloat {
        guard isHandingOff, !reduceMotion else { return 1 }
        guard let landingFrame else { return 1.15 }
        return landingFrame.width / Self.tileSide
    }
    
    private var logoOpacity: CGFloat {
        isHandingOff && landingFrame == nil ? 0 : 1
    }
    
    private func logoCentre(in geometry: GeometryProxy) -> CGPoint {
        // The system centres the launch image on the whole screen, safe area or not.
        guard isHandingOff, let landingFrame else {
            return CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        let origin = geometry.frame(in: .global).origin
        return CGPoint(x: landingFrame.midX - origin.x, y: landingFrame.midY - origin.y)
    }
}

// AGENT-PLATFORM (1.0.4 cold start): gated, so its references show the dark launch logo too.
struct SplashScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static var previews: some View {
        SplashScreen()
    }
}
