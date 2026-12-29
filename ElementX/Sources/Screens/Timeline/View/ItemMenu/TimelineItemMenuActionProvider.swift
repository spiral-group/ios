//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK // AGENT-PLATFORM (1.0.5)

struct TimelineItemMenuActionProvider {
    let timelineItem: RoomTimelineItemProtocol
    let canCurrentUserSendMessage: Bool
    let canCurrentUserRedactSelf: Bool
    let canCurrentUserRedactOthers: Bool
    let canCurrentUserPin: Bool
    let pinnedEventIDs: Set<String>
    let isViewSourceEnabled: Bool
    let areThreadsEnabled: Bool
    let timelineKind: TimelineKind
    let emojiProvider: EmojiProviderProtocol
    /// Whether anyone has read the message, for "Seen by". AGENT-PLATFORM (Brief 0083, question 357)
    var hasReaders = false
    /// AGENT-PLATFORM (1.0.5, posts in clear): the room's encryption, for whether a post may be forwarded.
    var roomEncryption: EncryptionState = .unknown
    
    // swiftlint:disable:next cyclomatic_complexity
    func makeActions() -> TimelineItemMenuActions? {
        guard let item = timelineItem as? EventBasedTimelineItemProtocol else {
            // Don't show a context menu for non-event based items.
            return nil
        }
        
        if timelineItem is StateRoomTimelineItem {
            // Don't show a context menu for state events.
            return nil
        }
        
        if timelineItem is EncryptedRoomTimelineItem {
            return makeEncryptedItemActions()
        }
        
        var actions: [TimelineItemMenuAction] = []
        var secondaryActions: [TimelineItemMenuAction] = []
        
        if timelineKind == .pinned || timelineKind == .media(.mediaFilesScreen) || timelineKind == .media(.pinnedEventsScreen) {
            actions.append(.viewInRoomTimeline)
        }
        
        if canRedactItem(item), let poll = item.pollIfAvailable, !poll.hasEnded, let eventID = item.id.eventID {
            actions.append(.endPoll(pollStartID: eventID))
        }
        
        if item.canBeRepliedTo, canCurrentUserSendMessage {
            // If threads are enabled we will have the dedicated `replyInThread` action
            // so there is no need to make the normal reply use the thread.
            //
            // AGENT-PLATFORM (Brief 0066): read `isThreaded` off the item rather
            // than through a cast to `EventBasedMessageTimelineItemProtocol`.
            // The property is on the base protocol, so the cast never bought
            // anything — but everything that failed it silently replied OUTSIDE
            // the thread it was answering. An Interactive Post is such an item.
            actions.append(.reply(isThread: areThreadsEnabled ? false : item.properties.isThreaded))
            
            if areThreadsEnabled, !timelineKind.isThread {
                actions.append(.replyInThread)
            }
        }
        
        if item.isForwardable(roomEncryption: roomEncryption) { // AGENT-PLATFORM (1.0.5)
            actions.append(.forward(itemID: item.id))
        }
        
        if item.isEditable, canCurrentUserSendMessage {
            if item.supportsMediaCaption {
                if item.hasMediaCaption {
                    actions.append(.editCaption)
                } else {
                    actions.append(.addCaption)
                }
            } else if item is PollRoomTimelineItem {
                actions.append(.editPoll)
            } else if !(item is VoiceMessageRoomTimelineItem) {
                actions.append(.edit)
            }
        }
        
        if item.isRemoteMessage {
            actions.append(.copyPermalink)
        }
        
        if canCurrentUserPin, let eventID = item.id.eventID {
            actions.append(pinnedEventIDs.contains(eventID) ? .unpin : .pin)
        }
        
        if item.isCopyable {
            actions.append(.copy)
            
            if !ProcessInfo.processInfo.isiOSAppOnMac {
                // As of macOS 26.2, the sheet isn't presented, but it is easy enough
                // to select some text and right click on Mac anyway so hide this one.
                actions.append(.translate)
            }
        } else if item.hasMediaCaption {
            actions.append(.copyCaption)
        }
        
        if item.isEditable, item.hasMediaCaption {
            actions.append(.removeCaption)
        }
        
        if item is InteractiveDraftRoomTimelineItem {
            actions.append(.viewDraftCode)
        }
        
        // Not `isEditable`: the SDK says no for every custom msgtype, and the
        // change is made in the post's thread, not in a composer.
        // A post that doesn't open isn't changed either (1.0.5, B3a).
        if item is InteractivePostRoomTimelineItem, item.isOutgoing, item.isRemoteMessage, canCurrentUserSendMessage, item.opensIfAPost(roomEncryption: roomEncryption) {
            actions.append(.editInteractivePost)
        }
        
        if hasReaders {
            actions.append(.seenBy)
        }
        
        if isViewSourceEnabled {
            actions.append(.viewSource)
        }
        
        if !item.isOutgoing {
            secondaryActions.append(.report)
        }
        
        if canRedactItem(item) {
            let isMedia = if case .media = timelineKind {
                true
            } else {
                false
            }
            secondaryActions.append(.redact(isMedia: isMedia))
        }
        
        switch timelineKind {
        case .pinned:
            actions = actions.filter(\.canAppearInPinnedEventsTimeline)
            secondaryActions = secondaryActions.filter(\.canAppearInPinnedEventsTimeline)
        case .media:
            actions.append(.downloadMedia)
            actions = actions.filter(\.canAppearInMediaDetails)
            secondaryActions = secondaryActions.filter(\.canAppearInMediaDetails)
        case .live, .detached, .thread:
            break // viewInRoomTimeline is the only non-room item and was added conditionally.
        }
        
        if item.hasFailedToSend {
            actions = actions.filter(\.canAppearInFailedEcho)
            secondaryActions = secondaryActions.filter(\.canAppearInFailedEcho)
        }
        
        if item.isRedacted {
            actions = actions.filter(\.canAppearInRedacted)
            secondaryActions = secondaryActions.filter(\.canAppearInRedacted)
        }
        
        let isReactable = timelineKind == .live || timelineKind == .detached || timelineKind.isThread ? item.isReactable : false
        
        return .init(isReactable: isReactable, actions: actions, secondaryActions: secondaryActions, emojiProvider: emojiProvider)
    }
    
    private func makeEncryptedItemActions() -> TimelineItemMenuActions? {
        var actions: [TimelineItemMenuAction] = [.copyPermalink]
        
        if hasReaders {
            actions.append(.seenBy)
        }
        
        if isViewSourceEnabled {
            actions.append(.viewSource)
        }
        
        return .init(isReactable: false,
                     actions: actions,
                     secondaryActions: [],
                     emojiProvider: emojiProvider)
    }
    
    private func canRedactItem(_ item: EventBasedTimelineItemProtocol) -> Bool {
        item.isOutgoing ? canCurrentUserRedactSelf : canCurrentUserRedactOthers
    }
}
