//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct RoomHeaderTypingTests {
    private let online = UserPresence(userID: "@u:x", state: .online, lastActiveAgo: 2, currentlyActive: true, receivedAt: .now)
    
    @Test
    func nobodyTypingLeavesTheStatusAlone() {
        #expect(RoomHeaderView.Typing(members: [], isDM: true).text == nil)
        #expect(RoomHeaderView.Typing(members: [], isDM: false).text == nil)
    }
    
    @Test
    func aDMDoesNotRepeatTheNameInTheTitle() {
        #expect(RoomHeaderView.Typing(members: ["Alice"], isDM: true).text == "typing…")
    }
    
    @Test
    func aGroupSaysWhoIsTyping() {
        #expect(RoomHeaderView.Typing(members: ["Alice"]).text == "Alice is typing…")
        #expect(RoomHeaderView.Typing(members: ["Alice", "Bob"]).text == "Alice and Bob are typing…")
        #expect(RoomHeaderView.Typing(members: ["Alice", "Bob", "Charlie"]).text == "Alice, Bob and 1 other are typing…")
        #expect(RoomHeaderView.Typing(members: ["Alice", "Bob", "Charlie", "Dan"]).text == "Alice, Bob and 2 others are typing…")
    }
    
    @Test
    func aDMWithTwoPeopleTypingNamesThem() {
        #expect(RoomHeaderView.Typing(members: ["Alice", "Bob"], isDM: true).text == "Alice and Bob are typing…")
    }
    
    // AGENT-PLATFORM (operator 2026-12-12, variant A): the capsule leads and hugs what it says, so what's typed may widen
    // it, never narrow it, and never past the room it has. Where a status line shows, what's typed takes its place.
    @Test(arguments: [("Lunch", false), ("Design team", false), ("Weekend trip with everybody", false), ("Bo", true), ("Helena Ortiz", true)])
    func typingNeverNarrowsTheHeader(roomName: String, isDM: Bool) {
        let presence = isDM ? online : nil
        let members = ["Alice with her very long display name", "Bob", "Charlie", "Dan"]
        
        let atRest = size(roomName: roomName, presence: presence, typing: .init(members: [], isDM: isDM))
        let typing = size(roomName: roomName, presence: presence, typing: .init(members: members, isDM: isDM))
        
        #expect(typing.width >= atRest.width)
        #expect(typing.width <= Self.room)
        if isDM {
            #expect(typing.height == atRest.height)
        }
    }
    
    @Test
    func aShortRoomNameHugsItsCapsule() {
        let atRest = size(roomName: "Lunch", presence: nil, typing: .init(members: [])).width
        let withoutTyping = size(roomName: "Lunch", presence: nil, typing: nil).width
        
        #expect(atRest == withoutTyping)
    }
    
    @Test
    func typingWidensAShortRoomNamesCapsuleToWhatsTyped() {
        let atRest = size(roomName: "Lunch", presence: nil, typing: .init(members: [])).width
        let typing = size(roomName: "Lunch", presence: nil, typing: .init(members: ["Alexander"])).width
        
        #expect(typing > atRest)
    }
    
    @Test
    func theHeaderHearsWhatTheRoomSays() async throws {
        let viewModels = RoomScreenTimeline_Previews.makeViewModels(name: "Weekend trip", items: [], typingMembers: ["Jacob"])
        
        let deferred = deferFulfillment(viewModels.timeline.context.$viewState) { $0.headerTyping.text == "Jacob is typing…" }
        try await deferred.fulfill()
    }
    
    // MARK: - A group's member count (question 392)
    
    // AGENT-PLATFORM (1.0.4, lane AZ): an agent the room's member hint doesn't name counts.
    @Test("A group counts its joined members, an unhinted agent too")
    func aGroupCountsItsJoinedMembers() {
        let agent = RoomMemberProxyMock(with: .init(userID: "@assistant-alex:spiral.md", membership: .join))
        let invited = RoomMemberProxyMock(with: .init(userID: "@mira:spiral.md", displayName: "Mira Testova", membership: .invite))
        let viewModel = RoomScreenViewModel.mock(roomProxyMock: JoinedRoomProxyMock(.init(members: [.mockMe, .mockAlice, .mockBob, agent, invited])))
        
        #expect(viewModel.state.memberCount == 4)
        #expect(viewModel.state.headerSubtitle == "4 Members")
    }
    
    // AGENT-PLATFORM (1.0.4, lane AZ)
    @Test("A group's count leaves out the agents its member hint names")
    func aGroupLeavesOutHintedAgents() {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", membership: .join, isServiceMember: true))
        let agent = RoomMemberProxyMock(with: .init(userID: "@agent-acme-1:matrix.org", membership: .join, isServiceMember: true))
        let viewModel = RoomScreenViewModel.mock(roomProxyMock: JoinedRoomProxyMock(.init(members: [.mockMe, .mockAlice, assistant, agent])))
        
        #expect(viewModel.state.memberCount == 2)
        #expect(viewModel.state.headerSubtitle == "2 Members")
    }
    
    // AGENT-PLATFORM (1.0.4, lane AZ)
    @Test("The count follows the room info once the agent's hint arrives")
    func theCountFollowsTheHint() async throws {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", membership: .join))
        let roomProxy = JoinedRoomProxyMock(.init(members: [.mockMe, .mockAlice, .mockBob, assistant]))
        let roomInfo = RoomInfoProxyMock(JoinedRoomProxyMockConfiguration(members: [.mockMe, .mockAlice, .mockBob, assistant]))
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(roomInfo)
        roomProxy.infoPublisher = infoSubject.asCurrentValuePublisher()
        let viewModel = RoomScreenViewModel.mock(roomProxyMock: roomProxy)
        #expect(viewModel.state.memberCount == 4)
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.memberCount == 3 }
        let hinted = RoomInfoProxyMock(JoinedRoomProxyMockConfiguration(members: [.mockMe, .mockAlice, .mockBob, assistant]))
        hinted.activeServiceMembersCount = 1
        hinted.serviceMembers = [assistant.userID]
        infoSubject.send(hinted)
        try await deferred.fulfill()
    }
    
    @Test
    func aDMKeepsItsStatusLine() {
        let viewModel = RoomScreenViewModel.mock(roomProxyMock: JoinedRoomProxyMock(.init(isDirect: true, members: [.mockMe, .mockAlice])))
        
        #expect(viewModel.state.isDM)
        #expect(viewModel.state.headerSubtitle == nil)
    }
    
    @Test
    func noCountYetIsNoLine() {
        let viewModel = RoomScreenViewModel.mock(roomProxyMock: JoinedRoomProxyMock(.init(members: [])))
        
        #expect(viewModel.state.headerSubtitle == nil)
    }
    
    @Test
    func theCountFollowsTheRoom() async throws {
        var configuration = JoinedRoomProxyMockConfiguration(members: [.mockMe, .mockAlice])
        let roomProxy = JoinedRoomProxyMock(configuration)
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        roomProxy.infoPublisher = infoSubject.asCurrentValuePublisher()
        let viewModel = RoomScreenViewModel.mock(roomProxyMock: roomProxy)
        #expect(viewModel.state.memberCount == 2)
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.memberCount == 3 }
        configuration.members.append(.mockBob)
        infoSubject.send(RoomInfoProxyMock(configuration))
        try await deferred.fulfill()
    }
    
    @Test
    func theCountIsPluralisedByLanguage() {
        defer { Bundle.overrideLocalizations = nil }
        
        Bundle.overrideLocalizations = ["ru"]
        #expect(L10n.commonMemberCount(1) == "1 участник")
        #expect(L10n.commonMemberCount(4) == "4 участника")
        #expect(L10n.commonMemberCount(5) == "5 участников")
        #expect(L10n.commonMemberCount(22) == "22 участника")
        // Upstream's own Polish: «członków» after every number but 1, 22 included.
        Bundle.overrideLocalizations = ["pl"]
        #expect(L10n.commonMemberCount(1) == "1 członek")
        #expect(L10n.commonMemberCount(3) == "3 członków")
        #expect(L10n.commonMemberCount(22) == "22 członków")
        Bundle.overrideLocalizations = ["uk"]
        #expect(L10n.commonMemberCount(4) == "4 учасники")
        // AGENT-PLATFORM (1.0.3): Spiral's overrides of upstream's plural, each where upstream's read wrong.
        Bundle.overrideLocalizations = ["tr"]
        #expect(L10n.commonMemberCount(5) == "5 üye")
        Bundle.overrideLocalizations = ["uz"]
        #expect(L10n.commonMemberCount(5) == "5 a'zo")
        Bundle.overrideLocalizations = ["ka"]
        #expect(L10n.commonMemberCount(5) == "5 წევრი")
        Bundle.overrideLocalizations = ["ar"]
        #expect(L10n.commonMemberCount(2) == "عضوان")
        #expect(L10n.commonMemberCount(5) == "5 أعضاء")
        #expect(L10n.commonMemberCount(11) == "11 عضوًا")
    }
    
    @Test(arguments: [["Alex Sample"], ["Alex Sample", "Mira Testova", "Bob"]])
    func typingTakesTheCountsLineWithoutMovingTheHeader(members: [String]) {
        let count = L10n.commonMemberCount(4)
        
        let atRest = size(roomName: "Design team", subtitle: count, presence: nil, typing: .init(members: []))
        let typing = size(roomName: "Design team", subtitle: count, presence: nil, typing: .init(members: members))
        
        // AGENT-PLATFORM (operator 2026-12-12, variant A): the leading capsule may widen to what's typed; its lines stay.
        #expect(typing.height == atRest.height)
        #expect(typing.width >= atRest.width)
    }
    
    @Test
    func aGroupsLineIsTheHeightOfADMsStatus() {
        let group = size(roomName: "Design team", subtitle: L10n.commonMemberCount(4), presence: nil, typing: .init(members: []))
        let dm = size(roomName: "Alex Sample", presence: online, typing: .init(members: [], isDM: true))
        
        #expect(group.height == dm.height)
    }
    
    // AGENT-PLATFORM (operator 2026-12-12, Telegram's reference): three dots lead what's typed and stand for the
    // ending's «…», still under Reduce Motion, and brighten in turn, left to right.
    @Test
    func theDotsStandForTheEndingsEllipsis() {
        #expect(RoomHeaderView.Typing.stem(of: " is typing…") == " is typing")
        #expect(RoomHeaderView.Typing.stem(of: "typing...") == "typing")
        #expect(RoomHeaderView.Typing.stem(of: " tippt") == nil)
        #expect(RoomHeaderView.Typing.stem(of: " skriver …") == " skriver")
    }
    
    @Test
    func reduceMotionKeepsThreeStillDots() {
        #expect(!RoomHeaderView.TypingDots.isAnimated(reduceMotion: true, isFrozen: false))
        #expect(RoomHeaderView.TypingDots.isAnimated(reduceMotion: false, isFrozen: false))
        #expect(!RoomHeaderView.TypingDots.isAnimated(reduceMotion: false, isFrozen: true))
        #expect((0..<3).allSatisfy { RoomHeaderView.TypingDots.opacity(ofDot: $0, at: .now, since: nil) == 1 })
        // The wave's first frame shows before its clock starts, so it doesn't pop.
        let start = Date.now
        #expect(RoomHeaderView.TypingDots.firstFrame == (0..<3).map { RoomHeaderView.TypingDots.opacity(ofDot: $0, at: start, since: start) })
    }
    
    // AGENT-PLATFORM (operator 2026-12-12): the online dot is one typing dot, at the start of the line as theirs are.
    @Test
    func theOnlineDotIsOneTypingDot() {
        let fit = CGSize(width: 100, height: 100)
        let typing = UIHostingController(rootView: RoomHeaderView.TypingDots(color: .blue)).sizeThatFits(in: fit)
        let online = UIHostingController(rootView: RoomHeaderView.OnlineDot(color: .blue)).sizeThatFits(in: fit)
        #expect(online.height == typing.height)
        #expect(online.width == typing.height) // A circle of the dots' size.
    }
    
    @Test
    func theDotsBrightenInTurnLeftToRight() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let third = RoomHeaderView.TypingDots.cycle / 3
        for turn in 0..<4 {
            let date = start.addingTimeInterval(Double(turn) * third)
            let opacities = (0..<3).map { RoomHeaderView.TypingDots.opacity(ofDot: $0, at: date, since: start) }
            #expect(opacities.firstIndex(of: opacities.max() ?? 0) == turn % 3)
            #expect(opacities.allSatisfy { $0 >= RoomHeaderView.TypingDots.dimmest - 1e-9 && $0 <= 1 + 1e-9 })
        }
    }
    
    // MARK: - Helpers
    
    private static let room: CGFloat = 320
    
    private func size(roomName: String, subtitle: String? = nil, presence: UserPresence?, typing: RoomHeaderView.Typing?) -> CGSize {
        let header = RoomHeaderView(roomName: roomName,
                                    roomSubtitle: subtitle,
                                    roomAvatar: .room(id: "1", name: roomName, avatarURL: nil),
                                    dmRecipientDetails: .init(presence: presence),
                                    typing: typing,
                                    isCapsule: true,
                                    mediaProvider: nil) { }
        return UIHostingController(rootView: header).sizeThatFits(in: CGSize(width: Self.room, height: 100))
    }
}

/// AGENT-PLATFORM (1.0.4 review): on iOS 26 the snapshots draw the bar's glass icons white over any preview background, so
/// a 1:1 chat's enabled and disabled call pair look alike there; this asks the bar's items themselves. Their identifiers
/// exist only with the accessibility tree on.
@MainActor
@Suite(AccessibilityTree())
struct RoomCallControlsToolbarTests {
    @Test(.enabled("Before iOS 26 the pair is one custom view, not two bar items") {
        if #available(iOS 26, *) { true } else { false }
    }, arguments: [true, false])
    func aDMsCallPairIsDisabledWhenACallCantBeJoined(canJoinCall: Bool) async throws {
        let state = RoomScreenViewState(roomAvatar: .room(id: "!dm:spiral.md", name: "Bo", avatarURL: nil),
                                        canJoinCall: canJoinCall,
                                        hasOngoingCall: false,
                                        isDM: true,
                                        hasSuccessor: false)
        let host = UIHostingController(rootView: ElementNavigationStack {
            Color.clear.toolbar { RoomCallControlsToolbar(viewState: state) { _ in } }
        })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300)) // The bar's items are built on a later pass of the run loop.
        
        let items = Self.barItems(in: window)
        for identifier in [A11yIdentifiers.roomScreen.startVoiceCall, A11yIdentifiers.roomScreen.startVideoCall] {
            let item = try #require(items.first { $0.accessibilityIdentifier == identifier }, "\(identifier) not in the bar")
            #expect(item.isEnabled == canJoinCall, "\(identifier)")
        }
        window.isHidden = true
    }
    
    /// AGENT-PLATFORM (1.0.4): what VoiceOver reads on a group's call button (the bar's pop-up button) and on Join.
    /// Both are the same views before iOS 26 (only a 1:1 chat's pair differs), and UnitTests run on iOS 26+ only.
    @Test(arguments: [false, true])
    func theCallButtonsHaveTheirVoiceOverLabels(hasOngoingCall: Bool) async throws {
        let state = RoomScreenViewState(roomAvatar: .room(id: "!group:spiral.md", name: "Team", avatarURL: nil),
                                        canJoinCall: true,
                                        hasOngoingCall: hasOngoingCall,
                                        isDM: false,
                                        hasSuccessor: false)
        let host = UIHostingController(rootView: ElementNavigationStack {
            Color.clear.toolbar { RoomCallControlsToolbar(viewState: state) { _ in } }
        })
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let expected = hasOngoingCall ? L10n.a11yJoinCall : L10n.a11yStartCall
        func labels() -> [String] {
            RoomHeaderLayoutTests.navigationBar(in: window).map { RoomHeaderLayoutTests.elements(in: $0).map { $0.accessibilityLabel ?? "" } } ?? []
        }
        try await RoomHeaderLayoutTests.wait { labels().contains(expected) } // The bar builds its items on later passes.
        let labels = labels()
        #expect(labels.contains(expected), "VoiceOver reads \(labels) in the bar")
        #expect(!labels.contains(""), "An item VoiceOver reads nothing for: \(labels)")
    }
    
    private static func barItems(in view: UIView) -> [UIBarButtonItem] {
        let own = (view as? UINavigationBar)?.items?.flatMap { $0.trailingItemGroups.flatMap(\.barButtonItems) + ($0.rightBarButtonItems ?? []) } ?? []
        return own + view.subviews.flatMap(barItems)
    }
}

/// AGENT-PLATFORM (operator 2026-12-12): one rule for the whole room bar: the title capsule gets only the room the system
/// leaves between Back and the trailing controls, and nothing in the bar ever overlaps anything else. The real room screen,
/// in every state that makes its line long, checked by the frames VoiceOver reads.
@MainActor
@Suite(AccessibilityTree())
struct RoomHeaderLayoutTests {
    nonisolated enum Line: CaseIterable, Sendable { case rest, twoTyping, connecting }
    
    nonisolated struct Case: CustomTestStringConvertible, Sendable {
        let width: CGFloat
        let height: CGFloat
        let isDM: Bool
        let line: Line
        let isAX3: Bool
        var testDescription: String {
            "\(Int(width))pt \(isDM ? "1:1" : "group") \(line)\(isAX3 ? " AX3" : "")"
        }
    }
    
    nonisolated static let cases: [Case] = [(375.0, 667.0), (440.0, 956.0)].flatMap { size in
        [true, false].flatMap { isDM in
            Line.allCases.flatMap { line in
                [false, true].map { Case(width: size.0, height: size.1, isDM: isDM, line: line, isAX3: $0) }
            }
        }
    }
    
    @Test(.enabled("The capsule is the iOS 26 bar's") {
        if #available(iOS 26, *) { true } else { false }
    }, arguments: cases)
    func theTitleNeverOverlapsTheBarsOtherItems(_ testCase: Case) async throws {
        let loading = CurrentValueSubject<ClientProxyLoadingState, Never>(.notLoading)
        let clientProxy = ClientProxyMock(.init())
        clientProxy.loadingStatePublisher = .init(loading)
        let userSettings = UserSettings.mock()
        userSettings.account.sharePresence = true // The timeline drops typing without it.
        let userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: userSettings))
        
        let typists = [RoomMemberProxyMock(with: .init(userID: "@oleksandra:spiral.md", displayName: "Oleksandra Kostiantynivna", membership: .join)),
                       RoomMemberProxyMock(with: .init(userID: "@taras:spiral.md", displayName: "Taras Shevchenko-Kvitka", membership: .join))]
        let name = testCase.isDM ? "Oleksandra Kostiantynivna" : "Header design and calls · spring"
        let roomProxy = JoinedRoomProxyMock(.init(id: "!layout:spiral.md",
                                                  name: name,
                                                  isDirect: testCase.isDM,
                                                  hasOngoingCall: false,
                                                  members: [.mockMe] + (testCase.isDM ? [typists[0]] : typists),
                                                  heroes: testCase.isDM ? [typists[0]] : []))
        let typing = CurrentValueSubject<[String], Never>([])
        roomProxy.typingMembersPublisher = typing.asCurrentValuePublisher()
        
        let room = RoomScreenViewModel.mock(roomProxyMock: roomProxy, userSession: userSession)
        let timeline = TimelineViewModel(roomProxy: roomProxy,
                                         timelineController: TimelineControllerMock(.init(timelineItems: [])),
                                         userSession: userSession,
                                         mediaPlayerProvider: MediaPlayerProviderMock(),
                                         userIndicatorController: UserIndicatorControllerMock(),
                                         appMediator: AppMediatorMock(.init()),
                                         analyticsService: AnalyticsServiceMock(.init()),
                                         emojiProvider: EmojiProvider(userSettings: userSettings),
                                         linkMetadataProvider: LinkMetadataProvider(userSession: userSession),
                                         timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        let composer = ComposerToolbarViewModel.mock()
        
        let host = UIHostingController(rootView: NavigationStack(path: .constant(["room"])) {
            Color.clear.navigationDestination(for: String.self) { _ in
                RoomScreen(context: room.context,
                           timelineContext: timeline.context,
                           composerToolbar: ComposerToolbar(context: composer.context))
            }
        })
        // In the test host's scene, as the app's bar is: a window without one never learns the room its items have.
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: testCase.width, height: testCase.height)
        // AX3 as the person sets it, so the bar treats the text size as it does in the app.
        window.traitOverrides.preferredContentSizeCategory = testCase.isAX3 ? .accessibilityExtraLarge : .large
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        
        // The bar lays out its items once and then on each change, so the line gets there the way it does in a room:
        // someone types and stops, then the line under test. Each step waits for the bar to show it.
        func lineLabels() -> [String] {
            guard let bar = Self.navigationBar(in: window), let titleHost = Self.titleHost(in: bar) else { return [] }
            return Self.elements(in: titleHost).compactMap(\.accessibilityLabel)
        }
        func shows(_ text: String?) -> Bool {
            text.map { lineLabels().contains($0) } ?? false
        }
        try await Self.wait { !lineLabels().isEmpty }
        typing.send(["Mira"])
        try await Self.wait { shows(timeline.context.viewState.headerTyping.text) }
        typing.send([])
        try await Self.wait { timeline.context.viewState.headerTyping.text == nil && !lineLabels().isEmpty }
        switch testCase.line {
        case .rest: break
        case .twoTyping:
            typing.send(typists.map { $0.displayName ?? "" })
            try await Self.wait { shows(timeline.context.viewState.headerTyping.text) }
        case .connecting:
            loading.send(.loading)
            try await Self.wait { shows(UntranslatedL10n.screenRoomHeaderConnecting) }
        }
        // Then until the bar's frames hold still.
        var frames: [CGRect] = []
        try await Self.wait {
            let now = Self.navigationBar(in: window).map { Self.elements(in: $0).map(\.accessibilityFrame) } ?? []
            defer { frames = now }
            return !now.isEmpty && now == frames
        }
        
        let bar = try #require(Self.navigationBar(in: window))
        let titleHost = try #require(Self.titleHost(in: bar),
                                     "No title in the bar: \(Self.elements(in: bar).map { "\(Self.identifier(of: $0) ?? "-") \($0.accessibilityLabel ?? "-")" })")
        // The slot the bar gave the title, and everything the title shows: what it shows stays in its slot.
        let slot = titleHost.convert(titleHost.bounds, to: nil)
        let title = Self.elements(in: titleHost).map(\.accessibilityFrame).filter { !$0.isEmpty }
        let others = Self.elements(in: bar)
            .filter { !Self.isInside($0, titleHost) }
            .map(\.accessibilityFrame)
            .filter { !$0.isEmpty && $0.minY < bar.convert(bar.bounds, to: nil).maxY }
        try #require(!title.isEmpty && !others.isEmpty, "Title \(title), others \(others)")
        
        for element in Self.elements(in: titleHost) where !element.accessibilityFrame.isEmpty {
            let titleFrame = element.accessibilityFrame
            // Across: the bar owns the height, and at AX3 a line's frame may reach past the slot's top and bottom.
            #expect(titleFrame.minX >= slot.minX - 0.5 && titleFrame.maxX <= slot.maxX + 0.5,
                    "The title's «\(element.accessibilityLabel ?? "")» \(titleFrame) leaves its slot \(slot)")
        }
        let unnamed = Self.elements(in: titleHost).filter { ($0.accessibilityLabel ?? "").isEmpty }
        #expect(unnamed.isEmpty, "VoiceOver would stop on \(unnamed.count) unnamed element(s) in the title")
        for titleFrame in [slot] + title {
            #expect(titleFrame.minX >= 0 && titleFrame.maxX <= testCase.width, "The title leaves the screen: \(titleFrame)")
            for other in others {
                #expect(!titleFrame.insetBy(dx: 0.5, dy: 0.5).intersects(other), "The title \(titleFrame) overlaps \(other)")
            }
        }
    }
    
    /// Polls a condition until it holds, so a busy machine waits longer instead of failing.
    static func wait(timeout: Duration = .seconds(5), until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    
    static func navigationBar(in view: UIView) -> UINavigationBar? {
        (view as? UINavigationBar) ?? view.subviews.lazy.compactMap(navigationBar).first
    }
    
    /// The innermost view in the bar whose elements hold the room's name: the principal item's host, sized by the bar.
    private static func titleHost(in view: UIView) -> UIView? {
        guard elements(in: view).contains(where: { identifier(of: $0) == A11yIdentifiers.roomScreen.name }) else { return nil }
        return view.subviews.lazy.compactMap(titleHost).first ?? view
    }
    
    /// SwiftUI's elements answer the identifier without declaring the protocol.
    private static func identifier(of element: NSObject) -> String? {
        let getter = #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)
        return element.responds(to: getter) ? element.perform(getter)?.takeUnretainedValue() as? String : nil
    }
    
    /// Every element VoiceOver can land on under an object.
    static func elements(in object: NSObject) -> [NSObject] {
        if let view = object as? UIView, view.isHidden || view.alpha == 0 { return [] }
        if object.isAccessibilityElement { return [object] }
        let count = object.accessibilityElementCount()
        let children = count == NSNotFound || count == 0
            ? (object as? UIView)?.subviews ?? []
            : (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        return children.flatMap(elements)
    }
    
    private static func isInside(_ element: NSObject, _ host: UIView) -> Bool {
        elements(in: host).contains { $0 === element }
    }
}
