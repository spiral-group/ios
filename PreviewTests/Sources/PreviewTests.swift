//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
@testable import SnapshotTesting
@testable import Spiral
import SwiftUI
import Testing

struct PreviewTests {
    private struct SnapshotDevice {
        let name: String
        let device: String
    }
    
    private let simulatorDevice: String? = "iPhone14,6" // iPhone SE 3rd Generation
    private let requiredOSVersion = (major: 27, minor: 2)
    /// The key is the name we will give to the snapshot
    /// The value is the actual device that will be used to render the preview
    private let snapshotDevices: [SnapshotDevice] = [.init(name: "iPhone", device: "iPhone 17"),
                                                     .init(name: "iPad", device: "iPad")]
    private var recordMode: SnapshotTestingConfiguration.Record = .missing
    // AGENT-PLATFORM (Brief 0083 L1c): the OS of the run picks the lane, and the lane picks the references.
    private(set) var lane = SnapshotLane.current
    
    init() {
        // AGENT-PLATFORM (Brief 0083 L1c): upstream's previews run in the current lane only.
        self.init(lanes: [.current])
    }
    
    // AGENT-PLATFORM (Brief 0083 L1c): SpiralGatedPreviewTests also run in the pre-glass lane.
    init(lanes: [SnapshotLane]) {
        if ProcessInfo().environment["RECORD_FAILURES"].map(Bool.init) == true {
            recordMode = .failed
        }
        
        lane = checkEnvironments(lanes: lanes)
        UIView.setAnimationsEnabled(false)
        // AGENT-PLATFORM (1.0.3): a spinner renders still, one frame on every render.
        _ = SnapshotStillSpinners.installed
    }
    
    /// Check environments to avoid problems with snapshots on different devices or OS.
    private func checkEnvironments(lanes: [SnapshotLane]) -> SnapshotLane {
        if let simulatorDevice {
            let deviceModel = ProcessInfo().environment["SIMULATOR_MODEL_IDENTIFIER"]
            guard deviceModel?.contains(simulatorDevice) ?? false else {
                fatalError("\(deviceModel ?? "Unknown") is the wrong one. Switch to using \(simulatorDevice) for these tests.")
            }
        }
        
        // AGENT-PLATFORM (Brief 0083 L1c): each lane pins its own OS version.
        let osVersion = ProcessInfo().operatingSystemVersion
        guard let lane = SnapshotLane(osVersion: osVersion, requiredOSVersion: requiredOSVersion), lanes.contains(lane) else {
            let preGlass = SnapshotLane.preGlassOSVersion
            fatalError("Switch to iOS \(requiredOSVersion) for these tests. iOS \(preGlass.major).\(preGlass.minor), the pre-glass lane, runs SpiralGatedPreviewTests only.")
        }
        guard !snapshotDevices.isEmpty else {
            fatalError("Specify at least one snapshot device to test on.")
        }
        return lane
    }
    
    // MARK: - Snapshots
    
    func assertSnapshots(matching preview: _Preview,
                         step: Int,
                         variants: [SnapshotVariant] = [.standard], // AGENT-PLATFORM (Brief 0083 L1c)
                         testName: String = #function,
                         sourceLocation: SourceLocation = #_sourceLocation) async throws {
        var sanitizedSuiteName = String(testName.dropLast(2))
        sanitizedSuiteName = sanitizedSuiteName.prefix(1).lowercased() + sanitizedSuiteName.dropFirst()
        
        // AGENT-PLATFORM (1.0.4): an upstream preview Spiral doesn't touch renders on the iPhone in English only.
        let isUpstreamOnly = Self.upstreamOnlySuites.contains(sanitizedSuiteName)
        if isUpstreamOnly, localeCode == "pseudo" { return }
        
        let preferences = SnapshotPreferences()
        
        // AGENT-PLATFORM (1.0.4): with the environment every snapshot has (the pinned time among it): a navigation
        // stack's content takes the environment of the render before it, and this render comes right before the
        // snapshot, so without it a screen in a stack read the clock instead of `PreviewClock.now`.
        let preferenceReadingView = SnapshotVariant.standard.content(preview.content)
            .onPreferenceChange(SnapshotPrecisionPreferenceKey.self) { preferences.precision = $0 }
            .onPreferenceChange(SnapshotPerceptualPrecisionPreferenceKey.self) { preferences.perceptualPrecision = $0 }
            .onPreferenceChange(SnapshotFulfillmentPreferenceKey.self) { preferences.fulfillmentSource = $0?.source }
        
        // Render an image of the view in order to trigger the preference updates to occur.
        let imageRenderer = ImageRenderer(content: AnyView(preferenceReadingView))
        _ = imageRenderer.uiImage
        // AGENT-PLATFORM: empty the renderer inside a render pass before it is
        // released. On iOS 27, releasing an ImageRenderer whose content nests a
        // navigation stack below other views (RoomScreen's "Minimized call over
        // room") removes the content's appearance effects outside any update,
        // and SwiftUI stops the process with "no current update to enqueue
        // action to". Only once the snapshots are taken: emptying it earlier
        // drops the navigation bar from previews that wait for their state.
        defer {
            imageRenderer.content = AnyView(EmptyView())
            _ = imageRenderer.uiImage
        }
        
        switch preferences.fulfillmentSource {
        case .publisher(let publisher):
            let deferred = deferFulfillment(publisher) { $0 == true }
            try await deferred.fulfill()
        case .sequence(let sequence):
            let deferred = deferFulfillment(sequence) { $0 == true }
            try await deferred.fulfill()
        case .none:
            break
        }
        
        // AGENT-PLATFORM (1.0.4, operator 2026-11-28): in the pseudo-language the gated previews render light and at
        // AX3 only, where longer text can break a layout; dark and right to left are checked in English.
        let variants = lane == .current && localeCode == "pseudo" ? variants.filter { $0 != .dark && $0 != .rightToLeft } : variants
        
        for snapshotDevice in snapshotDevices where !isUpstreamOnly || snapshotDevice.name == "iPhone" {
            guard var device = PreviewDevice(rawValue: snapshotDevice.device).snapshotDevice() else {
                fatalError("Unknown device name: \(snapshotDevice.device)")
            }
            // Ignore specific device safe area (using the workaround value to fix rendering issues).
            device.safeArea = .one
            // Ignore specific device display scale
            let traits = UITraitCollection(displayScale: 2.0)
            
            var testName = ""
            if let displayName = preview.displayName {
                testName = "\(displayName)-\(snapshotDevice.name)-\(localeCode)"
            } else {
                testName = "\(snapshotDevice.name)-\(localeCode)-\(step)"
            }
            
            let isScreen = switch preview.layout {
            case .device: true
            default: false
            }
            // AGENT-PLATFORM (Brief 0083 L1c): a SpiralGatedPreview renders more variants than upstream's one.
            let rendersScreenTwice = isScreen && variants != [.standard] // AGENT-PLATFORM (Brief 0083)
            for variant in variants {
                // AGENT-PLATFORM (Brief 0083, F2): UIKit's text styles take the variant's text size while it renders.
                let failure = variant.withUIKitTextSize {
                    assertSnapshots(matching: variant.content(preview.content),
                                    name: testName + variant.nameSuffix,
                                    isScreen: isScreen,
                                    device: device,
                                    testName: sanitizedSuiteName,
                                    traits: variant.traits(traits),
                                    preferences: preferences,
                                    rendersTwice: rendersScreenTwice) // AGENT-PLATFORM (Brief 0083)
                }
                if let failure {
                    Issue.record(Comment(rawValue: failure), sourceLocation: sourceLocation)
                }
            }
            // AGENT-PLATFORM (Brief 0083): the test that runs next, in whatever order, inherits a standard render, as after upstream's.
            if rendersScreenTwice {
                snapshotStrategy(isScreen: true, device: device, traits: SnapshotVariant.standard.traits(traits), preferences: preferences)
                    .snapshot(SnapshotVariant.standard.content(preview.content))
                    .run { _ in }
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, «Faster snapshot runs», operator 2026-11-27): upstream's previews with nothing of Spiral's
    /// near them (no `AGENT-PLATFORM` marker and no Spiral copyright in their screen's folder). Upstream checks them on
    /// its own devices and languages; here the iPhone in English is enough to see a sync change them. Kept in step by
    /// `Tools/Scripts/upstream-only-previews.sh --check`: a screen Spiral starts touching leaves the list and records
    /// its iPad and pseudo-language references again.
    static let upstreamOnlySuites: Set<String> = [
        "accountInfoCardView", "accountPicker", "announcementView", "badgeLabel", "bugReportScreen",
        "chatsSpaceFilterCell", "chatsSpaceFiltersScreen", "copyTextButton", "imagePackScreen",
        "joinedMembersBadgeView", "linkNewDeviceScreen", "linkPreviewView", "liveLocationSheet", "loadableImage",
        "locationMarkerView", "locationPickerSheet", "locationSharingScreen", "manageAuthorizedSpacesScreen",
        "manageRoomMemberSheetView", "mapLibreStaticMapView", "pollFormScreen",
        "reportRoomScreen", "roomChangePermissionsScreen", "roomChangeRolesScreen",
        "roomChangeRolesScreenRow", "roomDirectorySearchCell", "roomDirectorySearchScreen",
        "roomImagePacksScreen", "roomRolesAndPermissionsScreen", "sFNumberedListView",
        "securityAndPrivacyScreen", "selectedItemsCarousel", "shimmerOverlay", "stackedAvatarsView",
        "staticLocationSheet", "toolbarButton", "userIndicatorModalView", "userIndicatorToastView", "userLocationCell",
        "userProfileCell", "verificationBadge", "visualListItem", "waveformCursorView"
    ]
    
    private var localeCode: String {
        if UserDefaults.standard.bool(forKey: "NSDoubleLocalizedStrings") {
            return "pseudo"
        }
        return languageCode + "-" + regionCode
    }
    
    private var languageCode: String {
        Locale.current.language.languageCode?.identifier ?? ""
    }
    
    private var regionCode: String {
        Locale.current.language.region?.identifier ?? ""
    }
    
    private func assertSnapshots(matching view: AnyView,
                                 name: String?,
                                 isScreen: Bool,
                                 device: ViewImageConfig,
                                 testName: String = #function,
                                 traits: UITraitCollection = .init(),
                                 preferences: SnapshotPreferences,
                                 rendersTwice: Bool = false) -> String? { // AGENT-PLATFORM (Brief 0083)
        let matchingView = isScreen ? AnyView(view) : AnyView(view
            .frame(width: device.size?.width)
            .fixedSize(horizontal: false, vertical: true))
        let strategy = snapshotStrategy(isScreen: isScreen, device: device, traits: traits, preferences: preferences) // AGENT-PLATFORM (Brief 0083)
        
        // AGENT-PLATFORM (1.0.4): the timeline's caches (TimelineCaches: the reserved sizes of a row's time and receipt,
        // the pool of message text views, the formatted times and Markdown) live as long as the process, so a row drew
        // with what the previous test had left there, on another device, at AX3 or right to left, and came out a little
        // wider or narrower than alone. Each render starts without them.
        TimelineCaches.purge()
        
        // AGENT-PLATFORM (Brief 0083): a navigation stack's content first shows the appearance, text size and direction
        // of the snapshot rendered before it, on iOS 18.6 and 27 alike, so a screen's Spiral variant is rendered once to
        // throw away. Upstream's references were recorded without that render, so its suite keeps rendering once.
        if rendersTwice {
            strategy.snapshot(matchingView).run { _ in }
        }
        let failure = withSnapshotTesting(record: recordMode) {
            verifySnapshot(of: matchingView,
                           as: strategy, // AGENT-PLATFORM (Brief 0083)
                           named: name,
                           snapshotDirectory: lane.snapshotDirectory, // AGENT-PLATFORM (Brief 0083 L1c)
                           testName: testName)
        }
        return failure
    }
    
    // AGENT-PLATFORM (Brief 0083): one strategy for a snapshot and the renders thrown away around it.
    private func snapshotStrategy(isScreen: Bool, device: ViewImageConfig, traits: UITraitCollection, preferences: SnapshotPreferences) -> Snapshotting<AnyView, UIImage> {
        .prefireImage(preferences: preferences, layout: isScreen ? .device(config: device) : .sizeThatFits, traits: traits)
    }
}

private class SnapshotPreferences: @unchecked Sendable {
    var precision: Float = 1
    var perceptualPrecision: Float = 1
    var fulfillmentSource: SnapshotFulfillmentPreferenceKey.Source?
}

// MARK: - SnapshotTesting + Extensions

private extension PreviewDevice {
    func snapshotDevice() -> ViewImageConfig? {
        switch rawValue {
        case "iPhone 17", "iPhone 16", "iPhone 15", "iPhone 14", "iPhone 13", "iPhone 12", "iPhone 11", "iPhone 10":
            return .iPhoneX
        case "iPhone 6", "iPhone 6s", "iPhone 7", "iPhone 8":
            return .iPhone8
        case "iPhone 6 Plus", "iPhone 6s Plus", "iPhone 8 Plus":
            return .iPhone8Plus
        case "iPhone SE (1st generation)", "iPhone SE (2nd generation)":
            return .iPhoneSe
        case "iPad":
            return .iPad10_2
        case "iPad Mini":
            return .iPadMini
        case "iPad Pro 11":
            return .iPadPro11
        case "iPad Pro 12.9":
            return .iPadPro12_9
        default: return nil
        }
    }
}

private extension Snapshotting where Value: SwiftUI.View, Format == UIImage {
    static func prefireImage(drawHierarchyInKeyWindow: Bool = false,
                             preferences: SnapshotPreferences,
                             layout: SwiftUISnapshotLayout = .sizeThatFits,
                             traits: UITraitCollection = .init()) -> Snapshotting {
        let config: ViewImageConfig
        
        switch layout {
        #if os(iOS) || os(tvOS)
        case let .device(config: deviceConfig):
            config = deviceConfig
        #endif
        case .sizeThatFits:
            // Make sure to use the workaround safe area insets.
            config = .init(safeArea: .one, size: nil, traits: traits)
        case let .fixed(width: width, height: height):
            let size = CGSize(width: width, height: height)
            // Make sure to use the workaround safe area insets.
            config = .init(safeArea: .one, size: size, traits: traits)
        }
        
        return SimplySnapshotting<UIImage>(pathExtension: "png", diffing: .prefireImage(preferences: preferences, scale: traits.displayScale))
            .asyncPullback { view in
                var config = config
                
                let controller: UIViewController
                
                if config.size != nil {
                    controller = UIHostingController(rootView: view)
                } else {
                    let hostingController = UIHostingController(rootView: view)
                    // iOS 27 applies the window's safe area when rendering, which sizeThatFits ignores, clipping the content.
                    hostingController.safeAreaRegions = []
                    
                    let maxSize = CGSize.zero
                    config.size = hostingController.sizeThatFits(in: maxSize)
                    
                    controller = hostingController
                }
                
                let sceneAttachingController = SceneAttachingViewController(child: controller)
                
                return snapshotView(config: config,
                                    drawHierarchyInKeyWindow: drawHierarchyInKeyWindow,
                                    traits: traits,
                                    view: sceneAttachingController.view,
                                    viewController: sceneAttachingController)
            }
    }
}

/// Temporary workaround: swift-snapshot-testing doesn't manage which scene its render window belongs to, and on iOS 27 a
/// navigation stack in a window without a scene reserves space for a large title it never shows. Drop this once
/// swift-snapshot-testing handles its window's scene.
private final class SceneAttachingViewController: UIViewController {
    private let child: UIViewController
    
    init(child: UIViewController) {
        self.child = child
        super.init(nibName: nil, bundle: nil)
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadView() {
        view = SceneAttachingView()
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }
}

private final class SceneAttachingView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        
        guard let window, window.windowScene == nil else { return }
        window.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
}

private extension Diffing where Value == UIImage {
    static func prefireImage(preferences: SnapshotPreferences, scale: CGFloat?) -> Diffing {
        lazy var originalDiffing = Diffing.image(precision: preferences.precision, perceptualPrecision: preferences.perceptualPrecision, scale: scale)
        // AGENT-PLATFORM (1.0.3): the new image is compared as its PNG decodes, as the reference is. swift-snapshot-testing's
        // perceptual fallback compares the in-memory render with colour management off, so a render that isn't in the
        // reference's colour space (as the key-window renders of 1.0.3 to 1.0.4 weren't, in Display P3) read every
        // accent-blue pixel as Delta E > 2 on that path.
        return .diff(toData: { originalDiffing.toData($0) },
                     fromData: { originalDiffing.fromData($0) },
                     diffV2: { reference, new in originalDiffing.diffV2(reference, new.decodedAsPNG ?? new) })
    }
}

private extension UIImage {
    /// The image as its PNG decodes, in the colour space a reference file is read in.
    var decodedAsPNG: UIImage? {
        pngData().flatMap { UIImage(data: $0, scale: scale) }
    }
}

private extension UIEdgeInsets {
    /// A custom inset that prevents the snapshotting library from rendering the
    /// origin at (10000, 10000) which breaks some of our views such as MessageText.
    static var one: UIEdgeInsets {
        UIEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
    }
}

