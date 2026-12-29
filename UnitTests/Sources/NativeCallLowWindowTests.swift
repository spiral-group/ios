//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): an audio call in a low window (an iPhone held sideways, a short window on an iPad) shows how
// long it goes on, and that it is over. They used to lie under the dock until the person scrolled.
//

@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct NativeCallLowWindowTests {
    nonisolated struct Window: CustomTestStringConvertible {
        let testDescription: String
        let size: CGSize
        /// The notch's or the island's side and its twin, and the home indicator's.
        var sideInset: CGFloat = 0
        var bottomInset: CGFloat = 0
    }
    
    nonisolated static let lowWindows = [Window(testDescription: "iPhone 17 Pro sideways", size: .init(width: 874, height: 402), sideInset: 62, bottomInset: 21),
                                         Window(testDescription: "iPhone mini sideways", size: .init(width: 812, height: 375), sideInset: 50, bottomInset: 21),
                                         Window(testDescription: "iPhone SE sideways", size: .init(width: 667, height: 375)),
                                         Window(testDescription: "a quarter of an 11-inch iPad", size: .init(width: 597, height: 417))]
    nonisolated static let windows = lowWindows + [Window(testDescription: "iPad mini sideways", size: .init(width: 1133, height: 744), bottomInset: 20)]
    
    @Test("The timer is in sight, with the assistant's pill", arguments: windows)
    func timerIsInSight(window: Window) async throws {
        let viewModel = makeCallWithAnAssistant()
        let screen = try await show(viewModel, in: window)
        
        let timer = try screen.timer
        #expect(try timer.frame.maxY <= screen.dockTop, "the timer is under the dock")
        #expect(try timer.frame.maxY <= screen.pill(of: viewModel).frame.minY, "the timer is under the assistant's pill")
    }
    
    @Test("The timer is in sight with a call on hold too, whose pill has the header's row", arguments: windows)
    func timerIsInSightWithAHeldCall(window: Window) async throws {
        let viewModel = makeCallWithAnAssistant()
        // Held once the screen is up: the service's own word, nobody on hold, comes first.
        let screen = try await show(viewModel, in: window) { viewModel.state.heldCall = CallKitHeldCall(roomID: "!held:matrix.org", displayName: "Marta Illienko") }
        
        let held = try screen.element(UntranslatedL10n.a11yNativeCallSwapToHeldCall("Marta Illienko"))
        let timer = try screen.timer
        #expect(held.frame.maxY <= timer.frame.minY)
        #expect(try timer.frame.maxY <= screen.pill(of: viewModel).frame.minY, "the timer is under the assistant's pill")
        #expect(try !held.frame.intersects(screen.back.frame), "the held call is under the way back")
    }
    
    @Test("A group's name and timer are in sight", arguments: windows)
    func groupTimerIsInSight(window: Window) async throws {
        let viewModel = NativeCallScreen_Previews.makeAgentViewModel()
        viewModel.state.callConnectedAt = Self.connectedAt
        let screen = try await show(viewModel, in: window)
        
        let name = try screen.element("Design team")
        let timer = try screen.timer
        #expect(name.frame.minY >= 0)
        #expect(name.frame.maxY <= timer.frame.minY)
        #expect(try timer.frame.maxY <= screen.pill(of: viewModel).frame.minY, "the timer is under the assistants' pill")
        #expect(try !name.frame.intersects(screen.back.frame))
    }
    
    @Test("The timer is in sight on one's own assistant's page", arguments: windows)
    func assistantPageTimerIsInSight(window: Window) async throws {
        let viewModel = NativeCallScreen_Previews.makeAssistantCallViewModel()
        viewModel.state.callConnectedAt = Self.connectedAt
        let screen = try await show(viewModel, in: window)
        
        #expect(try screen.timer.frame.maxY <= screen.dockTop, "the timer is under the dock")
    }
    
    @Test("«Call ended» and how long it ran are in sight", arguments: windows)
    func endIsInSight(window: Window) async throws {
        let viewModel = NativeCallScreen_Previews.makeNoAgentViewModel()
        viewModel.state.participants = []
        viewModel.state.callState = .ended(status: "Call ended")
        viewModel.state.endedCallDuration = "4:12"
        let screen = try await show(viewModel, in: window)
        
        #expect(try screen.element("Call ended").frame.maxY <= screen.dockTop)
        #expect(try screen.element("4:12").frame.maxY <= screen.dockTop, "how long it ran is under the dock")
    }
    
    @Test("A long name, in the header's row, stays between its buttons", arguments: lowWindows)
    func longNameStaysBetweenTheButtons(window: Window) async throws {
        let name = "Мирослава Володимирівна Довгопрізвищенко-Коваленко"
        let viewModel = NativeCallScreen_Previews.makeTranslatingViewModel() // The translate button is there.
        viewModel.state.roomName = name
        viewModel.state.callConnectedAt = Self.connectedAt
        let screen = try await show(viewModel, in: window)
        let title = try screen.element(name)
        #expect(try title.frame.minX >= screen.back.frame.maxX, "the name is under the way back")
        let translate = try screen.element(UntranslatedL10n.screenNativeCallTranslateMenuTitle)
        #expect(title.frame.maxX <= translate.frame.minX, "the name is under the translate button")
    }
    
    // MARK: - Private
    
    private static var connectedAt: Date {
        Date().addingTimeInterval(-252)
    }
    
    private func makeCallWithAnAssistant() -> NativeCallScreenViewModel {
        let viewModel = NativeCallScreen_Previews.makeLimitStopViewModel()
        viewModel.state.agentCenter = NativeCallScreen_Previews.agentCenter() // The assistant's pill, without the limit's line.
        viewModel.state.callConnectedAt = Self.connectedAt
        return viewModel
    }
    
    private struct Element {
        let label: String
        let frame: CGRect
    }
    
    private struct Missing: Error {
        let label: String
        let labels: [String]
    }
    
    private struct Screen {
        let elements: [Element]
        
        var labels: [String] {
            elements.map(\.label)
        }
        
        var timer: Element {
            get throws {
                guard let timer = elements.first(where: { $0.label.contains("4:1") || $0.label.contains("4 minutes") }) else {
                    throw Missing(label: "the timer", labels: labels)
                }
                return timer
            }
        }
        
        var back: Element {
            get throws { try element(UntranslatedL10n.a11yNativeCallMinimize) }
        }
        
        var dockTop: CGFloat {
            get throws { try element(UntranslatedL10n.a11yNativeCallMuteMicrophone).frame.minY }
        }
        
        func pill(of viewModel: NativeCallScreenViewModel) throws -> Element {
            try element(NativeCallAgentPillContent(#require(viewModel.state.agentBlock)).accessibilityLabel)
        }
        
        func element(_ label: String) throws -> Element {
            guard let element = elements.first(where: { $0.label == label }) else { throw Missing(label: label, labels: labels) }
            return element
        }
    }
    
    /// The call's screen in the window; `change` is made once it is up, and waited for.
    private func show(_ viewModel: NativeCallScreenViewModel, in window: Window, change: (() -> Void)? = nil) async throws -> Screen {
        let host = UIHostingController(rootView: NativeCallScreen(context: viewModel.context, videoRenderer: nil))
        let uiWindow = UIWindow(frame: CGRect(origin: .zero, size: window.size))
        uiWindow.rootViewController = host
        Switches.setAutomation(true) // SwiftUI builds no tree when nobody would read it.
        defer { Switches.setAutomation(false) }
        uiWindow.makeKeyAndVisible()
        defer { uiWindow.isHidden = true }
        let insets = UIEdgeInsets(top: 0, left: window.sideInset, bottom: window.bottomInset, right: window.sideInset)
        
        var screen = Screen(elements: [])
        for _ in 0..<100 { // The tree is built on a later pass of the run loop.
            try await Task.sleep(for: .milliseconds(20))
            // The upright simulator's own insets come with a layout: replaced by those of the device the window stands for.
            let shown = host.view.safeAreaInsets
            guard shown == insets else {
                host.additionalSafeAreaInsets.top += insets.top - shown.top
                host.additionalSafeAreaInsets.left += insets.left - shown.left
                host.additionalSafeAreaInsets.bottom += insets.bottom - shown.bottom
                host.additionalSafeAreaInsets.right += insets.right - shown.right
                continue
            }
            screen = Screen(elements: Self.elements(in: uiWindow))
            if (try? screen.dockTop) != nil { break }
        }
        if let change {
            change()
            try await Task.sleep(for: .milliseconds(500)) // Past the layout's own animation.
            screen = Screen(elements: Self.elements(in: uiWindow))
        }
        #expect(host.view.safeAreaInsets == insets, "the window isn't the device's")
        return screen
    }
    
    private static func elements(in object: NSObject) -> [Element] {
        let own = object.accessibilityLabel.map { [Element(label: $0, frame: object.accessibilityFrame)] } ?? []
        let count = object.accessibilityElementCount()
        let children = count == NSNotFound ? [] : (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        let views = (object as? UIView)?.subviews ?? []
        return own + (children + views).flatMap(elements)
    }
}
