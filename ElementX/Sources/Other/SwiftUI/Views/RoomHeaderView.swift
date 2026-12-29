//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Compound
import SpiralComponents // AGENT-PLATFORM (1.0.4)
import SwiftUI
import SwiftUIIntrospect

struct RoomHeaderView: View {
    @Environment(\.isChatBackgroundDrawn) private var isChatBackgroundDrawn // AGENT-PLATFORM (Brief 0083, question 359)
    @Environment(\.colorScheme) private var colorScheme // AGENT-PLATFORM (operator 2026-12-12): the capsule's grey line
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast // AGENT-PLATFORM (operator 2026-12-12)
    @ScaledMetric(relativeTo: .caption) private var typingGap = 4.0 // AGENT-PLATFORM (operator 2026-12-12): dots to words
    @Environment(\.accessibilityReduceMotion) private var reduceMotion // AGENT-PLATFORM (operator 2026-12-12)
    
    struct DMRecipientDetails {
        var statusEmoji: Character?
        var verification: UserIdentityVerificationState?
        // AGENT-PLATFORM (Brief 0072, ADR-0083): the other person's presence,
        // nil when unknown or not a DM. Draws the dot and the subtitle.
        var presence: UserPresence?
    }
    
    // AGENT-PLATFORM (Brief 0083, question 359): who's typing, which takes the status line's place.
    struct Typing: Equatable {
        var members: [String] = []
        var isDM = false
        
        /// What the status line says, nil when nobody is typing.
        var text: String? {
            line.map { $0.names + $0.ending }
        }
        
        /// The names truncate and the ending doesn't, so a long name still reads as someone typing.
        fileprivate var line: (names: String, ending: String)? {
            switch members.count {
            case 0:
                nil
            case 1 where isDM:
                ("", UntranslatedL10n.screenRoomTypingDmIos)
            case 1:
                (members[0], L10n.screenRoomTypingNotificationSingularIos)
            case 2:
                (L10n.screenRoomTypingTwoMembers(members[0], members[1]), L10n.screenRoomTypingNotificationPluralIos)
            default:
                (L10n.tr("Localizable", "screen_room_typing_many_members_first_component_ios", members[0], members[1])
                    + L10n.commonManyMembers(members.count - 2),
                    L10n.screenRoomTypingNotificationPluralIos)
            }
        }
        
        /// AGENT-PLATFORM (operator 2026-12-12): the ending without the «…» it carries, which the leading dots say instead;
        /// nil for a translation that ends otherwise, which then shows as it is.
        static func stem(of ending: String) -> String? {
            let stem: Substring
            if ending.hasSuffix("…") {
                stem = ending.dropLast()
            } else if ending.hasSuffix("...") {
                stem = ending.dropLast(3)
            } else {
                return nil
            }
            // A translation may set the ellipsis apart (« skriver …»); its space would draw as empty width.
            return String(stem.reversed().drop { $0.isWhitespace }.reversed())
        }
    }
    
    /// AGENT-PLATFORM (operator 2026-12-12, Telegram's reference): three dots lead what's typed, each brightening and
    /// fading in turn, left to right. Their area is fixed and only opacity moves, so neither the line nor the capsule
    /// shifts. Reduce Motion, tests and previews show three still dots; the clock stops when the line goes or the screen
    /// is covered.
    struct TypingDots: View {
        static let cycle: TimeInterval = 1.2
        static let dimmest = 0.3
        static let dotSize = 4.0
        
        /// The three dots and their two gaps.
        static func slotWidth(dotSize: CGFloat) -> CGFloat {
            3 * dotSize + 2 * dotSize / 2
        }
        
        let color: Color
        
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @ScaledMetric(relativeTo: .caption) private var size = Self.dotSize
        @State private var start: Date?
        
        static func isAnimated(reduceMotion: Bool,
                               isFrozen: Bool = ProcessInfo.isRunningTests || ProcessInfo.isXcodePreview) -> Bool {
            !reduceMotion && !isFrozen
        }
        
        static let firstFrame = (0..<3).map { opacity(ofDot: $0, at: .distantPast, since: .distantPast) }
        
        /// A dot's opacity at `date`, for a wave that began at `start`; a nil `start` means still dots.
        static func opacity(ofDot index: Int, at date: Date, since start: Date?) -> Double {
            guard let start else { return 1 }
            let phase = date.timeIntervalSince(start) / cycle - Double(index) / 3
            return dimmest + (1 - dimmest) * (1 + cos(2 * .pi * phase)) / 2
        }
        
        var body: some View {
            Group {
                if let start, Self.isAnimated(reduceMotion: reduceMotion) {
                    SwiftUI.TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        dots((0..<3).map { Self.opacity(ofDot: $0, at: context.date, since: start) })
                    }
                } else {
                    // Until the clock starts, the wave's first frame, so its start doesn't pop.
                    dots(Self.isAnimated(reduceMotion: reduceMotion) ? Self.firstFrame : [1, 1, 1])
                }
            }
            .onAppear { start = .now }
            .onDisappear { start = nil }
            .accessibilityHidden(true)
        }
        
        private func dots(_ opacities: [Double]) -> some View {
            HStack(spacing: size / 2) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(color)
                        .frame(width: size, height: size)
                        .opacity(opacities[index])
                }
            }
            .frame(width: Self.slotWidth(dotSize: size), alignment: .leading)
        }
    }
    
    /// AGENT-PLATFORM (operator 2026-12-12): «● online», one still dot of the typing dots' size and colour, under the name's
    /// first letter where the typing dots start. Typing's crossfade covers the word's shift between the two.
    struct OnlineDot: View {
        let color: Color
        
        @ScaledMetric(relativeTo: .caption) private var size = TypingDots.dotSize
        
        var body: some View {
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
    
    let roomName: String
    var roomSubtitle: String?
    let roomAvatar: RoomAvatar
    var dmRecipientDetails = DMRecipientDetails()
    var roomHistorySharingState: RoomHistorySharingState?
    var typing: Typing? // AGENT-PLATFORM (Brief 0083, question 359): nil where a screen shows no typing.
    /// AGENT-PLATFORM (operator 2026-12-12): sync isn't live, so presence and typing can't be trusted; the line says
    /// «Connecting…» in grey instead, as Telegram does.
    var isConnecting = false
    // AGENT-PLATFORM (Brief 0083, decision 344): the room screen's header, a capsule with the avatar inside.
    // AGENT-PLATFORM (operator 2026-12-12, variant A): it sits right after Back on every phone, in every room, and hugs
    // what it says. The screens not yet reworked keep the plain leading header.
    var isCapsule = false
    
    let mediaProvider: MediaProviderProtocol?
    
    let action: () -> Void
    
    var body: some View {
        if isCapsule {
            capsule // AGENT-PLATFORM (Brief 0083, decision 344)
        } else if #available(iOS 26.0, *) {
            // On iOS 26+ we use the toolbarRole(.editor) to leading align.
            content
                // Not using a Button here so that we get our custom padding around the avatar. This also
                // helps fix a bug where the top pixel was being clipped during the push/pop animation as
                // the Button styling results in a view that is slightly taller than a bar item should be.
                .padding(6)
                .padding(.trailing, 6)
                .glassEffect(.regular.interactive())
                .roomHeaderAction(action)
        } else {
            // On iOS 18 and lower, the editor role causes an animation glitch with the back button whenever
            // you push a screen whilst the large title is visible on the room screen.
            content
                // So take up as much space as possible, with a leading alignment for use in the default principal toolbar position
                .frame(idealWidth: .greatestFiniteMagnitude, maxWidth: .infinity, alignment: .leading)
                .roomHeaderAction(action)
        }
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 344): on iOS 26+ a glass capsule; before iOS 26 the standard bar's title.
    // AGENT-PLATFORM (operator 2026-12-12, variant A): both lead, right after Back, as the room screen's editor role
    // places them on iOS 26+ and the full-width frame does before it.
    @ViewBuilder
    private var capsule: some View {
        if #available(iOS 26.0, *) {
            content
                .padding(.vertical, 6)
                .padding(.leading, 6)
                // AGENT-PLATFORM (operator 2026-12-12): 10, not 16, so an iPhone SE's status line gets the room it needs;
                // the text still clears the capsule's round end.
                .padding(.trailing, 10)
                .glassEffect(.roomCapsule(in: colorScheme)) // AGENT-PLATFORM (1.0.5, operator 2026-12-29)
                .roomHeaderAction(action)
                .roomHeaderLargeContent(roomName)
        } else {
            content
                .frame(idealWidth: .greatestFiniteMagnitude, maxWidth: .infinity, alignment: .leading)
                .roomHeaderAction(action)
                .roomHeaderLargeContent(roomName)
        }
    }
    
    private var content: some View {
        // AGENT-PLATFORM (Brief 0072, ADR-0083): «last seen 5 minutes ago» moves without a new answer; the line, what
        // VoiceOver reads and the crossfade's key all take the same minute.
        SwiftUI.TimelineView(.everyMinute) { context in
            HStack(spacing: 8) {
                avatarImage
                    .accessibilityHidden(true)
                
                VStack(alignment: .leading, spacing: 0) {
                    roomDetails
                    statusLine(now: context.date) // AGENT-PLATFORM (Brief 0083)
                }
                // AGENT-PLATFORM (operator 2026-12-12): a line fading out stays inside the narrowing capsule; only the
                // sides clip, so no glyph loses its top or bottom.
                .mask { Rectangle().padding(.vertical, -12) }
                .animation(lineAnimation, value: lineKey(now: context.date)) // AGENT-PLATFORM (operator 2026-12-12)
            }
        }
    }
    
    /// AGENT-PLATFORM (operator 2026-12-12): every change of the line (online, typing, last seen, the member count,
    /// connecting) crossfades; the capsule's width snaps, as the bar sizes its title (RoomHeaderLayoutTests). Reduce
    /// Motion takes a shorter plain fade, as the app's other Spiral paths do; tests don't animate.
    private var lineAnimation: Animation {
        if ProcessInfo.isRunningTests { return .noAnimation }
        return reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.22)
    }
    
    private struct LineKey: Hashable {
        var isConnecting: Bool
        var typing: String?
        var subtitle: String?
        var presence: String?
    }
    
    private func lineKey(now: Date) -> LineKey {
        LineKey(isConnecting: isConnecting,
                typing: typingText,
                subtitle: roomSubtitle,
                presence: dmRecipientDetails.presence.map { "\($0.isOnline) \($0.statusText(now: now) ?? "")" })
    }
    
    private var typingText: String? {
        typing?.text
    }
    
    /// The subtitle keeps its place under the typing line, and a header with no subtitle makes one.
    /// AGENT-PLATFORM (operator 2026-12-12, variant A): the line is in the layout rather than over it, so the capsule hugs
    /// what it says at rest and widens to what's typed, never past the bar's room; the names give way first.
    private func statusLine(now: Date) -> some View {
        ZStack(alignment: .leading) {
            if isConnecting {
                // AGENT-PLATFORM (operator 2026-12-12): no dots, no presence, until sync is live again.
                subtitleText(UntranslatedL10n.screenRoomHeaderConnecting)
                    .transition(.opacity)
            } else {
                if typingText != nil {
                    subtitleText(" ")
                        .hidden()
                }
                
                subtitle(now: now)
                    .opacity(typingText == nil ? 1 : 0)
                    .accessibilityHidden(typingText != nil)
                    .transition(.opacity)
                
                typingLine
            }
        }
        // AGENT-PLATFORM (operator 2026-12-12): one element that reads what the line shows, so a line kept in the layout
        // under another (the subtitle under typing) or the online dot never gets a focus of its own.
        // An empty line (no subtitle, no presence yet) is no element at all.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusLineLabel(now: now))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityHidden(statusLineLabel(now: now).isEmpty)
    }
    
    private func statusLineLabel(now: Date) -> String {
        if isConnecting { return UntranslatedL10n.screenRoomHeaderConnecting }
        if let typingText { return typingText }
        return roomSubtitle ?? dmRecipientDetails.presence?.statusText(now: now) ?? ""
    }
    
    @ViewBuilder
    private var typingLine: some View {
        if let typing, let line = typing.line {
            // AGENT-PLATFORM (operator 2026-12-12, Telegram's reference): «••• Alice is typing», the ending's «…» left
            // out as the dots say it; VoiceOver reads the line once, as written. Only the dots take the accent: as text
            // it measured 4.8:1 on the glass in light but 2.0:1 in dark, so the words keep the status line's grey.
            HStack(alignment: .firstTextBaseline, spacing: typingGap) {
                TypingDots(color: .compound.textActionAccent)
                    .centredOnLowercase(of: .caption1)
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if !line.names.isEmpty {
                        subtitleText(line.names)
                    }
                    subtitleText(Typing.stem(of: line.ending) ?? line.ending)
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(typing.text ?? "")
            .accessibilityAddTraits(.isStaticText)
            .transition(.opacity)
        }
    }
    
    @ViewBuilder
    private func subtitle(now: Date) -> some View {
        if let roomSubtitle {
            subtitleText(roomSubtitle, fitsByShrinking: isCapsule)
        } else if let presence = dmRecipientDetails.presence {
            // AGENT-PLATFORM (Brief 0072, ADR-0083): «online» / «last seen 5 minutes ago», at the content's minute.
            let status = presence.statusText(now: now)
            ZStack(alignment: .leading) {
                if let status {
                    // AGENT-PLATFORM (operator 2026-12-12): the capsule marks online with the accent dot (its avatar has
                    // no badge); the word keeps the line's grey, as accent text fails on the glass in dark.
                    if isCapsule, presence.isOnline {
                        HStack(alignment: .firstTextBaseline, spacing: typingGap) {
                            OnlineDot(color: .compound.textActionAccent)
                                .centredOnLowercase(of: .caption1)
                            subtitleText(status, fitsByShrinking: isCapsule)
                        }
                        .transition(.opacity)
                    } else {
                        subtitleText(status, fitsByShrinking: isCapsule)
                            .id(status) // A new minute crossfades too.
                            .transition(.opacity)
                    }
                }
            }
            .animation(lineAnimation, value: status)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4): an agent's name gives way in its owner's part, never in its role («Olena Kov… · assistant»).
    @ViewBuilder
    private var nameLine: some View {
        if roomAvatar.heroUserID.map(SpiralAppPostSession.isAgent) ?? false {
            SpiralAgentNameLine(roomName)
        } else {
            Text(roomName)
                .lineLimit(1)
        }
    }

    private var roomDetails: some View {
        HStack(spacing: 4) {
            HStack(spacing: 8) {
                nameLine // AGENT-PLATFORM (1.0.4)
                    .font(.compound.bodyMDSemibold) // AGENT-PLATFORM (Brief 0083)
                    .foregroundStyle(.compound.textPrimary)
                    .accessibilityIdentifier(A11yIdentifiers.roomScreen.name)
                    // AGENT-PLATFORM (Brief 0083, decision 357; question 389): an agent, in words, badge or Peek.
                    .accessibilityValue(roomAvatar.heroUserID.map(SpiralAppPostSession.isAgent) ?? false
                        ? UntranslatedL10n.screenNativeCallAgentCenterForeignDetailTitle : "")
                
                if let statusEmoji = dmRecipientDetails.statusEmoji {
                    // AGENT-PLATFORM (1.0.4 user status): the name's size (Brief 0083 made it smaller), and the name
                    // gives way first, as in the chat list.
                    Text(String(statusEmoji))
                        .font(.compound.bodyMD)
                        .foregroundStyle(.compound.textPrimary)
                        .fixedSize()
                }
            }
            if let verificationState = dmRecipientDetails.verification {
                VerificationBadge(verificationState: verificationState, size: .xSmall, relativeTo: .compound.bodyMDSemibold)
            }
            
            if let historySharingIcon {
                CompoundIcon(historySharingIcon, size: .xSmall, relativeTo: .compound.bodyMDSemibold)
                    .foregroundStyle(.compound.iconInfoPrimary)
            }
        }
    }
    
    private var avatarImage: some View {
        RoomAvatarImage(avatar: roomAvatar,
                        avatarSize: .room(on: .timeline),
                        mediaProvider: mediaProvider)
            // AGENT-PLATFORM (Brief 0072, ADR-0083)
            // AGENT-PLATFORM (Brief 0083, decision 344): no dot in the capsule, where the status says it in words.
            // AGENT-PLATFORM (Brief 0083, decision 357): an agent's badge stays there.
            .avatarBadges(userID: roomAvatar.heroUserID,
                          avatarURL: roomAvatar.url,
                          isOnline: !isCapsule && dmRecipientDetails.presence?.isOnline ?? false,
                          avatarSize: Avatars.Size.room(on: .timeline).value)
            .accessibilityIdentifier(A11yIdentifiers.roomScreen.avatar)
    }
    
    /// AGENT-PLATFORM (operator 2026-12-12): the capsule's status, whose end matters («… at 22:15»), tightens and shrinks a
    /// little before it truncates; other headers keep their size. The bar gives an iPhone SE's header about 117 pt for its
    /// text, and a 1:1 chat's «last seen yesterday at 22:15» needs about 132. What's typed doesn't shrink: its names give
    /// way instead.
    private func subtitleText(_ text: String, fitsByShrinking: Bool = false) -> some View {
        Text(text)
            .lineLimit(1)
            .allowsTightening(fitsByShrinking)
            .minimumScaleFactor(fitsByShrinking ? 0.9 : 1)
            .font(.compound.bodyXS)
            .foregroundStyle(subtitleColor)
    }
    
    // AGENT-PLATFORM (Brief 0083, question 359): the glass takes the blue of the picture, where grey reads 2.6:1 in dark.
    // AGENT-PLATFORM (operator 2026-12-12): the capsule's line under the name is grey, as in Telegram and Viber, so the
    // name leads, and reads at 4.5:1 or more on the glass at its measured worst (a blue bubble behind it). No Compound
    // step fits: textSecondary measures 4.0:1 in light and 2.4:1 in dark, the next lighter dark step (gray1300) 4.27:1.
    // So it's the primary text at a reduced opacity, tuned on the simulator (DECISIONS.md, 2026-12-12). Before iOS 26
    // the bar is opaque and textSecondary reads there. Increase Contrast takes the full primary.
    private var subtitleColor: Color {
        if isCapsule, Compound.supportsGlass {
            if colorSchemeContrast == .increased { return .compound.textPrimary }
            return .compound.textPrimary.opacity(colorScheme == .dark ? 0.95 : 0.68)
        }
        return Compound.supportsGlass && isChatBackgroundDrawn ? .compound.textPrimary : .compound.textSecondary
    }
    
    private var historySharingIcon: KeyPath<CompoundIcons, Image>? {
        switch roomHistorySharingState {
        case .none, .hidden: nil
        case .shared: isCapsule ? nil : \.history // AGENT-PLATFORM (Brief 0083, decision 344): Security says it
        case .worldReadable: \.userProfileSolid
        }
    }
}

extension RoomHeaderView {
    static var toolbarRole: ToolbarRole {
        if #available(iOS 26.0, *) {
            .editor
        } else {
            .automatic
        }
    }
}

private extension View {
    func roomHeaderAction(_ action: @escaping () -> Void) -> some View {
        // Using a button stops it from getting truncated in the navigation bar
        contentShape(.rect)
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
    }
    
    /// AGENT-PLATFORM (operator 2026-12-12): a bar's text stays its size at the accessibility text sizes, so a long press
    /// shows the room's name large, as the call buttons beside it do.
    func roomHeaderLargeContent(_ roomName: String) -> some View {
        accessibilityShowsLargeContentViewer {
            Text(roomName)
        }
    }
}

extension View {
    // TODO: Remove this workaround once Apple fixes the bug.
    /// Works around an iOS 26+ bug where cancelling the interactive pop gesture leaves the `RoomHeaderView`
    /// at its full width, covering the trailing toolbar items. Apply it to every screen using the header as its title.
    @ViewBuilder
    func fixesTitleViewOnCancelledPop() -> some View {
        if #available(iOS 26, *) {
            modifier(CancelledPopTitleViewFixModifier())
        } else {
            self
        }
    }
}

@available(iOS 26, *)
private struct CancelledPopTitleViewFixModifier: ViewModifier {
    // Gesture recognizers don't retain their targets, so the view keeps the fix alive.
    @State private var fix = CancelledPopTitleViewFix()
    
    func body(content: Content) -> some View {
        content
            .introspect(.navigationStack, on: .supportedVersions, scope: .ancestor) { [fix] navigationController in
                fix.observe(navigationController)
            }
    }
}

@available(iOS 26, *)
private final class CancelledPopTitleViewFix: NSObject {
    private weak var navigationController: UINavigationController?
    
    isolated deinit {
        stopObserving()
    }
    
    func observe(_ navigationController: UINavigationController) {
        guard navigationController !== self.navigationController else { return }
        
        stopObserving()
        self.navigationController = navigationController
        navigationController.interactivePopGestureRecognizer?.addTarget(self, action: #selector(popGestureChanged))
        navigationController.interactiveContentPopGestureRecognizer?.addTarget(self, action: #selector(popGestureChanged))
    }
    
    @objc private func popGestureChanged(_ gesture: UIGestureRecognizer) {
        guard gesture.state == .began,
              let navigationController,
              let transitionCoordinator = navigationController.transitionCoordinator else {
            return
        }
        
        transitionCoordinator.animate(alongsideTransition: nil) { context in
            guard context.isCancelled else { return }
            // UIKit restores the title view's container but never lays the title view out inside it again.
            navigationController.navigationBar.topItem?.titleView?.superview?.setNeedsLayout()
        }
    }
    
    private func stopObserving() {
        navigationController?.interactivePopGestureRecognizer?.removeTarget(self, action: #selector(popGestureChanged))
        navigationController?.interactiveContentPopGestureRecognizer?.removeTarget(self, action: #selector(popGestureChanged))
    }
}

// MARK: - Previews

struct RoomHeaderView_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview { // AGENT-PLATFORM (Brief 0083): Spiral's gates
    static var previews: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 16) {
                makeHeader(avatarURL: nil)
                makeHeader(avatarURL: .mockMXCAvatar)
                
                makeHeader(avatarURL: .mockMXCAvatar, historySharingState: .shared)
                makeHeader(avatarURL: .mockMXCAvatar, historySharingState: .worldReadable)
            }
            
            VStack(alignment: .leading, spacing: 16) {
                makeHeader(avatarURL: .mockMXCUserAvatar, verificationState: .verified)
                makeHeader(avatarURL: .mockMXCUserAvatar, verificationState: .verificationViolation)
                
                makeHeader(avatarURL: .mockMXCUserAvatar,
                           userStatus: .mockHoliday,
                           verificationState: .notVerified)
                makeHeader(avatarURL: .mockMXCUserAvatar,
                           userStatus: .mockCall,
                           verificationState: .verificationViolation)
                makeHeader(avatarURL: .mockMXCUserAvatar,
                           roomSubtitle: "Subtitle",
                           userStatus: .mockFocussing,
                           verificationState: .verified)
                
                makeHeader(avatarURL: .mockMXCUserAvatar,
                           roomSubtitle: "Subtitle",
                           verificationState: .verified)
                
                makeHeader(avatarURL: .mockMXCUserAvatar,
                           userStatus: .mockHoliday,
                           verificationState: .verified,
                           historySharingState: .shared)
                makeHeader(avatarURL: .mockMXCUserAvatar,
                           verificationState: .verificationViolation,
                           historySharingState: .worldReadable)
            }
        }
        .previewLayout(.sizeThatFits)
        
        // AGENT-PLATFORM (Brief 0072, ADR-0083, ADR-0084): online, last seen
        // exactly, last seen coarsely, and a room subtitle winning over
        // presence. Only texts that do not depend on the clock the snapshot
        // runs at.
        VStack(alignment: .leading, spacing: 16) {
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       verificationState: .verified,
                       presence: .init(userID: "@u:x", state: .online, lastActiveAgo: 2, currentlyActive: true, receivedAt: .now))
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       userStatus: .mockHoliday,
                       verificationState: .verified,
                       presence: .init(userID: "@u:x", state: .unavailable, lastActiveAgo: 10, currentlyActive: false, receivedAt: .now))
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       verificationState: .verified,
                       presence: .init(userID: "@u:x", state: .offline, lastActiveAgo: nil, currentlyActive: false,
                                       lastSeenBucket: .withinWeek, receivedAt: .now))
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       roomSubtitle: "Thread in Some Room",
                       verificationState: .verified,
                       presence: .init(userID: "@u:x", state: .online, lastActiveAgo: 2, currentlyActive: true, receivedAt: .now))
        }
        .previewLayout(.sizeThatFits)
        .previewDisplayName("Presence")
        
        // AGENT-PLATFORM (Brief 0083, decision 344): the room screen's capsule.
        VStack(spacing: 16) {
            makeHeader(avatarURL: .mockMXCAvatar, historySharingState: .shared, isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, historySharingState: .worldReadable, isCapsule: true)
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       verificationState: .verified,
                       presence: .init(userID: "@u:x", state: .online, lastActiveAgo: 2, currentlyActive: true, receivedAt: .now),
                       isCapsule: true)
        }
        .padding()
        .previewLayout(.sizeThatFits)
        .previewDisplayName("Capsule")
        
        // AGENT-PLATFORM (Brief 0083, question 357): an agent has no «last seen»: paused for its owner, otherwise nothing.
        VStack(spacing: 16) {
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       presence: .init(userID: "@assistant-u:x", state: .offline, lastActiveAgo: 780, currentlyActive: false,
                                       receivedAt: .now, isAgentPaused: true),
                       isCapsule: true)
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       presence: .init(userID: "@assistant-u:x", state: .offline, lastActiveAgo: 780, currentlyActive: false, receivedAt: .now),
                       isCapsule: true)
        }
        .padding()
        .previewLayout(.sizeThatFits)
        .previewDisplayName("Agent")
        
        // AGENT-PLATFORM (Brief 0083, question 359): in place of the status, or of a thread's room name, at the same width.
        VStack(spacing: 16) {
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       verificationState: .verified,
                       presence: .init(userID: "@u:x", state: .online, lastActiveAgo: 2, currentlyActive: true, receivedAt: .now),
                       typing: .init(members: ["Some User Name"], isDM: true),
                       isCapsule: true)
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       verificationState: .verified,
                       presence: .init(userID: "@assistant-u:x", state: .offline, lastActiveAgo: 780, currentlyActive: false, receivedAt: .now),
                       typing: .init(members: ["Some User Name"], isDM: true),
                       isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, typing: .init(members: []), isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, typing: .init(members: ["Alice"]), isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, roomName: "Lunch", typing: .init(members: []), isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, roomName: "Lunch", typing: .init(members: ["Alice"]), isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, typing: .init(members: ["Alice", "Bob"]), isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, typing: .init(members: ["Alice", "Bob", "Charlie", "Dan"]), isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, typing: .init(members: ["Alice with her very long display name"]), isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, roomSubtitle: "Some Room", typing: .init(members: ["Alice"]))
        }
        .padding()
        .previewLayout(.sizeThatFits)
        .previewDisplayName("Typing")
        
        // AGENT-PLATFORM (operator 2026-12-12): until sync is live, «Connecting…» in place of presence, typing or members.
        VStack(spacing: 16) {
            makeHeader(avatarURL: .mockMXCUserAvatar,
                       verificationState: .verified,
                       presence: .init(userID: "@u:x", state: .online, lastActiveAgo: 2, currentlyActive: true, receivedAt: .now),
                       typing: .init(members: ["Some User Name"], isDM: true),
                       isConnecting: true,
                       isCapsule: true)
            makeHeader(avatarURL: .mockMXCAvatar, roomSubtitle: "6 members", isConnecting: true, isCapsule: true)
        }
        .padding()
        .previewLayout(.sizeThatFits)
        .previewDisplayName("Connecting")
    }
    
    @ViewBuilder
    static func makeHeader(avatarURL: URL?,
                           roomName: String? = nil,
                           roomSubtitle: String? = nil,
                           userStatus: UserStatus? = nil,
                           verificationState: UserIdentityVerificationState? = nil,
                           historySharingState: RoomHistorySharingState? = nil,
                           presence: UserPresence? = nil,
                           typing: RoomHeaderView.Typing? = nil,
                           isConnecting: Bool = false,
                           isCapsule: Bool = false) -> some View {
        let roomName = roomName ?? (verificationState == nil ? "Some Room Name" : "Some User Name")
        RoomHeaderView(roomName: roomName,
                       roomSubtitle: roomSubtitle,
                       roomAvatar: .room(id: "1",
                                         name: roomName,
                                         avatarURL: avatarURL),
                       dmRecipientDetails: .init(statusEmoji: userStatus?.displayed?.emoji,
                                                 verification: verificationState,
                                                 presence: presence),
                       roomHistorySharingState: historySharingState,
                       typing: typing,
                       isConnecting: isConnecting,
                       isCapsule: isCapsule,
                       mediaProvider: MediaProviderMock(.init())) { }
    }
}

// AGENT-PLATFORM (operator 2026-12-12): a dot leading a status line sits on the middle of its lower-case letters, as in
// Telegram. Centred on the line box it sat at the capitals' middle, so it looked centred beside «Online» and high beside
// «online» or «печатает». The middle comes from the font's own x-height at the reader's text size, so it holds at any
// Dynamic Type size for the scripts that have lower-case letters (Latin, Cyrillic, Greek); beside CJK it sits a little
// under the glyphs' middle.
private struct CentredOnLowercase: ViewModifier {
    let textStyle: UIFont.TextStyle
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// How far above the baseline the middle of a lower-case letter lies.
    static func lowercaseMiddle(of textStyle: UIFont.TextStyle, at dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traits).xHeight / 2
    }

    func body(content: Content) -> some View {
        let middle = Self.lowercaseMiddle(of: textStyle, at: dynamicTypeSize)
        content.alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + middle }
    }
}

extension View {
    /// Puts this view's centre on the middle of the lower-case letters of text in `textStyle`, in an `HStack` aligned
    /// on `.firstTextBaseline`.
    func centredOnLowercase(of textStyle: UIFont.TextStyle) -> some View {
        modifier(CentredOnLowercase(textStyle: textStyle))
    }
}
