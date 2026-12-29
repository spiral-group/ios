//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import Intents
import MatrixRustSDK
import SwiftUI
import UserNotifications
import Version

nonisolated struct NotificationContentBuilder {
    let messageEventStringBuilder: RoomMessageEventStringBuilder
    let userSession: NSEUserSessionProtocol
    /// Whether another signed in account has joined the notification's room too.
    let isRoomJoinedByOtherAccounts: Bool
    /// AGENT-PLATFORM (1.0.5, Q11): the names the other signed-in accounts show (`shownAccountName`), so two that would
    /// read the same are told apart.
    let otherAccountNames: Set<String>
    
    /// Process the given notification item proxy
    /// - Parameters:
    ///   - notificationItem: The notification item
    ///   - mediaProvider: Media provider to process also media. May be passed nil to ignore media operations.
    /// - Returns: A notification content object if the notification should be displayed. Otherwise nil.
    func process(notificationContent: inout UNMutableNotificationContent,
                 notificationItem: NotificationItemProxyProtocol,
                 mediaProvider: MediaProviderProtocol) async {
        notificationContent.receiverID = notificationItem.receiverID
        notificationContent.roomID = notificationItem.roomID
        notificationContent.threadRootEventID = notificationItem.threadRootEventID
        
        switch notificationItem.event {
        case .timeline(let event):
            notificationContent.eventID = event.eventId()
            notificationContent.eventDate = Date(timeIntervalSince1970: TimeInterval(event.timestamp()) / 1000)
        case .invite, .none:
            notificationContent.eventID = nil
        }
        
        // So that the UI groups notification that are received for the same room/thread but also for the same user
        let threadIdentifier = if userSession.threadsEnabled, let threadRootEventID = notificationItem.threadRootEventID {
            // If a threaded message we group notifications also by thread root id
            "\(notificationItem.receiverID)\(notificationItem.roomID)\(threadRootEventID)"
        } else {
            // otherwise only by room and receiver id
            "\(notificationItem.receiverID)\(notificationItem.roomID)"
        }
        // Removing the @ fixes an iOS bug where the notification crashes if the mute button is tapped
        notificationContent.threadIdentifier = threadIdentifier.replacingOccurrences(of: "@", with: "")
        
        MXLog.info("isNoisy: \(notificationItem.isNoisy)")
        notificationContent.sound = notificationItem.isNoisy ? userSession.userSettings.account.notificationSound : nil
        
        switch notificationItem.event {
        case .none:
            processEmpty(&notificationContent)
        case .invite:
            await processInvited(notificationContent: &notificationContent,
                                 notificationItem: notificationItem,
                                 mediaProvider: mediaProvider)
        case .timeline(let event):
            switch try? event.content() {
            case .messageLike(let messageContent):
                await processAsMessage(notificationContent: &notificationContent,
                                       notificationItem: notificationItem,
                                       mediaProvider: mediaProvider)
                
                switch messageContent {
                case .roomMessage(let messageType, _):
                    await processRoomMessage(notificationContent: &notificationContent,
                                             notificationItem: notificationItem,
                                             messageType: messageType,
                                             mediaProvider: mediaProvider)
                case .poll(let question):
                    notificationContent.body = L10n.commonPollSummary(question)
                case .callInvite:
                    notificationContent.body = L10n.commonUnsupportedCall
                case .rtcNotification:
                    notificationContent.body = L10n.notificationIncomingCall
                default:
                    processEmpty(&notificationContent)
                }
            case .state(let stateContent):
                switch stateContent {
                case .beaconInfo:
                    await processAsMessage(notificationContent: &notificationContent,
                                           notificationItem: notificationItem,
                                           mediaProvider: mediaProvider)
                    notificationContent.body = L10n.notificationLiveLocationStartedBody
                default:
                    processEmpty(&notificationContent)
                }
            case .none:
                // AGENT-PLATFORM (§ 5.73): «Your move · emm2 placed O», from
                // the sender, in the room, as a mention — and a tap opens the
                // room on the post the move was made in (§ 5.82).
                if let action = notificationItem.spiralAction {
                    await processAsMessage(notificationContent: &notificationContent,
                                           notificationItem: notificationItem,
                                           mediaProvider: mediaProvider)
                    notificationContent.body = action.body
                    notificationContent.spiralPostEventID = action.postEventID
                } else {
                    processEmpty(&notificationContent)
                }
            }
        }

        // AGENT-PLATFORM (Brief 0043 P6, ADR-0057): consent notifications
        // no longer ride m.room.message carriers — they arrive as Spiral
        // direct pushes handled in NotificationServiceExtension before any
        // SDK work (SpiralPushContentBuilder). The message-marker decorator
        // is retired.
        
        switch notificationItem.event {
        case .invite:
            break // Its receiver hasn't joined the room yet.
        case .timeline, .none:
            if isRoomJoinedByOtherAccounts {
                // The room alone doesn't tell which of the accounts in it received the notification.
                // AGENT-PLATFORM (1.0.5, Q11): named as people know it, «(Olena)», rather than by its Matrix ID.
                let account = Self.accountName(userID: notificationItem.receiverID,
                                               displayName: userSession.userSettings.account.nseDisplayNameSnapshot,
                                               otherAccountNames: otherAccountNames)
                notificationContent.body = "(\(account))\n\(notificationContent.body)"
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11): the receiving account in the two-account prefix: the name it shows, or its whole ID
    /// when another signed-in account shows the same name, whatever its case.
    static func accountName(userID: String, displayName: String?, otherAccountNames: Set<String>) -> String {
        let name = shownAccountName(userID: userID, displayName: displayName)
        let isShared = otherAccountNames.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
        return isShared ? userID : name
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11): the name an account shows by itself: its display name as the app last saw it, on one
    /// line, else its ID's localpart, each capped at `maxAccountNameLength` with «…»; else its whole ID.
    static func shownAccountName(userID: String, displayName: String?) -> String {
        let oneLine = displayName?.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if let oneLine, !oneLine.isEmpty {
            return capped(oneLine)
        }
        guard userID.hasPrefix("@"), let localpart = userID.dropFirst().split(separator: ":", omittingEmptySubsequences: false).first,
              !localpart.isEmpty else {
            return userID
        }
        return capped(String(localpart))
    }
    
    static let maxAccountNameLength = 32
    
    private static func capped(_ name: String) -> String {
        guard name.count > maxAccountNameLength else { return name }
        return name.prefix(maxAccountNameLength - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
    
    // MARK: - Private
    
    private func processEmpty(_ notificationContent: inout UNMutableNotificationContent) {
        notificationContent.title = InfoPlistReader(bundle: .app).bundleDisplayName
        notificationContent.body = L10n.notification
        notificationContent.categoryIdentifier = NotificationConstants.Category.message
    }
    
    private func processInvited(notificationContent: inout UNMutableNotificationContent,
                                notificationItem: NotificationItemProxyProtocol,
                                mediaProvider: MediaProviderProtocol) async {
        notificationContent.categoryIdentifier = NotificationConstants.Category.invite
        
        notificationContent.body = if notificationItem.isDM {
            L10n.notificationInviteBody
        } else if notificationItem.isRoomSpace {
            L10n.notificationSpaceInviteBody
        } else {
            L10n.notificationRoomInviteBody
        }
        
        let name = notificationItem.senderDisplayName ?? notificationItem.roomDisplayName
        await addCommunicationContext(notificationContent: &notificationContent,
                                      senderID: notificationItem.senderID,
                                      senderAvatarDisplayName: name,
                                      senderDisplayName: name,
                                      icon: icon(for: notificationItem),
                                      forcePlaceholder: userSession.inviteAvatarsVisibility == .off,
                                      mediaProvider: mediaProvider)
    }
    
    private func processAsMessage(notificationContent: inout UNMutableNotificationContent,
                                  notificationItem: NotificationItemProxyProtocol,
                                  mediaProvider: MediaProviderProtocol) async {
        notificationContent.title = notificationItem.senderDisplayName ?? notificationItem.roomDisplayName
        if notificationContent.title != notificationItem.roomDisplayName {
            notificationContent.subtitle = notificationItem.roomDisplayName
        }
        notificationContent.categoryIdentifier = NotificationConstants.Category.message
        
        let senderAvatarDisplayName = if let displayName = notificationItem.senderDisplayName {
            displayName
        } else {
            notificationItem.senderID
        }
        
        let senderDisplayName = notificationItem.hasMention ? L10n.notificationSenderMentionReply(senderAvatarDisplayName) : senderAvatarDisplayName
        
        await addCommunicationContext(notificationContent: &notificationContent,
                                      senderID: notificationItem.senderID,
                                      senderAvatarDisplayName: senderAvatarDisplayName,
                                      senderDisplayName: senderDisplayName,
                                      icon: icon(for: notificationItem),
                                      mediaProvider: mediaProvider)
    }
    
    private func icon(for notificationItem: NotificationItemProxyProtocol) -> NotificationIcon {
        if notificationItem.isDM {
            if userSession.threadsEnabled, let threadRootEventID = notificationItem.threadRootEventID {
                .init(mediaSource: notificationItem.senderAvatarMediaSource,
                      groupInfo: .init(avatarDisplayName: notificationItem.senderDisplayName ?? notificationItem.senderID,
                                       displayName: L10n.commonThread,
                                       id: "\(notificationItem.roomID)\(threadRootEventID)"))
            } else {
                .init(mediaSource: notificationItem.senderAvatarMediaSource, groupInfo: nil)
            }
        } else {
            if userSession.threadsEnabled, let threadRootEventID = notificationItem.threadRootEventID {
                .init(mediaSource: notificationItem.roomAvatarMediaSource,
                      groupInfo: .init(avatarDisplayName: notificationItem.roomDisplayName,
                                       displayName: L10n.notificationThreadInRoom(notificationItem.roomDisplayName),
                                       id: "\(notificationItem.roomID)\(threadRootEventID)"))
            } else {
                .init(mediaSource: notificationItem.roomAvatarMediaSource,
                      groupInfo: .init(avatarDisplayName: notificationItem.roomDisplayName,
                                       displayName: notificationItem.roomDisplayName,
                                       id: notificationItem.roomID))
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, operator 2026-12-27): «From Bob: …», words this server's agent passes on. The title is the
    /// assistant's, so without the name, or on a line of their own, somebody's words could read as the card «Sign-in
    /// phrase changed».
    private static func passedOnNote(in messageType: MessageType, notificationItem: NotificationItemProxyProtocol) -> String? {
        guard case .other(let msgtype, _, let data) = messageType,
              SpiralAgentID.isLocalAgent(notificationItem.senderID, ownUserID: notificationItem.receiverID),
              case .relayedToOwner(let note, let fromUserID, let fromDisplayName, _) = SpiralNotice(msgtype: msgtype, data: data)?.kind else {
            return nil
        }
        // Isolated, or a right-to-left name would reorder the words around it.
        let name = "\u{2068}\(fromDisplayName.flatMap(passedOnName) ?? fromUserID)\u{2069}"
        let title = SpiralNotice.relayedTitle(fromUserID: fromUserID, ownUserID: notificationItem.receiverID, displayName: name)
        return "\(title): \(onOneLine(note))"
    }
    
    /// The asker's name before a colon: one line, not long; nil when it shows nothing.
    static func passedOnName(_ displayName: String) -> String? {
        let name = onOneLine(displayName)
        // U+2800 is a braille cell without dots, the one blank that Unicode doesn't call ignorable.
        let isSeen = name.unicodeScalars.contains { !$0.properties.isDefaultIgnorableCodePoint && !$0.properties.isWhitespace && $0.value != 0x2800 }
        return isSeen ? capped(name) : nil
    }
    
    /// Somebody's text with every run of white space as one space, without control and direction characters. The joiners
    /// stay, Persian and emoji are written with them, and so do the tags of the flags.
    static func onOneLine(_ text: String) -> String {
        let oneLine = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return String(String.UnicodeScalarView(oneLine.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control: false
            case .format: (0x200C...0x200D).contains(scalar.value) || (0xE0020...0xE007F).contains(scalar.value)
            default: true
            }
        })).trimmingCharacters(in: .whitespaces)
    }
    
    private func processRoomMessage(notificationContent: inout UNMutableNotificationContent,
                                    notificationItem: NotificationItemProxyProtocol,
                                    messageType: MessageType,
                                    mediaProvider: MediaProviderProtocol) async {
        let displayName = notificationItem.senderDisplayName ?? notificationItem.roomDisplayName
        // AGENT-PLATFORM: the sender decides whether a notice reads as one.
        notificationContent.body = String(messageEventStringBuilder.buildAttributedString(for: messageType, senderID: notificationItem.senderID, senderDisplayName: displayName, isOutgoing: false).characters)
        if let passedOnNote = Self.passedOnNote(in: messageType, notificationItem: notificationItem) {
            notificationContent.body = passedOnNote
        }
        
        let timelineMediaVisibility = await userSession.mediaPreviewVisibility
        guard timelineMediaVisibility == .on ||
            (timelineMediaVisibility == .private && notificationItem.isRoomPrivate)
        else {
            return
        }
        
        switch messageType {
        case .image(content: let content):
            await addMediaAttachment(notificationContent: &notificationContent,
                                     using: mediaProvider,
                                     mediaSource: .init(source: content.source,
                                                        mimeType: content.info?.mimetype))
        case .audio(content: let content):
            await addMediaAttachment(notificationContent: &notificationContent,
                                     using: mediaProvider,
                                     mediaSource: .init(source: content.source,
                                                        mimeType: content.info?.mimetype))
        case .video(content: let content):
            await addMediaAttachment(notificationContent: &notificationContent,
                                     using: mediaProvider,
                                     mediaSource: .init(source: content.source,
                                                        mimeType: content.info?.mimetype))
        case .gallery(content: let content):
            // A notification can only show one attachment, so the gallery is represented by its first.
            if let mediaSource = content.itemtypes.firstPreviewableMediaSource {
                await addMediaAttachment(notificationContent: &notificationContent,
                                         using: mediaProvider,
                                         mediaSource: mediaSource)
            }
        default:
            break
        }
    }
    
    private func addMediaAttachment(notificationContent: inout UNMutableNotificationContent,
                                    using mediaProvider: MediaProviderProtocol,
                                    mediaSource: MediaSourceProxy) async {
        switch await mediaProvider.loadFileFromSource(mediaSource) {
        case .success(let file):
            do {
                guard let url = file.url else {
                    MXLog.error("Couldn't add media attachment: URL is nil")
                    return
                }
                
                let identifier = ProcessInfo.processInfo.globallyUniqueString
                let newURL = try FileManager.default.copyFileToTemporaryDirectory(file: url, with: "\(identifier).\(url.pathExtension)")
                let attachment = try UNNotificationAttachment(identifier: identifier,
                                                              url: newURL,
                                                              options: nil)
                
                notificationContent.attachments.append(attachment)
            } catch {
                MXLog.error("Couldn't add media attachment:: \(error)")
                return
            }
        case .failure(let error):
            MXLog.error("Couldn't load the file for media attachment: \(error)")
        }
    }
    
    private func addCommunicationContext(notificationContent: inout UNMutableNotificationContent,
                                         senderID: String,
                                         senderAvatarDisplayName: String,
                                         senderDisplayName: String,
                                         icon: NotificationIcon,
                                         forcePlaceholder: Bool = false,
                                         mediaProvider: MediaProviderProtocol) async {
        var fetchedImage: INImage?
        let image: INImage
        if !forcePlaceholder,
           let mediaSource = icon.mediaSource {
            switch await mediaProvider.loadThumbnailForSource(source: mediaSource, size: .init(width: 100, height: 100)) {
            case .success(let data):
                fetchedImage = INImage(imageData: data)
            case .failure(let error):
                MXLog.error("Couldn't add sender icon: \(error)")
            }
        }
        
        if let fetchedImage {
            image = fetchedImage
        } else if let data = await Self.getPlaceholderAvatarImageData(name: icon.groupInfo?.avatarDisplayName ?? senderAvatarDisplayName,
                                                                      id: icon.groupInfo?.id ?? senderID) {
            image = INImage(imageData: data)
        } else {
            image = INImage(named: "")
        }
        
        let senderHandle = INPersonHandle(value: senderID, type: .unknown)
        let sender = INPerson(personHandle: senderHandle,
                              nameComponents: nil,
                              displayName: senderDisplayName,
                              image: !icon.shouldDisplayAsGroup ? image : nil,
                              contactIdentifier: nil,
                              customIdentifier: nil)
        
        // The account that received the notification, so a share made from its suggestion uses that account.
        let meHandle = INPersonHandle(value: notificationContent.receiverID, type: .unknown)
        let me = INPerson(personHandle: meHandle, nameComponents: nil, displayName: nil, image: nil, contactIdentifier: nil, customIdentifier: nil, isMe: true)
        
        // A group name and a second recipient are required to show the group name as subtitle.
        var speakableGroupName: INSpeakableString?
        var recipients = [me]
        if let groupInfo = icon.groupInfo {
            speakableGroupName = INSpeakableString(spokenPhrase: groupInfo.displayName)
            recipients = [sender, me]
        }
        
        let intent = INSendMessageIntent(recipients: recipients,
                                         outgoingMessageType: .outgoingMessageText,
                                         content: nil,
                                         speakableGroupName: speakableGroupName,
                                         conversationIdentifier: notificationContent.roomID,
                                         serviceName: nil,
                                         sender: sender,
                                         attachments: nil)
        if speakableGroupName != nil {
            intent.setImage(image, forParameterNamed: \.speakableGroupName)
        }
        
        // Use the intent to initialize the interaction.
        let interaction = INInteraction(intent: intent, response: nil)
        
        // Interaction direction is incoming because the user is
        // receiving this message.
        interaction.direction = .incoming
        
        // Donate the interaction before updating notification content.
        if !ProcessInfo.isRunningTests {
            try? await interaction.donate()
        }
        
        // Update notification content before displaying the
        // communication notification.
        if let updatedContent = try? notificationContent.updating(from: intent) {
            // swiftlint:disable:next force_cast
            let content = updatedContent.mutableCopy() as! UNMutableNotificationContent
            notificationContent = content
        }
    }
    
    @MainActor
    static func getPlaceholderAvatarImageData(name: String, id: String) async -> Data? {
        // The version value is used in case the design of the placeholder is updated to force a replacement
        let prefix = "notification_placeholderV10" // AGENT-PLATFORM (Brief 0083, decision 328): the monogram replaced Element's pastel letter.
        
        let fileName = "\(prefix)_\(name)_\(id).png"
        if let data = try? Data(contentsOf: URL.temporaryDirectory.appendingPathComponent(fileName)) {
            MXLog.info("Found existing notification icon placeholder")
            return data
        }
        
        MXLog.info("Generating notification icon placeholder")
        
        let data = Avatars.generatePlaceholderAvatarImageData(name: name, id: id, size: .init(width: 50, height: 50))
        
        if let data {
            do {
                // cache image data
                try FileManager.default.writeDataToTemporaryDirectory(data: data, fileName: fileName)
            } catch {
                MXLog.error("Could not store placeholder image")
                return data
            }
        }
        
        return data
    }
}

private nonisolated struct NotificationIcon {
    struct GroupInfo {
        let avatarDisplayName: String
        let displayName: String
        let id: String
    }
    
    let mediaSource: MediaSourceProxy?
    /// Required as the key to set images for groups
    let groupInfo: GroupInfo?
    
    var shouldDisplayAsGroup: Bool {
        groupInfo != nil
    }
}

private nonisolated extension [GalleryItemType] {
    /// The media source of the first attachment that a notification is able to show, skipping the
    /// types that it can't such as documents.
    var firstPreviewableMediaSource: MediaSourceProxy? {
        for itemType in self {
            switch itemType {
            case .image(let content):
                return .init(source: content.source, mimeType: content.info?.mimetype)
            case .video(let content):
                return .init(source: content.source, mimeType: content.info?.mimetype)
            case .audio(let content):
                return .init(source: content.source, mimeType: content.info?.mimetype)
            case .file, .other:
                continue
            }
        }
        
        return nil
    }
}
