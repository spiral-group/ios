//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import SwiftUI

@Observable class NavigationRootCoordinator: CoordinatorProtocol, CustomStringConvertible {
    fileprivate var rootModule: NavigationModule? {
        didSet {
            if let oldValue {
                oldValue.tearDown()
            }
            
            if let rootModule {
                logPresentationChange("Set root", rootModule)
                rootModule.coordinator?.start()
            }
        }
    }
    
    /// The currently displayed coordinator
    var rootCoordinator: (any CoordinatorProtocol)? {
        rootModule?.coordinator
    }
    
    fileprivate var sheetModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove sheet", oldValue)
                oldValue.tearDown()
            }
            
            if let sheetModule {
                logPresentationChange("Set sheet", sheetModule)
                sheetModule.coordinator?.start()
            }
        }
    }
    
    // The currently presented sheet coordinator
    // Sheets will be presented through the NavigationSplitCoordinator if provided
    var sheetCoordinator: (any CoordinatorProtocol)? {
        sheetModule?.coordinator
    }
    
    fileprivate var fullScreenCoverModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove fullscreen cover", oldValue)
                oldValue.tearDown()
            }
            
            if let fullScreenCoverModule {
                logPresentationChange("Set fullscreen cover", fullScreenCoverModule)
                fullScreenCoverModule.coordinator?.start()
            }
        }
    }
    
    /// The currently presented fullscreen cover coordinator
    var fullScreenCoverCoordinator: (any CoordinatorProtocol)? {
        fullScreenCoverModule?.coordinator
    }
    
    fileprivate var overlayModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove overlay", oldValue)
                oldValue.tearDown()
            }
            
            if let overlayModule {
                logPresentationChange("Set overlay", overlayModule)
                overlayModule.coordinator?.start()
            }
        }
    }
    
    /// The currently displayed overlay coordinator
    var overlayCoordinator: (any CoordinatorProtocol)? {
        overlayModule?.coordinator
    }
    
    enum OverlayPresentationMode { case fullScreen, minimized }
    fileprivate var overlayPresentationMode: OverlayPresentationMode = .minimized
    
    fileprivate var isOverlayFullScreen: Bool {
        overlayModule?.coordinator != nil && overlayPresentationMode == .fullScreen
    }
    
    /// The lowest-level `AlertInfo`, directly available to the root of the app.
    var alertInfo: AlertInfo<UUID>?
    
    // AGENT-PLATFORM (1.0.3, operator 2026-11-23): drawn over the root and under everything the root presents, so
    // one screen stays up while the root changes beneath it (the sign-in's logo until onboarding covers the tabs).
    fileprivate var coverModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove cover", oldValue)
                oldValue.tearDown()
            }
            
            if let coverModule {
                logPresentationChange("Set cover", coverModule)
                coverModule.coordinator?.start()
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.3): the coordinator drawn over the root, see `coverModule`.
    var coverCoordinator: (any CoordinatorProtocol)? {
        coverModule?.coordinator
    }
    
    // AGENT-PLATFORM (1.0.4 cold start): the hand-off waiting to start, see `handOffLaunchScreen`.
    @ObservationIgnored private var pendingLaunchHandOff: Task<Void, Never>?
    
    // AGENT-PLATFORM (1.0.5, operator 2026-12-13): a slow cold start says «Loading» once, see `announceSlowLaunch`.
    /// How long the launch screen is up before VoiceOver hears «Loading»: Android's wait mark appears then too.
    static let slowLaunchDelay: Duration = .seconds(3)
    @ObservationIgnored private let launchClock: any Clock<Duration>
    @ObservationIgnored private let announce: (String) -> Void
    @ObservationIgnored private var pendingSlowLaunchAnnouncement: Task<Void, Never>?
    
    // AGENT-PLATFORM (1.0.4 cold start): the launch screen's logo, drawn over everything the root shows until the first
    // root comes; then it hands off to that root and goes.
    fileprivate var launchModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove launch screen", oldValue)
                oldValue.tearDown()
            }
            
            if let launchModule {
                logPresentationChange("Set launch screen", launchModule)
                launchModule.coordinator?.start()
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.4 cold start): the launch screen, see `launchModule`.
    var launchCoordinator: SplashScreenCoordinator? {
        launchModule?.coordinator as? SplashScreenCoordinator
    }
    
    /// AGENT-PLATFORM (1.0.4 cold start): where the launch screen's logo lands on the first root.
    let launchLogoLanding = LaunchLogoLanding()
    
    /// AGENT-PLATFORM (1.0.5): `launchClock` and `announce` are injected so a test moves a clock and hears what VoiceOver would.
    init(launchClock: any Clock<Duration> = ContinuousClock(),
         announce: @escaping (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }) {
        self.launchClock = launchClock
        self.announce = announce
    }
    
    /// Sets or replaces the presented coordinator
    /// - Parameter coordinator: the coordinator to display
    func setRootCoordinator(_ coordinator: (any CoordinatorProtocol)?, animated: Bool = true, dismissalCallback: (() -> Void)? = nil) {
        var transaction = Transaction()
        // AGENT-PLATFORM (1.0.3): under the cover nothing shows the change, and a crossfade still running when the
        // cover goes would show the old root again.
        // AGENT-PLATFORM (1.0.4 cold start): the first root shows at once under the launch screen, which then hands off.
        transaction.disablesAnimations = !animated || coverModule != nil || launchModule != nil
        
        withTransaction(transaction) {
            guard let coordinator else {
                rootModule = nil
                return
            }
            
            rootModule = NavigationModule(coordinator, dismissalCallback: dismissalCallback)
        }
        
        if coordinator != nil {
            handOffLaunchScreen() // AGENT-PLATFORM (1.0.4 cold start)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4 cold start): shows the launch screen over the root until a root is set, see `launchModule`.
    func setLaunchCoordinator(_ coordinator: SplashScreenCoordinator) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        
        withTransaction(transaction) {
            launchLogoLanding.isAwaitingLogo = true
            launchModule = NavigationModule(coordinator)
        }
        
        announceSlowLaunch(coordinator) // AGENT-PLATFORM (1.0.5)
    }
    
    /// AGENT-PLATFORM (1.0.3): sets or removes the coordinator drawn over the root, see `coverModule`.
    func setCoverCoordinator(_ coordinator: (any CoordinatorProtocol)?, animated: Bool = false) {
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            coverModule = coordinator.map { NavigationModule($0) }
        }
    }
    
    func setSheetCoordinator(_ coordinator: (any CoordinatorProtocol)?, animated: Bool = true, dismissalCallback: (() -> Void)? = nil) {
        guard let coordinator else {
            // AGENT-PLATFORM (1.0.5): a close honours `animated` too, so a call's ring can present in the same pass.
            var transaction = Transaction()
            transaction.disablesAnimations = !animated
            withTransaction(transaction) {
                sheetModule = nil
            }
            return
        }
        
        if sheetModule?.coordinator === coordinator {
            fatalError("Cannot use the same coordinator more than once")
        }
        
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            sheetModule = NavigationModule(coordinator, dismissalCallback: dismissalCallback)
        }
    }
    
    func setFullScreenCoverCoordinator(_ coordinator: (any CoordinatorProtocol)?, animated: Bool = true, dismissalCallback: (() -> Void)? = nil) {
        guard let coordinator else {
            // AGENT-PLATFORM (1.0.5): a close honours `animated` too, as the sheet's, so a call's ring can present in the same pass.
            var transaction = Transaction()
            transaction.disablesAnimations = !animated
            withTransaction(transaction) {
                fullScreenCoverModule = nil
            }
            return
        }
        
        if fullScreenCoverModule?.coordinator === coordinator {
            fatalError("Cannot use the same coordinator more than once")
        }
        
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            fullScreenCoverModule = NavigationModule(coordinator, dismissalCallback: dismissalCallback)
        }
    }
    
    /// Present an overlay on top of the root
    /// - Parameters:
    ///   - coordinator: the coordinator to display
    ///   - presentationMode: how the coordinator should be presented
    ///   - animated: whether the transition should be animated
    ///   - dismissalCallback: called when the overlay has been dismissed, programatically or otherwise
    func setOverlayCoordinator(_ coordinator: (any CoordinatorProtocol)?,
                               presentationMode: OverlayPresentationMode = .fullScreen,
                               animated: Bool = true,
                               dismissalCallback: (() -> Void)? = nil) {
        guard let coordinator else {
            overlayModule = nil
            return
        }
        
        if overlayModule?.coordinator === coordinator {
            fatalError("Cannot use the same coordinator more than once")
        }
        
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            overlayPresentationMode = presentationMode
            overlayModule = NavigationModule(coordinator, dismissalCallback: dismissalCallback)
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): `coordinator` is the root, with nothing of the root's own over it: no sheet (a share into the
    /// app, the choice of an account), no cover (the closed account's, a sign-in's logo) and no overlay full screen.
    /// Observable: what makes it false is read, and all of it while it is true.
    func isShowing(_ coordinator: any CoordinatorProtocol) -> Bool {
        rootCoordinator === coordinator && sheetCoordinator == nil && fullScreenCoverCoordinator == nil && coverCoordinator == nil && !isOverlayFullScreen
    }
    
    /// Updates the presentation of the overlay coordinator.
    /// - Parameters:
    ///   - mode: The type of presentation to use.
    ///   - animated: whether the transition should be animated
    func setOverlayPresentationMode(_ mode: OverlayPresentationMode, animated: Bool = true) {
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            overlayPresentationMode = mode
        }
    }
    
    // MARK: - CoordinatorProtocol
    
    func stop() {
        rootModule?.tearDown()
        sheetModule?.tearDown()
        fullScreenCoverModule?.tearDown()
        overlayModule?.tearDown()
    }
    
    func toPresentable() -> AnyView {
        AnyView(NavigationRootCoordinatorView(rootCoordinator: self))
    }
    
    // MARK: - CustomStringConvertible
    
    var description: String {
        if let rootCoordinator = rootModule?.coordinator {
            return "NavigationRootCoordinator(\(rootCoordinator)"
        } else {
            return "NavigationRootCoordinator(Empty)"
        }
    }
    
    // MARK: - Private
    
    /// AGENT-PLATFORM (1.0.4 cold start): once the first root has drawn under the logo and the main thread draws frames
    /// on time again (building the first root can hold it for a while, which would skip the animation), the logo hands
    /// off to it; then the launch screen goes, with the first root's logo shown in the same update.
    ///
    /// There is one pending hand-off: a root set before it starts restarts the wait for the newest root, and one set
    /// once it has started is revealed by it.
    private func handOffLaunchScreen() {
        guard let launchCoordinator, !launchCoordinator.isHandingOff else { return }
        
        // AGENT-PLATFORM (1.0.5): the real screen is on its way, so «Loading» would only talk over it.
        pendingSlowLaunchAnnouncement?.cancel()
        pendingSlowLaunchAnnouncement = nil
        pendingLaunchHandOff?.cancel()
        pendingLaunchHandOff = Task { [weak self] in
            await OnTimeFrames.wait(atMost: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await launchCoordinator.handOff()
            
            guard let self, self.launchCoordinator === launchCoordinator else { return }
            pendingLaunchHandOff = nil
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                launchLogoLanding.isAwaitingLogo = false
                launchModule = nil
            }
            Signposter.markLaunchMoment(.launchScreenGone) // AGENT-PLATFORM (1.0.5)
            // The content beneath was hidden from VoiceOver while the launch screen covered it.
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, operator 2026-12-13): the content is hidden from VoiceOver while the launch screen covers it,
    /// so a start slower than `slowLaunchDelay` says «Loading», once; focus still lands on the real screen with the hand-off's
    /// `.screenChanged`. A first root set sooner cancels it, even while its hand-off waits for frames.
    private func announceSlowLaunch(_ coordinator: SplashScreenCoordinator) {
        pendingSlowLaunchAnnouncement?.cancel()
        pendingSlowLaunchAnnouncement = Task { [weak self, launchClock = self.launchClock] in
            guard await (try? launchClock.sleep(for: Self.slowLaunchDelay)) != nil,
                  let self, launchCoordinator === coordinator, !coordinator.isHandingOff else { return }
            pendingSlowLaunchAnnouncement = nil
            announce(L10n.commonLoading)
        }
    }
    
    private func logPresentationChange(_ change: String, _ module: NavigationModule) {
        if let coordinator = module.coordinator {
            MXLog.info("\(self) \(change): \(coordinator)")
        }
    }
}

private struct NavigationRootCoordinatorView: View {
    @Bindable var rootCoordinator: NavigationRootCoordinator
    
    @State private var window: UIWindow?
    
    var body: some View {
        ZStack {
            rootCoordinator.rootModule?.coordinator?.toPresentable()
                .accessibilityHidden(rootCoordinator.coverModule != nil || rootCoordinator.launchModule != nil) // AGENT-PLATFORM (1.0.3, 1.0.4 cold start)
            
            // AGENT-PLATFORM (1.0.3): see `coverModule`.
            if let coverModule = rootCoordinator.coverModule {
                coverModule.coordinator?.toPresentable()
                    .id(coverModule.id)
                    .transition(.opacity)
                    .accessibilityHidden(rootCoordinator.launchModule != nil) // AGENT-PLATFORM (1.0.4 cold start)
            }
            
            // AGENT-PLATFORM (1.0.4 cold start): see `launchModule`.
            if let launchModule = rootCoordinator.launchModule {
                launchModule.coordinator?.toPresentable()
                    .id(launchModule.id)
                    .zIndex(1)
            }
        }
        .environment(rootCoordinator.launchLogoLanding) // AGENT-PLATFORM (1.0.4 cold start)
        .alert(item: $rootCoordinator.alertInfo)
        .animation(.elementDefault, value: rootCoordinator.rootModule)
        .animation(.elementDefault, value: rootCoordinator.coverModule) // AGENT-PLATFORM (1.0.3)
        .accessibilityHidden(rootCoordinator.isOverlayFullScreen)
        .introspect(.window, on: .supportedVersions) { window in
            guard self.window !== window else { return }
            DispatchQueue.main.async { self.window = window }
        }
        // The overlay is drawn over the root rather than presented, so a text field underneath
        // (e.g. the composer) would keep first responder and its keyboard would cover the overlay.
        .onChange(of: rootCoordinator.isOverlayFullScreen) { _, isFullScreen in
            if isFullScreen {
                window?.endEditing(true)
            }
        }
        .overlay {
            Group {
                if let coordinator = rootCoordinator.overlayModule?.coordinator {
                    coordinator.toPresentable()
                        .opacity(rootCoordinator.overlayPresentationMode == .minimized ? 0 : 1)
                        .transition(.opacity)
                }
            }
            .animation(.elementDefault, value: rootCoordinator.overlayPresentationMode)
            .animation(.elementDefault, value: rootCoordinator.overlayModule)
        }
        .sheet(item: $rootCoordinator.sheetModule) { module in
            module.coordinator?.toPresentable()
        }
        .fullScreenCover(item: $rootCoordinator.fullScreenCoverModule) { module in
            module.coordinator?.toPresentable()
        }
    }
}

/// AGENT-PLATFORM (1.0.4 cold start): waits for a few display frames drawn on time in a row, or `atMost`.
final class OnTimeFrames: NSObject {
    private static let framesInARow = 3
    
    private var displayLink: CADisplayLink?
    private var previousTimestamp: CFTimeInterval?
    private var onTimeCount = 0
    private var timeout: Task<Void, Never>?
    private var continuation: CheckedContinuation<Void, Never>?
    
    /// - Parameter countsFrames: whether frames are watched at all; off in tests, which then see the time limit alone.
    static func wait(atMost limit: Duration, countsFrames: Bool = true) async {
        let frames = OnTimeFrames()
        await withCheckedContinuation { continuation in
            frames.start(limit: limit, countsFrames: countsFrames, continuation: continuation)
        }
    }
    
    private func start(limit: Duration, countsFrames: Bool, continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
        // AGENT-PLATFORM (1.0.5): a timer of its own, since a display link doesn't tick without a display (an app
        // launched in the background), which left the wait, and the link, until the app came to the foreground.
        timeout = Task { // Holds the wait until it ends: nothing else may, without a display link.
            try? await Task.sleep(for: limit)
            self.finish()
        }
        guard countsFrames else { return }
        let displayLink = CADisplayLink(target: self, selector: #selector(tick))
        displayLink.add(to: .main, forMode: .common)
        self.displayLink = displayLink
    }
    
    private func finish() {
        displayLink?.invalidate()
        displayLink = nil
        timeout?.cancel()
        timeout = nil
        continuation?.resume()
        continuation = nil
    }
    
    @objc private func tick(_ displayLink: CADisplayLink) {
        let frameDuration = displayLink.targetTimestamp - displayLink.timestamp
        if let previousTimestamp, displayLink.timestamp - previousTimestamp <= frameDuration * 1.5 {
            onTimeCount += 1
        } else {
            onTimeCount = 0
        }
        previousTimestamp = displayLink.timestamp
        
        guard onTimeCount >= Self.framesInARow else { return }
        finish()
    }
}
