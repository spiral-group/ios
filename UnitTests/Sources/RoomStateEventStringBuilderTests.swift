//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import MatrixRustSDK
@testable import Spiral
import Testing

struct RoomStateEventStringBuilderTests {
    private let userID: String
    private let stringBuilder: RoomStateEventStringBuilder
    
    init() {
        userID = "@alice:matrix.org"
        stringBuilder = RoomStateEventStringBuilder(userID: userID)
    }
    
    // MARK: - User Profiles
    
    @Test
    func displayNameChanges() {
        // Changes by you.
        validateDisplayNameChange(senderID: userID, oldName: "Alice", newName: "Bob",
                                  expectedString: L10n.stateEventDisplayNameChangedFromByYou("Alice", "Bob"))
        validateDisplayNameChange(senderID: userID, oldName: "Alice", newName: nil,
                                  expectedString: L10n.stateEventDisplayNameRemovedByYou("Alice"))
        validateDisplayNameChange(senderID: userID, oldName: nil, newName: "Alice",
                                  expectedString: L10n.stateEventDisplayNameSetByYou("Alice"))
        
        // Changes by someone else.
        let senderID = "@bob:matrix.org"
        validateDisplayNameChange(senderID: senderID, oldName: "Bob", newName: "Alice",
                                  expectedString: L10n.stateEventDisplayNameChangedFrom(senderID, "Bob", "Alice"))
        validateDisplayNameChange(senderID: senderID, oldName: "Bob", newName: nil,
                                  expectedString: L10n.stateEventDisplayNameRemoved(senderID, "Bob"))
        validateDisplayNameChange(senderID: senderID, oldName: nil, newName: "Bob",
                                  expectedString: L10n.stateEventDisplayNameSet(senderID, "Bob"))
    }
    
    private func validateDisplayNameChange(senderID: String, oldName: String?, newName: String?, expectedString: String) {
        let sender = TimelineItemSender(id: senderID, displayName: newName)
        let string = stringBuilder.buildProfileChangeString(displayName: newName,
                                                            previousDisplayName: oldName,
                                                            avatarURLString: nil,
                                                            previousAvatarURLString: nil,
                                                            memberID: sender.id,
                                                            memberDisplayName: sender.disambiguatedDisplayName ?? sender.id,
                                                            memberIsYou: sender.id == userID)
        #expect(string == expectedString)
    }
    
    @Test
    func avatarChanges() {
        // Changes by you.
        validateAvatarChange(senderID: userID, oldAvatarURL: "mxc://1", newAvatarURL: "mxc://2",
                             expectedString: L10n.stateEventAvatarUrlChangedByYou)
        validateAvatarChange(senderID: userID, oldAvatarURL: "mxc://1", newAvatarURL: nil,
                             expectedString: L10n.stateEventAvatarUrlChangedByYou)
        validateAvatarChange(senderID: userID, oldAvatarURL: nil, newAvatarURL: "mxc://1",
                             expectedString: L10n.stateEventAvatarUrlChangedByYou)
        
        // Changes by someone else.
        let senderID = "@bob:matrix.org"
        let senderName = "Bob"
        validateAvatarChange(senderID: senderID, senderName: senderName, oldAvatarURL: "mxc://1", newAvatarURL: "mxc://2",
                             expectedString: L10n.stateEventAvatarUrlChanged(senderName))
        validateAvatarChange(senderID: senderID, senderName: senderName, oldAvatarURL: "mxc://1", newAvatarURL: nil,
                             expectedString: L10n.stateEventAvatarUrlChanged(senderName))
        validateAvatarChange(senderID: senderID, senderName: senderName, oldAvatarURL: nil, newAvatarURL: "mxc://1",
                             expectedString: L10n.stateEventAvatarUrlChanged(senderName))
    }
    
    private func validateAvatarChange(senderID: String, senderName: String? = nil,
                                      oldAvatarURL: String?, newAvatarURL: String?,
                                      expectedString: String) {
        // The SDK only includes the display name when it changed, so it is nil for an avatar-only change.
        let sender = TimelineItemSender(id: senderID, displayName: senderName)
        let string = stringBuilder.buildProfileChangeString(displayName: nil,
                                                            previousDisplayName: nil,
                                                            avatarURLString: newAvatarURL,
                                                            previousAvatarURLString: oldAvatarURL,
                                                            memberID: sender.id,
                                                            memberDisplayName: sender.disambiguatedDisplayName ?? sender.id,
                                                            memberIsYou: sender.id == userID)
        #expect(string == expectedString)
    }
    
    // MARK: - Room Info
    
    @Test
    func topicChanges() {
        let you = TimelineItemSender(id: userID, displayName: "Alice")
        let other = TimelineItemSender(id: "@bob:matrix.org", displayName: "Bob")
        
        let newTopic = "New topic"
        var string = stringBuilder.buildString(for: .roomTopic(topic: newTopic), sender: you, isOutgoing: true)
        #expect(string == L10n.stateEventRoomTopicChangedByYou(newTopic))
        string = stringBuilder.buildString(for: .roomTopic(topic: newTopic), sender: other, isOutgoing: false)
        #expect(string == L10n.stateEventRoomTopicChanged(other.displayName ?? "", newTopic))
        
        let emptyTopic = ""
        string = stringBuilder.buildString(for: .roomTopic(topic: emptyTopic), sender: you, isOutgoing: true)
        #expect(string == L10n.stateEventRoomTopicRemovedByYou)
        string = stringBuilder.buildString(for: .roomTopic(topic: emptyTopic), sender: other, isOutgoing: false)
        #expect(string == L10n.stateEventRoomTopicRemoved(other.displayName ?? ""))
        
        string = stringBuilder.buildString(for: .roomTopic(topic: nil), sender: you, isOutgoing: true)
        #expect(string == L10n.stateEventRoomTopicRemovedByYou)
        string = stringBuilder.buildString(for: .roomTopic(topic: nil), sender: other, isOutgoing: false)
        #expect(string == L10n.stateEventRoomTopicRemoved(other.displayName ?? ""))
    }
    
    // MARK: - Room Membership
    
    @Test
    func kickMember() {
        let you = TimelineItemSender(id: userID, displayName: "Alice")
        let other = TimelineItemSender(id: "@bob:matrix.org", displayName: "Bob")
        let banned = TimelineItemSender(id: "@spam:matrix.org", displayName: "I like spam")
        
        let reason = "Spam"
        var string = stringBuilder.buildString(for: .kicked,
                                               reason: reason,
                                               memberUserID: banned.id,
                                               memberDisplayName: banned.displayName,
                                               sender: you,
                                               isOutgoing: true)
        #expect(string == L10n.stateEventRoomRemoveByYouWithReason(banned.displayName ?? banned.id, reason))
        string = stringBuilder.buildString(for: .kicked,
                                           reason: nil,
                                           memberUserID: banned.id,
                                           memberDisplayName: banned.displayName,
                                           sender: you,
                                           isOutgoing: true)
        #expect(string == L10n.stateEventRoomRemoveByYou(banned.displayName ?? banned.id))
        string = stringBuilder.buildString(for: .kicked,
                                           reason: reason,
                                           memberUserID: banned.id,
                                           memberDisplayName: banned.displayName,
                                           sender: other,
                                           isOutgoing: false)
        #expect(string == L10n.stateEventRoomRemoveWithReason(other.displayName ?? other.id, banned.displayName ?? banned.id, reason))
        string = stringBuilder.buildString(for: .kicked,
                                           reason: nil,
                                           memberUserID: banned.id,
                                           memberDisplayName: banned.displayName,
                                           sender: other,
                                           isOutgoing: false)
        #expect(string == L10n.stateEventRoomRemove(other.displayName ?? other.id, banned.displayName ?? banned.id))
    }
    
    @Test
    func banMember() {
        let you = TimelineItemSender(id: userID, displayName: "Alice")
        let other = TimelineItemSender(id: "@bob:matrix.org", displayName: "Bob")
        let banned = TimelineItemSender(id: "@spam:matrix.org", displayName: "I like spam")
        
        let reason = "Spam"
        var string = stringBuilder.buildString(for: .banned,
                                               reason: reason,
                                               memberUserID: banned.id,
                                               memberDisplayName: banned.displayName,
                                               sender: you,
                                               isOutgoing: true)
        #expect(string == L10n.stateEventRoomBanByYouWithReason(banned.displayName ?? banned.id, reason))
        string = stringBuilder.buildString(for: .banned,
                                           reason: nil,
                                           memberUserID: banned.id,
                                           memberDisplayName: banned.displayName,
                                           sender: you,
                                           isOutgoing: true)
        #expect(string == L10n.stateEventRoomBanByYou(banned.displayName ?? banned.id))
        string = stringBuilder.buildString(for: .banned,
                                           reason: reason,
                                           memberUserID: banned.id,
                                           memberDisplayName: banned.displayName,
                                           sender: other,
                                           isOutgoing: false)
        #expect(string == L10n.stateEventRoomBanWithReason(other.displayName ?? other.id, banned.displayName ?? banned.id, reason))
        string = stringBuilder.buildString(for: .banned,
                                           reason: nil,
                                           memberUserID: banned.id,
                                           memberDisplayName: banned.displayName,
                                           sender: other,
                                           isOutgoing: false)
        #expect(string == L10n.stateEventRoomBan(other.displayName ?? other.id, banned.displayName ?? banned.id))
    }

    // MARK: - AGENT-PLATFORM (question 357; W6 § 8): the words of the tools rows Rust reads
    
    // What a row says, who may send it and when it is «you» are Rust's (`spiralToolsStateRow`, its vectors); these pin
    // the words the app gives each line, and that the state branch reaches Rust with the event's state key.
    
    private static let bob = TimelineItemSender(id: "@assistant-bob:matrix.org", displayName: "Bob · assistant")
    
    private static func label(_ kind: String, language: String? = nil) -> SpiralToolLabel {
        spiralToolPublicLabel(kind: kind, targetLanguage: language)
    }
    
    private func words(_ lines: [SpiralToolsRowLine]) -> String {
        stringBuilder.buildSpiralToolsRowString(SpiralToolsRow(lines: lines, isByYou: false), sender: Self.bob)
    }
    
    private var recordCalls: String {
        UntranslatedL10n.screenAgentCapabilitiesCallRecordingTitle
    }
    
    private func translate(_ language: String) -> String {
        UntranslatedL10n.screenAgentToolsListTitleTranslate(TranslationLanguageDisplayName.localizedName(for: language))
    }
    
    private func language(_ code: String) -> String {
        TranslationLanguageDisplayName.localizedName(for: code)
    }
    
    @Test
    func spiralToolsLinesNameTheAgentAndTheTool() {
        #expect(words([.turnedOn(byYou: false, tool: Self.label("call_recording"))])
            == UntranslatedL10n.stateEventSpiralToolOn("Bob · assistant", recordCalls))
        #expect(words([.turnedOff(byYou: false, tool: Self.label("translate", language: "uk"))])
            == UntranslatedL10n.stateEventSpiralToolOff("Bob · assistant", translate("uk")))
        #expect(words([.turnedOffBySystem(tool: Self.label("call_recording"))])
            == UntranslatedL10n.stateEventSpiralToolOffBySystem(recordCalls, "Bob · assistant"))
        #expect(words([.languageChanged(byYou: false, from: "uk", to: "en")])
            == UntranslatedL10n.stateEventSpiralToolLanguageChanged("Bob · assistant", language("uk"), language("en")))
        #expect(words([.changed(byYou: false, tool: Self.label("translate", language: "uk"))])
            == UntranslatedL10n.stateEventSpiralToolChanged("Bob · assistant", translate("uk")))
    }
    
    @Test
    func spiralToolsLinesByYouSayYou() {
        #expect(words([.turnedOn(byYou: true, tool: Self.label("call_recording"))]) == UntranslatedL10n.stateEventSpiralToolOnByYou(recordCalls))
        #expect(words([.turnedOff(byYou: true, tool: Self.label("call_recording"))]) == UntranslatedL10n.stateEventSpiralToolOffByYou(recordCalls))
        #expect(words([.languageChanged(byYou: true, from: "uk", to: "en")])
            == UntranslatedL10n.stateEventSpiralToolLanguageChangedByYou(language("uk"), language("en")))
        #expect(words([.changed(byYou: true, tool: Self.label("translate", language: "uk"))])
            == UntranslatedL10n.stateEventSpiralToolChangedByYou(translate("uk")))
    }
    
    @Test
    func spiralToolsEachLineTakesItsOwnLineInOrder() {
        let row = words([.turnedOff(byYou: false, tool: Self.label("translate", language: "uk")),
                         .turnedOn(byYou: false, tool: Self.label("call_recording"))])
        #expect(row.components(separatedBy: "\n") == [UntranslatedL10n.stateEventSpiralToolOff("Bob · assistant", translate("uk")),
                                                      UntranslatedL10n.stateEventSpiralToolOn("Bob · assistant", recordCalls)])
    }
    
    @Test
    func spiralToolsSnapshotListsEveryToolOrSaysAllOff() {
        #expect(words([.snapshot(tools: [Self.label("translate", language: "uk"), Self.label("call_summary")])])
            == UntranslatedL10n.stateEventSpiralToolsActive("Bob · assistant",
                                                            "\(translate("uk")) · \(UntranslatedL10n.screenAgentCapabilitiesCallSummaryTitle)"))
        #expect(words([.snapshot(tools: [])]) == UntranslatedL10n.stateEventSpiralToolsOff("Bob · assistant"))
    }
    
    @Test
    func spiralToolsUnreadableEventSaysUpdated() {
        #expect(words([.updated]) == UntranslatedL10n.stateEventSpiralToolsUpdated("Bob · assistant"))
    }
    
    @Test
    func spiralToolsNewerKindGetsAGenericName() {
        #expect(words([.turnedOn(byYou: false, tool: Self.label("teleport"))])
            == UntranslatedL10n.stateEventSpiralToolOn("Bob · assistant", UntranslatedL10n.screenAgentToolsListTitleUnknown))
    }
    
    /// The room list's line: the agent's own state key, without the content, reads as «updated».
    @Test
    func spiralToolsStateBranchReadsWithTheStateKey() {
        let line = stringBuilder.buildString(for: .custom(eventType: "com.spiral.tools"), stateKey: "@assistant-bob:matrix.org",
                                             sender: Self.bob, isOutgoing: false)
        #expect(line == UntranslatedL10n.stateEventSpiralToolsUpdated("Bob · assistant"))
        // No state key to give: no row rather than a guess.
        #expect(stringBuilder.buildString(for: .custom(eventType: "com.spiral.tools"), sender: Self.bob, isOutgoing: false) == nil)
    }
}
