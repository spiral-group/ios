//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: Brief 0073 — client-rendered notices.
//

@testable import Spiral
import SwiftUI
import Testing

struct SpiralNoticeTests {
    private let referral = #"{"com.spiral.notice":{"kind":"referral_joined","joined_user_id":"@diana:spiral.md"}}"#
    
    @Test
    func onlyAFailedReplyReadsAsAFailure() throws {
        let failed = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"reply_failed"}}"#))
        let referred = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: referral))
        
        #expect(failed.kind.isFailure)
        #expect(!referred.kind.isFailure)
    }
    
    @Test
    func readsTheReferralNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: referral))
        #expect(notice.kind == .referralJoined(joinedUserID: "@diana:spiral.md", joinedDisplayName: nil))
        #expect(notice.plainText == UntranslatedL10n.noticeReferralJoined("@diana:spiral.md"))
    }
    
    // Brief 0073 re-run: the card names the person, not the MXID, when the
    // server could read their profile.
    @Test
    func theReferralNoticeNamesTheNewcomer() throws {
        let data = #"{"com.spiral.notice":{"kind":"referral_joined","joined_user_id":"@diana:spiral.md","joined_display_name":"Diana"}}"#
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: data))
        #expect(notice.kind == .referralJoined(joinedUserID: "@diana:spiral.md", joinedDisplayName: "Diana"))
        #expect(notice.plainText == UntranslatedL10n.noticeReferralJoined("Diana"))
        
        let blank = #"{"com.spiral.notice":{"kind":"referral_joined","joined_user_id":"@diana:spiral.md","joined_display_name":"  "}}"#
        #expect(try #require(SpiralNotice(msgtype: "com.spiral.notice", data: blank)).plainText == UntranslatedL10n.noticeReferralJoined("@diana:spiral.md"))
    }
    
    @Test
    func readsTheWelcome() throws {
        let data = #"{"com.spiral.notice":{"kind":"welcome","owner_display_name":"Alice","agent_display_name":"Alice's Assistant","behavior":"personal_assistant"}}"#
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: data))
        #expect(notice.kind == .welcome(ownerDisplayName: "Alice", agentDisplayName: "Alice's Assistant", behavior: "personal_assistant"))
        #expect(notice.plainText == UntranslatedL10n.noticeWelcomeTitle("Alice"))
        // A welcome without names is not one.
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"welcome","owner_display_name":"Alice"}}"#) == nil)
    }
    
    // Brief 0075.
    @Test
    func readsThePhraseChangedNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"phrase_changed","device_name":"Spiral на iPhone 15"}}"#))
        #expect(notice.kind == .phraseChanged(deviceName: "Spiral на iPhone 15"))
        #expect(notice.plainText == UntranslatedL10n.noticePhraseChangedTitle)
        // Cards posted before the device was known, or with a blank name.
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"phrase_changed"}}"#)?.kind == .phraseChanged(deviceName: nil))
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"phrase_changed","device_name":"  "}}"#)?.kind == .phraseChanged(deviceName: nil))
    }
    
    // 1.0.3: Sign in with Apple added to the account. It names no device, even one the server sends.
    @Test
    func readsTheAppleLinkedNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"apple_linked"}}"#))
        #expect(notice.kind == .appleLinked)
        #expect(notice.kind.wireName == "apple_linked")
        #expect(notice.plainText == UntranslatedL10n.noticeAppleLinkedTitle)
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"apple_linked","device_name":"Spiral на iPhone 15"}}"#)?.kind == .appleLinked)
        #expect(!UntranslatedL10n.noticeAppleLinkedBody.isEmpty)
    }
    
    // 1.0.4 (G7): Sign in with Google added to the account; like Apple's, it names no device.
    @Test("The google_linked notice reads as its own card, with the honest body")
    func readsTheGoogleLinkedNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"google_linked"}}"#))
        #expect(notice.kind == .googleLinked)
        #expect(notice.kind.wireName == "google_linked")
        #expect(notice.plainText == "Sign in with Google added")
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"google_linked","device_name":"Spiral на iPhone 15"}}"#)?.kind == .googleLinked)
        #expect(UntranslatedL10n.noticeGoogleLinkedBody == "If it wasn't you, open Security and set a new sign-in phrase (if you have none, add one, then change it): that disconnects Google.")
    }
    
    @Test("The google_linked card renders")
    @MainActor
    func rendersTheGoogleLinkedCard() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"google_linked"}}"#))
        let card = SpiralNoticeRoomTimelineView(timelineItem: .init(id: .randomEvent,
                                                                    timestamp: .mock,
                                                                    sender: .init(id: "@assistant-alice:spiral.md", displayName: "Alice's Assistant"),
                                                                    notice: notice))
        let renderer = ImageRenderer(content: card.frame(width: 390))
        let image = try #require(renderer.uiImage)
        #expect(image.size.height > 40)
    }
    
    // 1.0.5 (ADR-0100). The server sends no variables; a number or a name that came all the same is not on the card.
    @Test("The phone_number_moved notice reads as its own card, in the approved words, with no number and nobody named")
    @MainActor
    func readsThePhoneNumberMovedNotice() throws {
        let data = #"{"com.spiral.notice":{"kind":"phone_number_moved"}}"#
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: data))
        #expect(notice.kind.wireName == "phone_number_moved")
        #expect(!notice.kind.isFailure)
        #expect(notice.plainText == "Your phone number moved")
        let withMore = #"{"com.spiral.notice":{"kind":"phone_number_moved","phone_number":"+380501112233","user_id":"@bob:spiral.md"}}"#
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: withMore) == notice)

        let card = SpiralNoticeRoomTimelineView(timelineItem: .init(id: .randomEvent,
                                                                    timestamp: .mock,
                                                                    sender: .init(id: "@assistant-alice:spiral.md", displayName: "Alice's Assistant"),
                                                                    notice: notice))
        let image = try #require(ImageRenderer(content: card.frame(width: 390)).uiImage)
        #expect(image.size.height > 40)
    }
    
    // Brief 0079 — the notices the server used to write in English.
    @Test
    func readsTheReplyFailedNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"reply_failed"}}"#))
        #expect(notice.kind == .replyFailed)
        #expect(notice.plainText == UntranslatedL10n.noticeReplyFailedTitle)
    }
    
    // Decision 2026-12-19: after the agent made the change, a failed reply says it was done, not "send it again".
    @Test("A failed reply after a change reads as done, in the operator's words")
    func readsTheActionDoneReplyFailedNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"action_done_reply_failed"}}"#))
        #expect(notice.kind == .actionDoneReplyFailed)
        #expect(notice.kind.wireName == "action_done_reply_failed")
        #expect(notice.plainText == UntranslatedL10n.noticeActionDoneReplyFailedTitle)
        #expect(!notice.kind.isFailure, "the change was made, so the card isn't the failure's red")
        
        #expect(try untranslatedString("notice_action_done_reply_failed_title", language: "en") == "Done, no reply")
        #expect(try untranslatedString("notice_action_done_reply_failed_title", language: "uk") == "Зроблено, без відповіді")
        #expect(try untranslatedString("notice_action_done_reply_failed_body", language: "en") == "Done, but I couldn't reply. No need to send it again.")
        #expect(try untranslatedString("notice_action_done_reply_failed_body", language: "uk") == "Зроблено, але я не зміг відповісти. Не надсилайте повторно.")
    }
    
    // Coverage walk F7: a reply the content check held back is its own card, not "send it again".
    @Test
    func readsTheReplyWithheldNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"reply_withheld"}}"#))
        #expect(notice.kind == .replyWithheld)
        #expect(notice.kind.wireName == "reply_withheld")
        #expect(notice.plainText == UntranslatedL10n.noticeReplyWithheldTitle)
        #expect(!UntranslatedL10n.noticeReplyWithheldBody.localizedCaseInsensitiveContains("again"))
    }
    
    @Test
    func readsTheBudgetNoticeAndItsResetTime() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice",
                                               data: #"{"com.spiral.notice":{"kind":"ai_budget_reached","resets_at":"2026-10-11T00:00:00Z"}}"#))
        #expect(notice.kind == .aiBudgetReached(resetsAt: Date(timeIntervalSince1970: 1_791_676_800)))
        // A reset time it cannot read is no budget notice.
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"ai_budget_reached","resets_at":"tomorrow"}}"#) == nil)
    }
    
    @Test
    func readsThePassAlongNoticeWithTheOwnersGreetingOnlyWhenWritten() throws {
        let plain = try #require(SpiralNotice(msgtype: "com.spiral.notice",
                                              data: #"{"com.spiral.notice":{"kind":"message_passed_to_owner","owner_display_name":"Alice"}}"#))
        #expect(plain.kind == .messagePassedToOwner(ownerDisplayName: "Alice", greeting: nil))
        let greeted = try #require(SpiralNotice(msgtype: "com.spiral.notice",
                                                data: #"{"com.spiral.notice":{"kind":"message_passed_to_owner","owner_display_name":"Alice","greeting":" Привіт! "}}"#))
        #expect(greeted.kind == .messagePassedToOwner(ownerDisplayName: "Alice", greeting: "Привіт!"))
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"message_passed_to_owner"}}"#) == nil)
    }
    
    @Test
    func readsTheIntroSuggestion() throws {
        let data = #"{"com.spiral.notice":{"kind":"intro_suggestion","candidate_agent_mxid":"@assistant-carlos:spiral.md","summary":"Builds iOS tools.","suggested_opener":"Hi Carlos!"}}"#
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: data))
        #expect(notice.kind == .introSuggestion(candidateAgentID: "@assistant-carlos:spiral.md", summary: "Builds iOS tools.", suggestedOpener: "Hi Carlos!"))
        #expect(notice.plainText == UntranslatedL10n.noticeIntroSuggestionTitle)
        #expect(SpiralNotice(msgtype: "com.spiral.notice",
                             data: #"{"com.spiral.notice":{"kind":"intro_suggestion","candidate_agent_mxid":"carlos","summary":"x","suggested_opener":"y"}}"#) == nil)
    }
    
    @Test
    func readsTheMovedToDMNotices() throws {
        let summary = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"summary_moved_to_dm","room_id":"!call:spiral.md"}}"#))
        #expect(summary.kind == .summaryMovedToDM(roomID: "!call:spiral.md"))
        let recording = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"recording_moved_to_dm","room_id":"!call:spiral.md"}}"#))
        #expect(recording.kind == .recordingMovedToDM(roomID: "!call:spiral.md"))
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"summary_moved_to_dm"}}"#) == nil)
    }
    
    // Decision 38 — `messenger.dm_owner`'s note, as `domain/notice.rs` writes it.
    private let relayed = #"{"com.spiral.notice":{"kind":"relayed_to_owner","note":"Bob will be late.","from_user_id":"@bob:spiral.md","room_id":"!dm:spiral.md"}}"#
    
    /// The note is the room-list preview, the push and the reply quote: never
    /// the fallback `body`, which ends with the sender's MXID and the room ID.
    @Test
    func aRelayedNoteReadsAsTheNote() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice", data: relayed))
        #expect(notice.kind == .relayedToOwner(note: "Bob will be late.", fromUserID: "@bob:spiral.md", fromDisplayName: nil, roomID: "!dm:spiral.md"))
        #expect(notice.plainText == "Bob will be late.")
    }
    
    @Test
    func aRelayedNoteNeedsItsNoteSenderAndRoom() {
        let incomplete = [
            #"{"kind":"relayed_to_owner","note":"  ","from_user_id":"@bob:spiral.md","room_id":"!dm:spiral.md"}"#,
            #"{"kind":"relayed_to_owner","from_user_id":"@bob:spiral.md","room_id":"!dm:spiral.md"}"#,
            #"{"kind":"relayed_to_owner","note":"Hi","from_user_id":"bob","room_id":"!dm:spiral.md"}"#,
            #"{"kind":"relayed_to_owner","note":"Hi","from_user_id":"@bob:spiral.md"}"#
        ]
        for facts in incomplete {
            #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":"# + facts + "}") == nil, "\(facts)")
        }
    }
    
    /// Who: the owner themself, a name, or the MXID until the name is known.
    @Test
    func aRelayedNoteSaysWhoItIsFrom() {
        #expect(SpiralNotice.relayedTitle(fromUserID: "@bob:spiral.md", ownUserID: "@alice:spiral.md", displayName: "Bob")
            == UntranslatedL10n.noticeRelayedToOwnerTitle("Bob"))
        #expect(SpiralNotice.relayedTitle(fromUserID: "@bob:spiral.md", ownUserID: "@alice:spiral.md", displayName: nil)
            == UntranslatedL10n.noticeRelayedToOwnerTitle("@bob:spiral.md"))
        #expect(SpiralNotice.relayedTitle(fromUserID: "@alice:spiral.md", ownUserID: "@alice:spiral.md", displayName: "Alice")
            == UntranslatedL10n.noticeRelayedToOwnerTitleYou)
    }
    
    /// Where: the room by name when the owner is in it, never its ID.
    @Test
    func aRelayedNoteSaysWhereItWasSaid() {
        #expect(SpiralNoticeRoomTimelineView.relayedRoomLine(roomName: "Book club") == UntranslatedL10n.noticeRelayedToOwnerRoom("Book club"))
        #expect(SpiralNoticeRoomTimelineView.relayedRoomLine(roomName: nil) == UntranslatedL10n.noticeRelayedToOwnerRoomUnknown)
        #expect(SpiralNoticeRoomTimelineView.relayedRoomLine(roomName: " ") == UntranslatedL10n.noticeRelayedToOwnerRoomUnknown)
        #expect(!SpiralNoticeRoomTimelineView.relayedRoomLine(roomName: nil).contains("!"))
    }
    
    /// Decision 150: to a person without AI consent, from the assistant they wrote to.
    @Test
    func readsTheAIConsentNotice() throws {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice",
                                               data: #"{"com.spiral.notice":{"kind":"ai_consent_needed","agent_display_name":"Alice's Assistant"}}"#))
        #expect(notice.plainText == UntranslatedL10n.noticeAiConsentNeededTitle)
        #expect(notice.kind == .aiConsentNeeded(agentDisplayName: "Alice's Assistant"))
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"ai_consent_needed"}}"#) == nil)
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"ai_consent_needed","agent_display_name":" "}}"#) == nil)
    }
    
    /// Someone who has allowed AI since, or another reader who has, is not asked to.
    @Test
    func theAIConsentNoticeAsksOnlyWhileAIIsNotAllowed() {
        #expect(SpiralNoticeRoomTimelineView.aiConsentBody(agentName: "Emmm", readerAllowsAI: false) == UntranslatedL10n.noticeAiConsentNeededBody("Emmm"))
        #expect(SpiralNoticeRoomTimelineView.aiConsentBody(agentName: "Emmm", readerAllowsAI: true) == UntranslatedL10n.noticeAiConsentNeededAllowedBody("Emmm"))
        // The title agrees with the body: once AI is allowed it no longer says replies need it.
        #expect(SpiralNoticeRoomTimelineView.aiConsentTitle(readerAllowsAI: false) == UntranslatedL10n.noticeAiConsentNeededTitle)
        #expect(SpiralNoticeRoomTimelineView.aiConsentTitle(readerAllowsAI: true) == UntranslatedL10n.noticeAiConsentNeededAllowedTitle)
        #expect(UntranslatedL10n.noticeAiConsentNeededAllowedTitle != UntranslatedL10n.noticeAiConsentNeededTitle)
    }
    
    /// The card said «Open Settings» to a reader who allows AI until its own read answered, and every row read again.
    /// Now a room reads once, and each of its cards, one that comes later included, starts from what is known.
    @Test @MainActor
    func theAIConsentNoticesOfARoomShareOneRead() async throws {
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession)
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        let controller = try TimelineControllerMock(.init(timelineItems: [aiConsentNotice(), aiConsentNotice()]))
        let viewModel = timelineViewModel(controller: controller, userSession: userSession)
        func shown() -> [SpiralReaderAI] {
            viewModel.state.timelineState.itemViewStates.map(\.rowContext.spiralReaderAI)
        }
        #expect(shown().allSatisfy { $0 == .unknown }, "neither text shows before the answer")

        try await waitUntil { shown().allSatisfy { $0 == .allowed } }
        #expect(service.fetchAIConsentCallsCount == 1)

        // The reader takes it back in Settings: the cards ask again, with no other read.
        service.setAIConsentGrantedReturnValue = .success(AIConsent(isGranted: false, currentVersion: "1", decidedVersion: "1"))
        _ = await userSession.agentsStore?.setAIConsent(granted: false)
        try await waitUntil { shown().allSatisfy { $0 == .notAllowed } }
        #expect(service.fetchAIConsentCallsCount == 1)
    }
    
    /// The account's consent is known already: the first row starts from it.
    @Test @MainActor
    func theAIConsentNoticeStartsFromTheAnswerHeld() async throws {
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession)
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        await userSession.agentsStore?.reread(.aiConsent)

        let viewModel = try timelineViewModel(controller: TimelineControllerMock(.init(timelineItems: [aiConsentNotice()])), userSession: userSession)
        
        #expect(viewModel.state.timelineState.itemViewStates.map(\.rowContext.spiralReaderAI) == [.allowed])
    }
    
    /// A failed read, or no agent platform: the card still offers the way.
    @Test @MainActor
    func theAIConsentNoticeOffersTheWayAfterAFailedRead() async throws {
        let userSession = UserSessionMock(.init())
        AgentProfileMock.configure(userSession).fetchAIConsentReturnValue = .failure(.serverError(status: 503))
        let viewModel = try timelineViewModel(controller: TimelineControllerMock(.init(timelineItems: [aiConsentNotice()])), userSession: userSession)
        try await waitUntil { viewModel.state.spiralReaderAI == .notAllowed }

        let withoutPlatform = try timelineViewModel(controller: TimelineControllerMock(.init(timelineItems: [aiConsentNotice()])), userSession: UserSessionMock(.init()))
        #expect(withoutPlatform.state.spiralReaderAI == .notAllowed)
    }
    
    /// The server posts a notice when it won't answer without consent: one that comes later may follow a consent taken back
    /// on another device, which no sync event says.
    @Test @MainActor
    func aNewerAIConsentNoticeReadsTheConsentAgain() async throws {
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession)
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        let first = try aiConsentNotice()
        let controller = TimelineControllerMock(.init(timelineItems: [first]))
        let viewModel = timelineViewModel(controller: controller, userSession: userSession)
        try await waitUntil { viewModel.state.spiralReaderAI == .allowed }
        
        // An older one loaded above it is no news.
        let items = try [aiConsentNotice(), first]
        controller.callbacks.send(.updatedTimelineItems(timelineItems: items, isSwitchingTimelines: false))
        try await waitUntil { viewModel.state.timelineState.itemViewStates.count == 2 }
        #expect(service.fetchAIConsentCallsCount == 1)
        
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: false, currentVersion: "1", decidedVersion: "1"))
        try controller.callbacks.send(.updatedTimelineItems(timelineItems: items + [aiConsentNotice()], isSwitchingTimelines: false))
        try await waitUntil { viewModel.state.spiralReaderAI == .notAllowed }
        #expect(service.fetchAIConsentCallsCount == 2)
    }
    
    /// The first read failed: it is tried again while the room is open, and only then.
    @Test @MainActor
    func theAIConsentNoticeRecoversFromAFailedRead() async throws {
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession)
        service.fetchAIConsentReturnValue = .failure(.serverError(status: 503))
        var viewModel: TimelineViewModel? = try timelineViewModel(controller: TimelineControllerMock(.init(timelineItems: [aiConsentNotice()])), userSession: userSession)
        try await waitUntil { viewModel?.state.spiralReaderAI == .notAllowed }
        
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        try await waitUntil(atMost: .seconds(6)) { viewModel?.state.spiralReaderAI == .allowed }
        
        #expect(userSession.agentsStore?.isShown(.aiConsent) == true)
        viewModel = nil
        try await waitUntil { userSession.agentsStore?.isShown(.aiConsent) == false }
    }
    
    /// Review C1: a link in a message (`<a href="spiral:///settings/ai">`)
    /// reaches the app's URL parsing; no URL may open Settings.
    @Test
    func noLinkOpensTheAIToggle() throws {
        let parser = AppRouteURLParser(appSettings: AppSettings.volatile())
        #expect(try parser.route(from: #require(URL(string: "spiral:///settings/ai"))) == nil)
        #expect(try parser.route(from: #require(URL(string: "https://spiral.md/settings/ai"))) == nil)
    }
    
    /// The card's own action is the one way there: the timeline passes it on.
    @Test @MainActor
    func theAIConsentNoticeAsksForTheAIToggle() async throws {
        let viewModel = timelineViewModel(controller: TimelineControllerMock(.init()), userSession: UserSessionMock(.init()))
        let asked = deferFulfillment(viewModel.actions) { action in
            if case .displayAIConsentSettings = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .openAIConsentSettings)
        try await asked.fulfill()
    }
    
    @Test
    func anotherMsgtypeIsNotANotice() {
        #expect(SpiralNotice(msgtype: "com.example.thing", data: referral) == nil)
    }
    
    @Test
    func unknownKindsAndMissingVariablesFallBackToTheBody() {
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"something_new"}}"#) == nil)
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"referral_joined"}}"#) == nil)
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: "{}") == nil)
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: "not json") == nil)
    }
    
    @Test
    func theWelcomeNamesTheAssistantAsItIsCalledNow() {
        let renamed = TimelineItemSender(id: "@assistant-alice:spiral.md", displayName: "Olena Helper")
        #expect(SpiralNoticeRoomTimelineView.liveName(sender: renamed, fallback: "Alice's Assistant") == "Olena Helper")
        let loading = TimelineItemSender(id: "@assistant-alice:spiral.md", displayName: nil)
        #expect(SpiralNoticeRoomTimelineView.liveName(sender: loading, fallback: "Alice's Assistant") == "Alice's Assistant")
        let blank = TimelineItemSender(id: "@assistant-alice:spiral.md", displayName: "  ")
        #expect(SpiralNoticeRoomTimelineView.liveName(sender: blank, fallback: "Alice's Assistant") == "Alice's Assistant")
    }

    // MARK: - Question 395

    @Test
    func aCategoryPauseNamesItsCategoryAndUntilWhen() throws {
        let dated = try #require(SpiralNotice(msgtype: "com.spiral.notice",
                                              data: #"{"com.spiral.notice":{"kind":"ai_category_paused","category":"call_translation","pause_until":"2026-11-16T00:00:00Z"}}"#))
        #expect(dated.kind == .aiCategoryPaused(category: .callTranslation, pauseUntil: Date(timeIntervalSince1970: 1_794_787_200)))
        #expect(dated.kind.wireName == "ai_category_paused")

        let undated = try #require(SpiralNotice(msgtype: "com.spiral.notice",
                                                data: #"{"com.spiral.notice":{"kind":"ai_category_paused","category":"voice_cloning","pause_until":null}}"#))
        #expect(undated.kind == .aiCategoryPaused(category: .other, pauseUntil: nil))
        #expect(undated.plainText == UntranslatedL10n.screenAgentUsageCategoryPaused(UntranslatedL10n.screenAgentUsageCategoryOther))

        // No category, or a date that doesn't parse, is no card: the body shows.
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"ai_category_paused","pause_until":null}}"#) == nil)
        #expect(SpiralNotice(msgtype: "com.spiral.notice", data: #"{"com.spiral.notice":{"kind":"ai_category_paused","category":"calls","pause_until":"monday"}}"#) == nil)
    }
    
    // MARK: - Whose notice it is (1.0.4, AD66)
    
    /// A notice card comes only from THIS server's agents; the NSE asks `SpiralAgentID` (no grants there).
    @Test
    func onlyThisServersAgentsSendNotices() {
        let me = "@alice:spiral.md"
        #expect(SpiralAgentID.isLocalAgent("@agent-x:spiral.md", ownUserID: me))
        #expect(SpiralAgentID.isLocalAgent("@assistant-alice:spiral.md", ownUserID: me))
        #expect(!SpiralAgentID.isLocalAgent("@agent-x:other.org", ownUserID: me), "another server's agent is anybody's name")
        #expect(!SpiralAgentID.isLocalAgent("@assistant-alice:other.org", ownUserID: me))
        #expect(!SpiralAgentID.isLocalAgent("@mallory:spiral.md", ownUserID: me))
        #expect(!SpiralAgentID.isLocalAgent("@agent-x:", ownUserID: me))
        #expect(SpiralAgentID.isLocalAgent("@agent-x:other.org", ownUserID: "@bob:other.org"), "its own server's reader")
    }
    
    // MARK: - Helpers
    
    private func aiConsentNotice() throws -> SpiralNoticeRoomTimelineItem {
        let notice = try #require(SpiralNotice(msgtype: "com.spiral.notice",
                                               data: #"{"com.spiral.notice":{"kind":"ai_consent_needed","agent_display_name":"Alice's Assistant"}}"#))
        return SpiralNoticeRoomTimelineItem(id: .randomEvent, timestamp: .mock, sender: .init(id: "@assistant-alice:spiral.md"), notice: notice)
    }
    
    @MainActor
    private func timelineViewModel(controller: TimelineControllerMock, userSession: UserSessionMock) -> TimelineViewModel {
        TimelineViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "")),
                          timelineController: controller,
                          userSession: userSession,
                          mediaPlayerProvider: MediaPlayerProviderMock(),
                          userIndicatorController: UserIndicatorControllerMock(),
                          appMediator: AppMediatorMock(.init()),
                          analyticsService: AnalyticsServiceMock(.init()),
                          emojiProvider: EmojiProvider(userSettings: .mock()),
                          linkMetadataProvider: LinkMetadataProvider(userSession: userSession),
                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    }
    
    @MainActor
    private func waitUntil(atMost timeout: Duration = .seconds(3), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
    
    /// A Spiral string as one language's table has it, whatever the simulator's language.
    private func untranslatedString(_ key: String, language: String) throws -> String? {
        let path = try #require(Bundle.main.path(forResource: "Untranslated", ofType: "strings", inDirectory: nil, forLocalization: language))
        return NSDictionary(contentsOfFile: path)?[key] as? String
    }
}
