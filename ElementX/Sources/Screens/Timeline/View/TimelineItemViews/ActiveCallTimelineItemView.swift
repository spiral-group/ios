//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import Foundation
import SwiftUI

/// A reusable view component for rendering active call notifications.
/// This view displays information about an ongoing call including participants, duration, and a join button.
struct ActiveCallTimelineItemView: View {
    @Environment(\.timelineContext) private var context
    // AGENT-PLATFORM (1.0.5, SDK spiral.5): whether THIS device is in the room's call, the one fact Rust's `canJoin`
    // leaves to the app.
    @Environment(\.isInRoomCallOnThisDevice) private var isInCallHere
    
    let isDM: Bool
    let isVoiceCall: Bool
    let activeMembers: [String]
    let sender: TimelineItemSender
    var isOutgoing = false // AGENT-PLATFORM (Brief 0083, question 359)
    // AGENT-PLATFORM (1.0.5, SDK spiral.5): Rust's `can_join`, somebody other than the own user is in the call.
    // Join shows when there is and this device isn't in it: the own user's other device in the call no longer hides it.
    let canJoin: Bool
    let callStartTimestamp: Date?
    // AGENT-PLATFORM (1.0.5): Rust's (`SpiralCallOutcome.running`): whether the call is a group call, and whether
    // only its caller is in it.
    let isGroup: Bool
    let isCallerAlone: Bool
    
    static let maxAvatars = 3
    
    private var avatars: [StackedAvatarInfo] {
        activeMembers
            .prefix(ActiveCallTimelineItemView.maxAvatars)
            .map { userID in
                let member = context?.viewState.member(userID) // AGENT-PLATFORM (Brief 0083, question 359)
                return StackedAvatarInfo(url: member?.avatarURL, name: member?.displayName, contentID: userID)
            }
    }
    
    private var extraGroupLabel: String {
        if isCallerAlone { // AGENT-PLATFORM (1.0.5): one's own call nobody joined yet reads as the title does.
            return isOutgoing ? UntranslatedL10n.screenNativeCallTileOutgoing : L10n.commonUserStartedACall(sender.displayName ?? sender.id)
        } else {
            return L10n.screenTimelineActiveCallJoinedCount(activeMembers.count) // AGENT-PLATFORM (1.0.5): people, not devices.
        }
    }
    
    // AGENT-PLATFORM (Brief 0063; 1.0.5): the tile describes the CALL, not the room, as Rust decided it.
    private var title: String {
        CallNotificationRoomTimelineItem.activeTitle(isGroup: isGroup, isCallerAlone: isCallerAlone, isOutgoing: isOutgoing,
                                                     senderName: sender.displayName ?? sender.id)
    }
    
    // AGENT-PLATFORM (Brief 0083, question 359): a bubble on the side of whoever called, as an ended call is.
    var body: some View {
        TimelineCallBubble(sender: sender,
                           isDM: isDM,
                           isOutgoing: isOutgoing,
                           icon: isVoiceCall ? \.voiceCallSolid : \.videoCallSolid,
                           title: title) {
            StackedAvatarsView(overlap: 6,
                               lineWidth: 1,
                               avatars: avatars,
                               avatarSize: .user(on: .readReceipt),
                               mediaProvider: context?.mediaProvider)
                .padding(-1)
            
            if isGroup { // AGENT-PLATFORM (Brief 0063; 1.0.5)
                Text(extraGroupLabel)
            }
            
            callTimer
                .monospacedDigit()
        } accessory: {
            if canJoin, !isInCallHere {
                joinButton
            }
        }
    }
    
    @ViewBuilder
    private var joinButton: some View {
        let button = Button { context?.send(viewAction: .joinActiveCall(isVoiceCall: isVoiceCall)) } label: {
            Text(L10n.actionJoin)
                .font(.compound.bodyMDSemibold)
                .frame(maxWidth: .infinity)
                .foregroundStyle(isOutgoing ? OwnBubbleInk.solid.onStrongFill : .compound.textOnSolidPrimary)
                .padding(.vertical, 8)
                .background(isOutgoing ? OwnBubbleInk.solid.strongFill : .compound.bgActionPrimaryRest, in: .capsule)
                .contentShape(.capsule)
        }
        
        button.buttonStyle(.plain)
    }
    
    @ViewBuilder
    private var callTimer: some View {
        if let callStartTimestamp {
            if ProcessInfo.isRunningTests {
                Text("0:00") // A slow runner can take more than a second to record the snapshot 🤦‍♂️
            } else {
                Text(callStartTimestamp, style: .timer)
            }
        }
    }
}

// MARK: - Previews

struct ActiveCallTimelineItemView_Previews: PreviewProvider, TestablePreview {
    static let viewModel = TimelineViewModel.mock
    
    static let twoMembers = [
        "@alice:example.org",
        "@bob:example.org"
    ]
    
    static let memberIDs = [
        "@alice:example.org",
        "@bob:example.org",
        "@charlie:example.org",
        "@dave:example.org",
        "@joe:example.org",
        "@jackie:example.org"
    ]
    
    static var previews: some View {
        VStack(spacing: 0) {
            // Single member
            ActiveCallTimelineItemView(isDM: false,
                                       isVoiceCall: false,
                                       activeMembers: ["@alice:example.org"],
                                       sender: .init(id: "@alice:example.org", displayName: "Alice"),
                                       canJoin: true,
                                       callStartTimestamp: Date(),
                                       isGroup: true,
                                       isCallerAlone: true)
            
            Divider()
            
            // Multiple members
            ActiveCallTimelineItemView(isDM: false,
                                       isVoiceCall: false,
                                       activeMembers: memberIDs,
                                       sender: .init(id: "@sender:localhost"),
                                       canJoin: true,
                                       callStartTimestamp: nil,
                                       isGroup: true,
                                       isCallerAlone: false)
            
            Divider()
            
            // Voice call
            ActiveCallTimelineItemView(isDM: false,
                                       isVoiceCall: true,
                                       activeMembers: memberIDs,
                                       sender: .init(id: "@sender:localhost"),
                                       canJoin: true,
                                       callStartTimestamp: nil,
                                       isGroup: true,
                                       isCallerAlone: false)
            
            Divider()
            
            // DM
            ActiveCallTimelineItemView(isDM: true,
                                       isVoiceCall: false,
                                       activeMembers: twoMembers,
                                       sender: .init(id: "@sender:localhost"),
                                       canJoin: true,
                                       callStartTimestamp: nil,
                                       isGroup: false,
                                       isCallerAlone: false)
            
            Divider()
            
            // DM with single member
            ActiveCallTimelineItemView(isDM: true,
                                       isVoiceCall: false,
                                       activeMembers: ["@sender:localhost"],
                                       sender: .init(id: "@sender:localhost", displayName: "John"),
                                       canJoin: true,
                                       callStartTimestamp: nil,
                                       isGroup: false,
                                       isCallerAlone: true)
        }
        .padding()
        .environmentObject(viewModel.context)
    }
}

// AGENT-PLATFORM (1.0.5, SDK spiral.5): set by the room screen from CallKit's ongoing call, so the call tile hides Join
// only while this device is in the call.
extension EnvironmentValues {
    @Entry var isInRoomCallOnThisDevice = false
}
