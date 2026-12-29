// swiftlint:disable all
// Generated using SwiftGen — https://github.com/SwiftGen/SwiftGen

import Foundation

// swiftlint:disable superfluous_disable_command file_length implicit_return

// MARK: - Strings

// swiftlint:disable explicit_type_interface function_parameter_count identifier_name line_length
// swiftlint:disable nesting type_body_length type_name vertical_whitespace_opening_braces
internal nonisolated enum UntranslatedL10n {
  /// Plural format key: "%#@COUNT@"
  internal static func a11yAlbumItems(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_album_items", p1)
  }
  /// Open item %1$d
  internal static func a11yAlbumOpenItem(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_album_open_item", p1)
  }
  /// Start a conversation with your assistant
  internal static var a11yAssistantInviteStart: String { return UntranslatedL10n.tr("Untranslated", "a11y_assistant_invite_start") }
  /// Accepts your assistant’s invitation and opens your chat with it.
  internal static var a11yAssistantInviteStartHint: String { return UntranslatedL10n.tr("Untranslated", "a11y_assistant_invite_start_hint") }
  /// %1$d of %2$d characters
  internal static func a11yEditProfileBioCount(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_edit_profile_bio_count", p1, p2)
  }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yFeedActivityUnread(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_activity_unread", p1)
  }
  /// Cancel reply
  internal static var a11yFeedCancelReply: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_cancel_reply") }
  /// Collapsed
  internal static var a11yFeedCollapsed: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_collapsed") }
  /// Comment
  internal static var a11yFeedComment: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_comment") }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yFeedComments(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_comments", p1)
  }
  /// Expanded
  internal static var a11yFeedExpanded: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_expanded") }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yFeedImages(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_images", p1)
  }
  /// Like
  internal static var a11yFeedLike: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_like") }
  /// Liked by you
  internal static var a11yFeedLikedByYou: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_liked_by_you") }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yFeedLikes(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_likes", p1)
  }
  /// Writes an email
  internal static var a11yFeedNoticeAppealHint: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_notice_appeal_hint") }
  /// Unread
  internal static var a11yFeedNoticeUnread: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_notice_unread") }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yFeedNoticesUnread(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_notices_unread", p1)
  }
  /// Open %1$@'s profile
  internal static func a11yFeedOpenAuthor(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_open_author", String(describing: p1))
  }
  /// View image %1$d
  internal static func a11yFeedOpenImage(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_open_image", p1)
  }
  /// View image %1$d: %2$@
  internal static func a11yFeedOpenImageWithAlt(_ p1: Int, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_open_image_with_alt", p1, String(describing: p2))
  }
  /// Open link %1$@
  internal static func a11yFeedOpenLink(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_open_link", String(describing: p1))
  }
  /// Post options
  internal static var a11yFeedPostOptions: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_post_options") }
  /// replying to %1$@
  internal static func a11yFeedReplyingTo(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_replying_to", String(describing: p1))
  }
  /// Send comment
  internal static var a11yFeedSendComment: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_send_comment") }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yFeedShares(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_feed_shares", p1)
  }
  /// Show who liked this
  internal static var a11yFeedShowLikers: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_show_likers") }
  /// Remove like
  internal static var a11yFeedUnlike: String { return UntranslatedL10n.tr("Untranslated", "a11y_feed_unlike") }
  /// All %1$d in %2$@
  internal static func a11yInteractiveCatalogAll(_ p1: Int, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_interactive_catalog_all", p1, String(describing: p2))
  }
  /// %1$@, new
  internal static func a11yInteractiveCatalogNew(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_interactive_catalog_new", String(describing: p1))
  }
  /// Send to the chat %1$@
  internal static func a11yInteractivePostSendToChat(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_interactive_post_send_to_chat", String(describing: p1))
  }
  /// %1$@ and you
  internal static func a11yInviteWelcomeAvatars(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_invite_welcome_avatars", String(describing: p1))
  }
  /// More
  internal static var a11yMediaViewerMore: String { return UntranslatedL10n.tr("Untranslated", "a11y_media_viewer_more") }
  /// Read
  internal static var a11yMessageRead: String { return UntranslatedL10n.tr("Untranslated", "a11y_message_read") }
  /// %1$@, translating into %2$@
  internal static func a11yNativeCallAgentBlockAiring(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_agent_block_airing", String(describing: p1), String(describing: p2))
  }
  /// Opens the agent controls
  internal static var a11yNativeCallAgentBlockHint: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_agent_block_hint") }
  /// %1$@, %2$@
  internal static func a11yNativeCallAgentBlockRole(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_agent_block_role", String(describing: p1), String(describing: p2))
  }
  /// %1$@, in the call
  internal static func a11yNativeCallAgentPillInCall(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_agent_pill_in_call", String(describing: p1))
  }
  /// %1$@, other agents in the call: %2$d
  internal static func a11yNativeCallAgentPillOtherAgents(_ p1: Any, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_agent_pill_other_agents", String(describing: p1), p2)
  }
  /// More
  internal static var a11yNativeCallAssistantsMore: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_assistants_more") }
  /// Choose where to play the call
  internal static var a11yNativeCallAudioRoutes: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_audio_routes") }
  /// Ongoing call with %1$@. Tap to return.
  internal static func a11yNativeCallBar(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_bar", String(describing: p1))
  }
  /// Turn camera off
  internal static var a11yNativeCallCameraOff: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_camera_off") }
  /// Turn camera on
  internal static var a11yNativeCallCameraOn: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_camera_on") }
  /// Disable speaker
  internal static var a11yNativeCallDisableSpeaker: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_disable_speaker") }
  /// Enable speaker
  internal static var a11yNativeCallEnableSpeaker: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_enable_speaker") }
  /// End call
  internal static var a11yNativeCallEnd: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_end") }
  /// Back to the chat, call continues
  internal static var a11yNativeCallMinimize: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_minimize") }
  /// Mute microphone
  internal static var a11yNativeCallMuteMicrophone: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_mute_microphone") }
  /// You hear them in %1$@
  internal static func a11yNativeCallParticipantHeardIn(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_participant_heard_in", String(describing: p1))
  }
  /// Muted
  internal static var a11yNativeCallParticipantMuted: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_participant_muted") }
  /// Speaking
  internal static var a11yNativeCallParticipantSpeaking: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_participant_speaking") }
  /// This call is being recorded
  internal static var a11yNativeCallRecording: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_recording") }
  /// Show controls
  internal static var a11yNativeCallShowControls: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_show_controls") }
  /// Signal strength %1$d of 3
  internal static func a11yNativeCallSignal(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_signal", p1)
  }
  /// Switch to the call with %@
  internal static func a11yNativeCallSwapToHeldCall(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_swap_to_held_call", String(describing: p1))
  }
  /// Swap which picture is large
  internal static var a11yNativeCallSwapVideo: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_swap_video") }
  /// Switch camera
  internal static var a11yNativeCallSwitchCamera: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_switch_camera") }
  /// Listening in %1$@
  internal static func a11yNativeCallTranslateListening(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_native_call_translate_listening", String(describing: p1))
  }
  /// A new language is available
  internal static var a11yNativeCallTranslateNew: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_translate_new") }
  /// Unmute microphone
  internal static var a11yNativeCallUnmuteMicrophone: String { return UntranslatedL10n.tr("Untranslated", "a11y_native_call_unmute_microphone") }
  /// Remove filter: %1$@
  internal static func a11yRoomlistRemoveFilter(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_roomlist_remove_filter", String(describing: p1))
  }
  /// Contact agent %1$@
  internal static func a11yScreenPublicProfileActionContactAgent(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_screen_public_profile_action_contact_agent", String(describing: p1))
  }
  /// You have one minute to confirm.
  internal static var a11ySessionVerificationTimeLimitedActionRequiredSpiral: String { return UntranslatedL10n.tr("Untranslated", "a11y_session_verification_time_limited_action_required_spiral") }
  /// Share my profile
  internal static var a11ySettingsShareProfile: String { return UntranslatedL10n.tr("Untranslated", "a11y_settings_share_profile") }
  /// Interactive, %1$@
  internal static func a11ySpiralAppPost(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_spiral_app_post", String(describing: p1))
  }
  /// Slide %1$d of %2$d
  internal static func a11yStartSlidesPosition(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_start_slides_position", p1, p2)
  }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yTabBadgeCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_tab_badge_count", p1)
  }
  /// Plural format key: "%#@COUNT@"
  internal static func a11yTabBadgeOtherAccounts(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "a11y_tab_badge_other_accounts", p1)
  }
  /// Add to chat
  internal static var actionAddAgentToChat: String { return UntranslatedL10n.tr("Untranslated", "action_add_agent_to_chat") }
  /// Activity
  internal static var actionAgentActivity: String { return UntranslatedL10n.tr("Untranslated", "action_agent_activity") }
  /// Queue
  internal static var actionAgentQueue: String { return UntranslatedL10n.tr("Untranslated", "action_agent_queue") }
  /// AI limit
  internal static var actionAgentUsage: String { return UntranslatedL10n.tr("Untranslated", "action_agent_usage") }
  /// Approve
  internal static var actionApprovalApprove: String { return UntranslatedL10n.tr("Untranslated", "action_approval_approve") }
  /// Reject
  internal static var actionApprovalReject: String { return UntranslatedL10n.tr("Untranslated", "action_approval_reject") }
  /// Archive agent
  internal static var actionArchiveAgent: String { return UntranslatedL10n.tr("Untranslated", "action_archive_agent") }
  /// Remove
  internal static var actionDismissVisitorMessage: String { return UntranslatedL10n.tr("Untranslated", "action_dismiss_visitor_message") }
  /// Manage
  internal static var actionManage: String { return UntranslatedL10n.tr("Untranslated", "action_manage") }
  /// Your messages are backed up automatically. If you lose all your devices, a recovery key brings back your message history, so you don't have to start over.
  internal static var bannerSetUpRecoveryContentSpiral: String { return UntranslatedL10n.tr("Untranslated", "banner_set_up_recovery_content_spiral") }
  /// Create recovery key
  internal static var bannerSetUpRecoverySubmitSpiral: String { return UntranslatedL10n.tr("Untranslated", "banner_set_up_recovery_submit_spiral") }
  /// Keep access to your messages
  internal static var bannerSetUpRecoveryTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "banner_set_up_recovery_title_spiral") }
  /// Touch and hold your avatar on the Settings tab to switch between your accounts without opening Settings.
  internal static var bannerSwipeAvatarContent: String { return UntranslatedL10n.tr("Untranslated", "banner_swipe_avatar_content") }
  /// Hold your avatar to switch accounts
  internal static var bannerSwipeAvatarTitle: String { return UntranslatedL10n.tr("Untranslated", "banner_swipe_avatar_title") }
  /// A conversation
  internal static var commonAConversation: String { return UntranslatedL10n.tr("Untranslated", "common_a_conversation") }
  ///  · 
  internal static var commonCallLengthSeparator: String { return UntranslatedL10n.tr("Untranslated", "common_call_length_separator") }
  /// Empty chat
  internal static var commonEmptyChat: String { return UntranslatedL10n.tr("Untranslated", "common_empty_chat") }
  /// %1$@ (not in chat)
  internal static func commonEmptyChatWas(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "common_empty_chat_was", String(describing: p1))
  }
  /// Encryption
  internal static var commonEncryptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "common_encryption_spiral") }
  /// Draft
  internal static var commonInteractiveDraft: String { return UntranslatedL10n.tr("Untranslated", "common_interactive_draft") }
  /// Interactive
  internal static var commonInteractivePost: String { return UntranslatedL10n.tr("Untranslated", "common_interactive_post") }
  /// On
  internal static var commonOn: String { return UntranslatedL10n.tr("Untranslated", "common_on") }
  /// last seen %1$@
  internal static func commonPresenceLastSeenAgo(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_ago", String(describing: p1))
  }
  /// last seen just now
  internal static var commonPresenceLastSeenJustNow: String { return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_just_now") }
  /// last seen a long time ago
  internal static var commonPresenceLastSeenLongAgo: String { return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_long_ago") }
  /// last seen on %1$@
  internal static func commonPresenceLastSeenOnDate(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_on_date", String(describing: p1))
  }
  /// last seen recently
  internal static var commonPresenceLastSeenRecently: String { return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_recently") }
  /// last seen today at %1$@
  internal static func commonPresenceLastSeenTodayAt(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_today_at", String(describing: p1))
  }
  /// last seen within a month
  internal static var commonPresenceLastSeenWithinMonth: String { return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_within_month") }
  /// last seen within a week
  internal static var commonPresenceLastSeenWithinWeek: String { return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_within_week") }
  /// last seen yesterday at %1$@
  internal static func commonPresenceLastSeenYesterdayAt(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "common_presence_last_seen_yesterday_at", String(describing: p1))
  }
  /// online
  internal static var commonPresenceOnline: String { return UntranslatedL10n.tr("Untranslated", "common_presence_online") }
  /// Terms of Use
  internal static var commonTermsOfUseSpiral: String { return UntranslatedL10n.tr("Untranslated", "common_terms_of_use_spiral") }
  /// Confirmed
  internal static var commonVerificationCompleteSpiral: String { return UntranslatedL10n.tr("Untranslated", "common_verification_complete_spiral") }
  /// Couldn't confirm
  internal static var commonVerificationFailedSpiral: String { return UntranslatedL10n.tr("Untranslated", "common_verification_failed_spiral") }
  /// Enter it to keep access to your message history.
  internal static var confirmRecoveryKeyBannerMessageSpiral: String { return UntranslatedL10n.tr("Untranslated", "confirm_recovery_key_banner_message_spiral") }
  /// Enter recovery key
  internal static var confirmRecoveryKeyBannerPrimaryButtonTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "confirm_recovery_key_banner_primary_button_title_spiral") }
  /// Lost your key?
  internal static var confirmRecoveryKeyBannerSecondaryButtonTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "confirm_recovery_key_banner_secondary_button_title_spiral") }
  /// Confirm your recovery key
  internal static var confirmRecoveryKeyBannerTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "confirm_recovery_key_banner_title_spiral") }
  /// Got it
  internal static var cryptoIdentityChangePinViolationGotItSpiral: String { return UntranslatedL10n.tr("Untranslated", "crypto_identity_change_pin_violation_got_it_spiral") }
  /// The name contains characters that can't be used.
  internal static var errorAgentNameInvalidCharacters: String { return UntranslatedL10n.tr("Untranslated", "error_agent_name_invalid_characters") }
  /// This name is reserved for Spiral's own accounts. Choose another name.
  internal static var errorAgentNameReserved: String { return UntranslatedL10n.tr("Untranslated", "error_agent_name_reserved") }
  /// Couldn't check the name. Try again.
  internal static var errorAgentNameUnchecked: String { return UntranslatedL10n.tr("Untranslated", "error_agent_name_unchecked") }
  /// That is an invitation to join Spiral — you already have.
  internal static var inviteLinkOpenedWhileSignedIn: String { return UntranslatedL10n.tr("Untranslated", "invite_link_opened_while_signed_in") }
  /// Done, but I couldn't reply. No need to send it again.
  internal static var noticeActionDoneReplyFailedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_action_done_reply_failed_body") }
  /// Done, no reply
  internal static var noticeActionDoneReplyFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_action_done_reply_failed_title") }
  /// I'll answer again %1$@, %2$@, at %3$@.
  internal static func noticeAiBudgetReachedBody(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_ai_budget_reached_body", String(describing: p1), String(describing: p2), String(describing: p3))
  }
  /// Weekly AI limit is used up
  internal static var noticeAiBudgetReachedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_ai_budget_reached_title") }
  /// Everything else works as usual.
  internal static var noticeAiCategoryPausedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_ai_category_paused_body") }
  /// Open Settings
  internal static var noticeAiConsentNeededAction: String { return UntranslatedL10n.tr("Untranslated", "notice_ai_consent_needed_action") }
  /// You allowed AI. %1$@ answers your new messages.
  internal static func noticeAiConsentNeededAllowedBody(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_ai_consent_needed_allowed_body", String(describing: p1))
  }
  /// AI is on
  internal static var noticeAiConsentNeededAllowedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_ai_consent_needed_allowed_title") }
  /// %1$@ works with AI. To get replies, allow AI in Settings.
  internal static func noticeAiConsentNeededBody(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_ai_consent_needed_body", String(describing: p1))
  }
  /// Replies need AI
  internal static var noticeAiConsentNeededTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_ai_consent_needed_title") }
  /// If it wasn't you, open Security and set a new sign-in phrase (if you have none, add one, then change it): that disconnects Apple.
  internal static var noticeAppleLinkedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_apple_linked_body") }
  /// Sign in with Apple added
  internal static var noticeAppleLinkedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_apple_linked_title") }
  /// If it wasn't you, open Security and set a new sign-in phrase (if you have none, add one, then change it): that disconnects Google.
  internal static var noticeGoogleLinkedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_google_linked_body") }
  /// Sign in with Google added
  internal static var noticeGoogleLinkedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_google_linked_title") }
  /// You could start with: “%1$@”
  internal static func noticeIntroSuggestionOpener(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_intro_suggestion_opener", String(describing: p1))
  }
  /// Someone you could meet
  internal static var noticeIntroSuggestionTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_intro_suggestion_title") }
  /// Your message has gone to %1$@, who will see it.
  internal static func noticeMessagePassedBody(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_message_passed_body", String(describing: p1))
  }
  /// Message passed on
  internal static var noticeMessagePassedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_message_passed_title") }
  /// Your phone number was confirmed on another Spiral account, so it was removed from yours. People won't find you by it any more. If it's still your number, you can add it back in Settings → Phone number in 7 days.
  internal static var noticePhoneNumberMovedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_phone_number_moved_body") }
  /// Your phone number moved
  internal static var noticePhoneNumberMovedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_phone_number_moved_title") }
  /// The old phrase no longer signs in.
  internal static var noticePhraseChangedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_phrase_changed_body") }
  /// Changed on “%1$@”.
  internal static func noticePhraseChangedOnDevice(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_phrase_changed_on_device", String(describing: p1))
  }
  /// Sign-in phrase changed
  internal static var noticePhraseChangedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_phrase_changed_title") }
  /// I couldn't post it in the call's room, so here it is.
  internal static var noticeRecordingMovedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_recording_moved_body") }
  /// Call recording
  internal static var noticeRecordingMovedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_recording_moved_title") }
  /// %1$@ joined Spiral through your invitation.
  internal static func noticeReferralJoined(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_referral_joined", String(describing: p1))
  }
  /// Opens their profile
  internal static var noticeReferralJoinedHint: String { return UntranslatedL10n.tr("Untranslated", "notice_referral_joined_hint") }
  /// Joined through your invitation
  internal static var noticeReferralJoinedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_referral_joined_title") }
  /// In “%1$@”
  internal static func noticeRelayedToOwnerRoom(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_relayed_to_owner_room", String(describing: p1))
  }
  /// In a chat with me
  internal static var noticeRelayedToOwnerRoomUnknown: String { return UntranslatedL10n.tr("Untranslated", "notice_relayed_to_owner_room_unknown") }
  /// From %1$@
  internal static func noticeRelayedToOwnerTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_relayed_to_owner_title", String(describing: p1))
  }
  /// From you
  internal static var noticeRelayedToOwnerTitleYou: String { return UntranslatedL10n.tr("Untranslated", "notice_relayed_to_owner_title_you") }
  /// Something went wrong on my side. Please send it again.
  internal static var noticeReplyFailedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_reply_failed_body") }
  /// Couldn't answer
  internal static var noticeReplyFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_reply_failed_title") }
  /// My reply was held back by the automatic content check, so I didn't send it.
  internal static var noticeReplyWithheldBody: String { return UntranslatedL10n.tr("Untranslated", "notice_reply_withheld_body") }
  /// Reply held back
  internal static var noticeReplyWithheldTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_reply_withheld_title") }
  /// I couldn't post it in the call's room, so here it is.
  internal static var noticeSummaryMovedBody: String { return UntranslatedL10n.tr("Untranslated", "notice_summary_moved_body") }
  /// Call summary
  internal static var noticeSummaryMovedTitle: String { return UntranslatedL10n.tr("Untranslated", "notice_summary_moved_title") }
  /// Allow AI
  internal static var noticeWelcomeAllowAiAction: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_allow_ai_action") }
  /// Allow AI so I can read what you write here.
  internal static var noticeWelcomeAllowAiReason: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_allow_ai_reason") }
  /// I’m here and ready to help. Where shall we start?
  internal static var noticeWelcomeBody: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_body") }
  /// Remember a contact
  internal static var noticeWelcomeStarterContact: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_starter_contact") }
  /// Remember something about a contact for me
  internal static var noticeWelcomeStarterContactMessage: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_starter_contact_message") }
  /// Remind me…
  internal static var noticeWelcomeStarterReminder: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_starter_reminder") }
  /// Set a reminder for me
  internal static var noticeWelcomeStarterReminderMessage: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_starter_reminder_message") }
  /// Sum up a chat
  internal static var noticeWelcomeStarterSummary: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_starter_summary") }
  /// Sum up a chat for me
  internal static var noticeWelcomeStarterSummaryMessage: String { return UntranslatedL10n.tr("Untranslated", "notice_welcome_starter_summary_message") }
  /// Hi, %1$@! 👋
  internal static func noticeWelcomeTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notice_welcome_title", String(describing: p1))
  }
  /// Nothing was sent. Turn off its pause, then approve again.
  internal static var notificationApprovalActionAgentPausedBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_agent_paused_body") }
  /// The agent is paused
  internal static var notificationApprovalActionAgentPausedTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_agent_paused_title") }
  /// Open Spiral to sign in and finish the approval.
  internal static var notificationApprovalActionAuthRequiredBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_auth_required_body") }
  /// Sign in required
  internal static var notificationApprovalActionAuthRequiredTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_auth_required_title") }
  /// Tap to open and try again.
  internal static var notificationApprovalActionFailedBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_failed_body") }
  /// Couldn't deliver decision
  internal static var notificationApprovalActionFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_failed_title") }
  /// It was closed, and nothing was sent.
  internal static var notificationApprovalActionNotFoundBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_not_found_body") }
  /// This request no longer exists
  internal static var notificationApprovalActionNotFoundTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_not_found_title") }
  /// Open the request in Spiral to decide.
  internal static var notificationApprovalActionNotSentNoAccountBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_not_sent_no_account_body") }
  /// You're signed out of the account this came to. Sign in to it, then open the request.
  internal static var notificationApprovalActionNotSentSignedOutBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_not_sent_signed_out_body") }
  /// Your decision wasn't sent
  internal static var notificationApprovalActionNotSentTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_not_sent_title") }
  /// Approved, but the message wasn't sent.
  internal static var notificationApprovalActionSendFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_send_failed_title") }
  /// Your agent doesn't write to people you've blocked, so this request is closed.
  internal static var notificationApprovalActionTargetBlockedBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_target_blocked_body") }
  /// Not sent — you blocked this person
  internal static var notificationApprovalActionTargetBlockedTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_target_blocked_title") }
  /// Open the request to check it.
  internal static var notificationApprovalActionUnconfirmedBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_unconfirmed_body") }
  /// Your decision may not have gone through
  internal static var notificationApprovalActionUnconfirmedTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_action_unconfirmed_title") }
  /// Your agent is waiting for your OK on a message. Tap to review.
  internal static var notificationApprovalBody: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_body") }
  /// Your agent wants to block someone. Tap to review.
  internal static var notificationApprovalBodyBlockSender: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_body_block_sender") }
  /// Your agent wants to write to someone for the first time. Tap to review.
  internal static var notificationApprovalBodyColdOutreach: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_body_cold_outreach") }
  /// Someone new wrote to your agent. Review its reply before it goes out.
  internal static var notificationApprovalBodyFirstContact: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_body_first_contact") }
  /// A message matched one of your agent's rules, so it needs your OK to reply. Tap to review.
  internal static var notificationApprovalBodyRuleMatch: String { return UntranslatedL10n.tr("Untranslated", "notification_approval_body_rule_match") }
  /// You're already in a call. End it to call %1$@.
  internal static func notificationCallNotStartedMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "notification_call_not_started_message", String(describing: p1))
  }
  /// Call not started
  internal static var notificationCallNotStartedTitle: String { return UntranslatedL10n.tr("Untranslated", "notification_call_not_started_title") }
  /// Someone commented on your post
  internal static var notificationFeedCommentBody: String { return UntranslatedL10n.tr("Untranslated", "notification_feed_comment_body") }
  /// Someone liked your post
  internal static var notificationFeedLikeBody: String { return UntranslatedL10n.tr("Untranslated", "notification_feed_like_body") }
  /// You have a new notice about the feed
  internal static var notificationFeedNoticeBody: String { return UntranslatedL10n.tr("Untranslated", "notification_feed_notice_body") }
  /// Someone replied to your comment
  internal static var notificationFeedReplyBody: String { return UntranslatedL10n.tr("Untranslated", "notification_feed_reply_body") }
  /// You are challenged
  internal static var notificationInteractivePostChallenge: String { return UntranslatedL10n.tr("Untranslated", "notification_interactive_post_challenge") }
  /// You were mentioned
  internal static var notificationInteractivePostMention: String { return UntranslatedL10n.tr("Untranslated", "notification_interactive_post_mention") }
  /// Your record was beaten
  internal static var notificationInteractivePostRecord: String { return UntranslatedL10n.tr("Untranslated", "notification_interactive_post_record") }
  /// Game over
  internal static var notificationInteractivePostResult: String { return UntranslatedL10n.tr("Untranslated", "notification_interactive_post_result") }
  /// Your move
  internal static var notificationInteractivePostYourMove: String { return UntranslatedL10n.tr("Untranslated", "notification_interactive_post_your_move") }
  /// Missed call
  internal static var notificationMissedCall: String { return UntranslatedL10n.tr("Untranslated", "notification_missed_call") }
  /// Missed call — you were on another call
  internal static var notificationMissedCallWhileInCall: String { return UntranslatedL10n.tr("Untranslated", "notification_missed_call_while_in_call") }
  /// Update the app to see this.
  internal static var notificationSpiralNeedsUpdateBody: String { return UntranslatedL10n.tr("Untranslated", "notification_spiral_needs_update_body") }
  /// End the call to switch accounts.
  internal static var screenAccountRouteEndCallToSwitch: String { return UntranslatedL10n.tr("Untranslated", "screen_account_route_end_call_to_switch") }
  /// Switch to that account to see it.
  internal static var screenAccountRouteNotOpened: String { return UntranslatedL10n.tr("Untranslated", "screen_account_route_not_opened") }
  /// That account is still loading. Try again in a moment.
  internal static var screenAccountRouteStillLoading: String { return UntranslatedL10n.tr("Untranslated", "screen_account_route_still_loading") }
  /// Accounts
  internal static var screenAccountSwitcherTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_account_switcher_title") }
  /// You're already signed in as %1$@. Choose another account to add.
  internal static func screenAddAccountAlreadySignedIn(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_add_account_already_signed_in", String(describing: p1))
  }
  /// You have no agents to add.
  internal static var screenAddAgentEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_add_agent_empty") }
  /// The agent will be invited to this chat. Your own agents join automatically.
  internal static var screenAddAgentFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_add_agent_footer") }
  /// In this chat
  internal static var screenAddAgentInRoomBadge: String { return UntranslatedL10n.tr("Untranslated", "screen_add_agent_in_room_badge") }
  /// Couldn't load your agents
  internal static var screenAddAgentPickerLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_add_agent_picker_load_failed") }
  /// Add an agent
  internal static var screenAddAgentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_add_agent_title") }
  /// The assistant is joining this chat…
  internal static var screenAddToolAgentJoining: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_agent_joining") }
  /// Fixes mistakes without changing the meaning
  internal static var screenAddToolCorrectSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_correct_subtitle") }
  /// Your own instruction in your own words
  internal static var screenAddToolCustomSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_custom_subtitle") }
  /// Couldn't load the tools
  internal static var screenAddToolLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_load_failed") }
  /// Rewrites messages by your instruction
  internal static var screenAddToolRephraseSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_rephrase_subtitle") }
  /// Rewrites messages in simpler words
  internal static var screenAddToolSimplifySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_simplify_subtitle") }
  /// Sums up long messages in a few words
  internal static var screenAddToolSummarizeSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_summarize_subtitle") }
  /// Translates messages into the language you choose
  internal static var screenAddToolTranslateSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_add_tool_translate_subtitle") }
  /// Let assistants process what you write and say with OpenAI and Google. When off, your assistant stays off and other people's assistants ignore your messages.
  internal static var screenAdvancedSettingsAiConsentDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_advanced_settings_ai_consent_description") }
  /// Third-party AI
  internal static var screenAdvancedSettingsAiConsentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_advanced_settings_ai_consent_title") }
  /// If turned off, you won’t be able to send or receive read receipts or typing notifications. Others also won’t see when you’re online, only roughly when you were last seen, and you’ll see them the same way.
  internal static var screenAdvancedSettingsSharePresenceAccountDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_advanced_settings_share_presence_account_description") }
  /// Your account isn't deleted.
  internal static var screenAgeCheckAccountKept: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_account_kept") }
  /// Check again
  internal static var screenAgeCheckAgain: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_again") }
  /// A law on app stores applies to you, and there Spiral is only for people aged 18 and over. The App Store says you are under 18.
  internal static var screenAgeCheckClosedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_closed_message") }
  /// Spiral is for adults here
  internal static var screenAgeCheckClosedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_closed_title") }
  /// Data and account
  internal static var screenAgeCheckDataAndAccount: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_data_and_account") }
  /// Delete account
  internal static var screenAgeCheckDeleteAccount: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_delete_account") }
  /// We couldn't check your age. Check your connection and try again.
  internal static var screenAgeCheckFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_failed") }
  /// A law on app stores asks Spiral to check that you are 18 or over. Spiral sees only a range, not your birth date, and doesn't keep it.
  internal static var screenAgeCheckShareMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_share_message") }
  /// Share your age range
  internal static var screenAgeCheckShareTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_share_title") }
  /// Sign in to export or delete
  internal static var screenAgeCheckSignIn: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_sign_in") }
  /// The App Store provides the age range from your Apple Account. Spiral can't change it. If you think it's a mistake, contact Apple or write to Spiral Support.
  internal static var screenAgeCheckSourceMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_source_message") }
  /// Where this comes from
  internal static var screenAgeCheckSourceTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_source_title") }
  /// Try again
  internal static var screenAgeCheckTryAgain: String { return UntranslatedL10n.tr("Untranslated", "screen_age_check_try_again") }
  /// Let you know the weekly AI limit was reached
  internal static var screenAgentActivityActionAiLimitReached: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_ai_limit_reached") }
  /// Answered a call
  internal static var screenAgentActivityActionAnsweredCall: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_answered_call") }
  /// Blocked someone
  internal static var screenAgentActivityActionBlockedSomeone: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_blocked_someone") }
  /// Cancelled a reminder
  internal static var screenAgentActivityActionCancelledReminder: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_cancelled_reminder") }
  /// Changed how it takes part in a call
  internal static var screenAgentActivityActionChangedCallMode: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_changed_call_mode") }
  /// Changed a call setting
  internal static var screenAgentActivityActionChangedCallSetting: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_changed_call_setting") }
  /// Drafted a post
  internal static var screenAgentActivityActionDraftedPost: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_drafted_post") }
  /// Sent a formatted reply
  internal static var screenAgentActivityActionFormattedReply: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_formatted_reply") }
  /// Left a call
  internal static var screenAgentActivityActionLeftCall: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_left_call") }
  /// Checked recent calls
  internal static var screenAgentActivityActionListedCalls: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_listed_calls") }
  /// Listed the people in a chat
  internal static var screenAgentActivityActionListedMembers: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_listed_members") }
  /// Checked your reminders
  internal static var screenAgentActivityActionListedReminders: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_listed_reminders") }
  /// Sent you a message
  internal static var screenAgentActivityActionMessagedYou: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_messaged_you") }
  /// Other action
  internal static var screenAgentActivityActionOther: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_other") }
  /// Posted a notice in a chat
  internal static var screenAgentActivityActionPostedNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_posted_notice") }
  /// Published a post
  internal static var screenAgentActivityActionPublishedPost: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_published_post") }
  /// Read an agent's profile
  internal static var screenAgentActivityActionReadAgentProfile: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_read_agent_profile") }
  /// Read a call summary
  internal static var screenAgentActivityActionReadCallSummary: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_read_call_summary") }
  /// Read part of a call transcript
  internal static var screenAgentActivityActionReadCallTranscript: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_read_call_transcript") }
  /// Recalled what it knows about a contact
  internal static var screenAgentActivityActionRecalled: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_recalled") }
  /// Call recording
  internal static var screenAgentActivityActionRecordCall: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_record_call") }
  /// Remembered something about a contact
  internal static var screenAgentActivityActionRemembered: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_remembered") }
  /// Replied in a chat
  internal static var screenAgentActivityActionRepliedInChat: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_replied_in_chat") }
  /// Replied to you
  internal static var screenAgentActivityActionRepliedToYou: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_replied_to_you") }
  /// Told someone their message went to you
  internal static var screenAgentActivityActionSaidMessagePassedOn: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_said_message_passed_on") }
  /// Said a reply didn't go out
  internal static var screenAgentActivityActionSaidReplyNotSent: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_said_reply_not_sent") }
  /// Saved call settings for a chat
  internal static var screenAgentActivityActionSavedCallSettings: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_saved_call_settings") }
  /// Looked for agents
  internal static var screenAgentActivityActionSearchedAgents: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_searched_agents") }
  /// Set a reminder
  internal static var screenAgentActivityActionSetReminder: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_set_reminder") }
  /// Suggested an introduction
  internal static var screenAgentActivityActionSuggestedIntro: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_suggested_intro") }
  /// Summarised a call so far
  internal static var screenAgentActivityActionSummarisedCallSoFar: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_summarised_call_so_far") }
  /// Summarised a chat
  internal static var screenAgentActivityActionSummarisedChat: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_summarised_chat") }
  /// Told someone AI isn't allowed yet
  internal static var screenAgentActivityActionToldAiNotAllowed: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_told_ai_not_allowed") }
  /// Turned off a tool
  internal static var screenAgentActivityActionTurnedOffTool: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_turned_off_tool") }
  /// Turned on a tool
  internal static var screenAgentActivityActionTurnedOnTool: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_turned_on_tool") }
  /// Unblocked someone
  internal static var screenAgentActivityActionUnblockedSomeone: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_unblocked_someone") }
  /// Used a tool on a message
  internal static var screenAgentActivityActionUsedTool: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_used_tool") }
  /// Worked on a post with you
  internal static var screenAgentActivityActionWorkedOnPost: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_action_worked_on_post") }
  /// Nothing in your agent's recent history matches this filter. Try a different one.
  internal static var screenAgentActivityEmptyFilteredSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_empty_filtered_subtitle") }
  /// No matches
  internal static var screenAgentActivityEmptyFilteredTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_empty_filtered_title") }
  /// When your agent needs your yes, the request shows here.
  internal static var screenAgentActivityEmptyPendingSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_empty_pending_subtitle") }
  /// No requests to decide
  internal static var screenAgentActivityEmptyPendingTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_empty_pending_title") }
  /// Your agent hasn't taken any actions to record. New entries appear here as it works.
  internal static var screenAgentActivityEmptySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_empty_subtitle") }
  /// Nothing yet
  internal static var screenAgentActivityEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_empty_title") }
  /// All
  internal static var screenAgentActivityFilterAll: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_all") }
  /// Cancelled
  internal static var screenAgentActivityFilterCancelled: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_cancelled") }
  /// Declined
  internal static var screenAgentActivityFilterDeclined: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_declined") }
  /// Denied
  internal static var screenAgentActivityFilterDenied: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_denied") }
  /// Executed
  internal static var screenAgentActivityFilterExecuted: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_executed") }
  /// Didn't work
  internal static var screenAgentActivityFilterFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_failed") }
  /// Ignored
  internal static var screenAgentActivityFilterIgnored: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_ignored") }
  /// Filter
  internal static var screenAgentActivityFilterMenuTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_menu_title") }
  /// Waiting for you
  internal static var screenAgentActivityFilterPendingConsent: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_filter_pending_consent") }
  /// Couldn't load the activity
  internal static var screenAgentActivityLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_load_failed") }
  /// Loading more…
  internal static var screenAgentActivityLoadMore: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_load_more") }
  /// Failed to load more. Tap to retry.
  internal static var screenAgentActivityLoadMoreFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_load_more_failed") }
  /// Other
  internal static var screenAgentActivityOutcomeOther: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_outcome_other") }
  /// It's in that chat
  internal static var screenAgentActivityReasonAgentInTargetRoom: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_agent_in_target_room") }
  /// It isn't in that chat
  internal static var screenAgentActivityReasonAgentNotInRoom: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_agent_not_in_room") }
  /// Your assistant hadn't joined the chat yet
  internal static var screenAgentActivityReasonAgentNotJoined: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_agent_not_joined") }
  /// Weekly AI limit reached
  internal static var screenAgentActivityReasonAiBudgetNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_ai_budget_notice") }
  /// AI isn't allowed yet
  internal static var screenAgentActivityReasonAiConsentNeededNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_ai_consent_needed_notice") }
  /// Already asked you
  internal static var screenAgentActivityReasonAlreadyAskedOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_already_asked_owner") }
  /// Blocking needs your OK
  internal static var screenAgentActivityReasonBlockNeedsOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_block_needs_owner") }
  /// Blocked person
  internal static var screenAgentActivityReasonBlockedVisitor: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_blocked_visitor") }
  /// Another translation took over
  internal static var screenAgentActivityReasonBoothDisplacementVoiceMaster: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_booth_displacement_voice_master") }
  /// Always allowed
  internal static var screenAgentActivityReasonCapabilityAlwaysAllowed: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_capability_always_allowed") }
  /// Always asks you first
  internal static var screenAgentActivityReasonCapabilityAlwaysRequiresConsent: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_capability_always_requires_consent") }
  /// Contact not approved yet
  internal static var screenAgentActivityReasonContactNotApproved: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_contact_not_approved") }
  /// Couldn't check the chat's encryption
  internal static var screenAgentActivityReasonE2eeStateUnknown: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_e2ee_state_unknown") }
  /// A rule says to ask you first
  internal static var screenAgentActivityReasonEscalationRuleMatch: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_escalation_rule_match") }
  /// First message from someone new
  internal static var screenAgentActivityReasonFirstContactWithUnknownVisitor: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_first_contact_with_unknown_visitor") }
  /// Not mentioned in a group chat
  internal static var screenAgentActivityReasonGroupRoomNotWoken: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_group_room_not_woken") }
  /// A member of the group chat
  internal static var screenAgentActivityReasonGroupRoomTrustImplicit: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_group_room_trust_implicit") }
  /// The request wasn't valid
  internal static var screenAgentActivityReasonInputValidationFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_input_validation_failed") }
  /// Not answering people
  internal static var screenAgentActivityReasonMessagePassedToOwnerNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_message_passed_to_owner_notice") }
  /// Not one of your contacts
  internal static var screenAgentActivityReasonNoContactRelationship: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_no_contact_relationship") }
  /// Not offered to it here
  internal static var screenAgentActivityReasonNotOffered: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_not_offered") }
  /// Would need your OK
  internal static var screenAgentActivityReasonNoticeWouldNeedConsent: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_notice_would_need_consent") }
  /// Outside this conversation
  internal static var screenAgentActivityReasonOutsideConversation: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_outside_conversation") }
  /// You asked
  internal static var screenAgentActivityReasonOwnerBypass: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_owner_bypass") }
  /// You weren't in the chat with your assistant
  internal static var screenAgentActivityReasonOwnerDmUnreachable: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_owner_dm_unreachable") }
  /// Its owner isn't set up yet
  internal static var screenAgentActivityReasonOwnerNotConfigured: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_owner_not_configured") }
  /// Too many at once
  internal static var screenAgentActivityReasonRateLimited: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_rate_limited") }
  /// Another assistant is recording the call
  internal static var screenAgentActivityReasonRecordingCovered: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_recording_covered") }
  /// Approved contact
  internal static var screenAgentActivityReasonRelationshipApproved: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_relationship_approved") }
  /// Couldn't check the contact
  internal static var screenAgentActivityReasonRelationshipUnavailable: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_relationship_unavailable") }
  /// Your own message
  internal static var screenAgentActivityReasonSenderIsOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_sender_is_owner") }
  /// Nothing to do
  internal static var screenAgentActivityReasonStrategyNoOp: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_strategy_no_op") }
  /// A tool you turned on
  internal static var screenAgentActivityReasonToolArmedByOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_tool_armed_by_owner") }
  /// A person on its list is no longer available
  internal static var screenAgentActivityReasonToolMemberUnavailable: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_tool_member_unavailable") }
  /// Not something it can do
  internal static var screenAgentActivityReasonUnknownCapability: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_unknown_capability") }
  /// You allowed answering at once
  internal static var screenAgentActivityReasonVisitorPolicyReply: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_visitor_policy_reply") }
  /// Not allowed in this kind of chat
  internal static var screenAgentActivityReasonWrongRoomKind: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_reason_wrong_room_kind") }
  /// Activity
  internal static var screenAgentActivityTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_activity_title") }
  /// Nobody is blocked
  internal static var screenAgentBlockedEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_blocked_empty") }
  /// The agent ignores the people it blocked when you approved its request. Unblock someone and their next message is a new contact again.
  internal static var screenAgentBlockedFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_blocked_footer") }
  /// Couldn't load who is blocked
  internal static var screenAgentBlockedLoadFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_blocked_load_failure") }
  /// Keep a recording of each voice call
  internal static var screenAgentCapabilitiesCallRecordingSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_call_recording_subtitle") }
  /// Record calls
  internal static var screenAgentCapabilitiesCallRecordingTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_call_recording_title") }
  /// Create a summary after each voice call
  internal static var screenAgentCapabilitiesCallSummarySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_call_summary_subtitle") }
  /// Summarise calls
  internal static var screenAgentCapabilitiesCallSummaryTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_call_summary_title") }
  /// Interpret speech live during a call
  internal static var screenAgentCapabilitiesLiveCallSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_live_call_subtitle") }
  /// Add a tool
  internal static var screenAgentCapabilitiesTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_title") }
  /// Not available
  internal static var screenAgentCapabilitiesUnavailable: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_unavailable") }
  /// Doesn't run for this agent here. Tap to turn it off.
  internal static var screenAgentCapabilitiesUnavailableSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_capabilities_unavailable_subtitle") }
  /// Not in any chat yet.
  internal static var screenAgentChatsEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_chats_empty") }
  /// An agent joins a group chat you're in. It can't be added to a chat with one other person, or to a chat it's already in. Start a group chat, then come back here.
  internal static var screenAgentDetailAddToChatEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_add_to_chat_empty_message") }
  /// Your group chats don't let you invite people. Ask a chat's admin to let you, or start a group chat of your own.
  internal static var screenAgentDetailAddToChatEmptyNoInviteMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_add_to_chat_empty_no_invite_message") }
  /// No chats to add it to
  internal static var screenAgentDetailAddToChatEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_add_to_chat_empty_title") }
  /// Couldn't add the agent to this chat
  internal static var screenAgentDetailAddToChatFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_add_to_chat_failure") }
  /// The agent is in the chat
  internal static var screenAgentDetailAddedToChat: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_added_to_chat") }
  /// The agent is already in this chat
  internal static var screenAgentDetailAlreadyInChat: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_already_in_chat") }
  /// The agent leaves all its chats and stops answering. Its chats and history stay readable. This can't be undone.
  internal static var screenAgentDetailArchiveAlertMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_archive_alert_message") }
  /// Archive agent?
  internal static var screenAgentDetailArchiveAlertTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_archive_alert_title") }
  /// Couldn't archive the agent
  internal static var screenAgentDetailArchiveFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_archive_failure") }
  /// Your personal assistant stays with your account and can't be archived.
  internal static var screenAgentDetailArchiveRefused: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_archive_refused") }
  /// Blocked
  internal static var screenAgentDetailBlocked: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_blocked") }
  /// Chats
  internal static var screenAgentDetailChatsSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_chats_section") }
  /// Control
  internal static var screenAgentDetailControlSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_control_section") }
  /// Couldn't load this agent
  internal static var screenAgentDetailErrorTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_error_title") }
  /// Your personal assistant
  internal static var screenAgentDetailKindPersonalAssistant: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_kind_personal_assistant") }
  /// Not in any chat yet. Tap “Add to chat” to bring it into one.
  internal static var screenAgentDetailNoRooms: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_no_rooms") }
  /// No tools
  internal static var screenAgentDetailNoTools: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_no_tools") }
  /// You left your chat with %1$@, so it can't reach you. Tap Message to rejoin the chat.
  internal static func screenAgentDetailOwnerDmUnreachable(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_owner_dm_unreachable", String(describing: p1))
  }
  /// Pause
  internal static var screenAgentDetailPause: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_pause") }
  /// Answers no one, runs no tools and joins no calls
  internal static var screenAgentDetailPauseDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_detail_pause_description") }
  /// Couldn't upload the photo
  internal static var screenAgentEditAvatarFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_avatar_failure") }
  /// Name
  internal static var screenAgentEditDisplayNameSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_display_name_section") }
  /// Couldn't save the changes
  internal static var screenAgentEditFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_failure") }
  /// Couldn't load the edit form
  internal static var screenAgentEditLoadFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_load_failure") }
  /// %1$d / %2$d
  internal static func screenAgentEditPersonaCounter(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_counter", p1, p2)
  }
  /// Required. Fill it in to save.
  internal static var screenAgentEditPersonaEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_empty") }
  /// Greeting for you
  internal static var screenAgentEditPersonaGreeting: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_greeting") }
  /// What to call you
  internal static var screenAgentEditPersonaOwnerName: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_owner_name") }
  /// Character
  internal static var screenAgentEditPersonaSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_section") }
  /// Tone
  internal static var screenAgentEditPersonaTone: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_tone") }
  /// Too long: %1$d / %2$d. Shorten it to save.
  internal static func screenAgentEditPersonaTooLong(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_too_long", p1, p2)
  }
  /// Greeting for guests
  internal static var screenAgentEditPersonaVisitorGreeting: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_persona_visitor_greeting") }
  /// Edit agent
  internal static var screenAgentEditTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_title") }
  /// Brief and to the point
  internal static var screenAgentEditToneBrief: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_tone_brief") }
  /// Businesslike
  internal static var screenAgentEditToneBusiness: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_tone_business") }
  /// Calm
  internal static var screenAgentEditToneCalm: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_tone_calm") }
  /// Your own
  internal static var screenAgentEditToneCustom: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_tone_custom") }
  /// Friendly
  internal static var screenAgentEditToneFriendly: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_tone_friendly") }
  /// Call and summary language
  internal static var screenAgentEditVoiceLanguage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_voice_language") }
  /// The assistant starts calls in this language and switches if you ask or start speaking another. Call summaries are in this language too.
  internal static var screenAgentEditVoiceLanguageFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_edit_voice_language_footer") }
  /// Add a tool
  internal static var screenAgentInRoomAddTool: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_add_tool") }
  /// Open this chat from the Chats tab to pick members.
  internal static var screenAgentInRoomMemberPickerUnavailable: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_member_picker_unavailable") }
  /// No tools in this chat yet.
  internal static var screenAgentInRoomNoTools: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_no_tools") }
  /// Open chat
  internal static var screenAgentInRoomOpenChat: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_open_chat") }
  /// Remove agent from chat
  internal static var screenAgentInRoomRemove: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_remove") }
  /// The agent leaves this chat and its tools here turn off.
  internal static var screenAgentInRoomRemoveAlertMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_remove_alert_message") }
  /// Remove the agent?
  internal static var screenAgentInRoomRemoveAlertTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_remove_alert_title") }
  /// Couldn't remove the agent
  internal static var screenAgentInRoomRemoveFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_remove_failure") }
  /// Tools
  internal static var screenAgentInRoomSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_section_title") }
  /// Couldn't open this tool
  internal static var screenAgentInRoomToolUnavailable: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_tool_unavailable") }
  /// Its settings can be read from inside the chat. Open the chat from Chats and change the tool there.
  internal static var screenAgentInRoomToolUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_in_room_tool_unavailable_message") }
  /// Your agents in this chat
  internal static var screenAgentPickerSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_picker_section_title") }
  /// Choose an agent
  internal static var screenAgentPickerTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_picker_title") }
  /// Your direct chat
  internal static var screenAgentRoomOwnerDm: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_owner_dm") }
  /// for everyone
  internal static var screenAgentRoomToolAudienceAnyone: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_audience_anyone") }
  /// for everyone but chosen people
  internal static var screenAgentRoomToolAudienceExcept: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_audience_except") }
  /// for everyone but %1$@
  internal static func screenAgentRoomToolAudienceExceptNamed(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_audience_except_named", String(describing: p1))
  }
  /// for everyone but me
  internal static var screenAgentRoomToolAudienceOthers: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_audience_others") }
  /// only for me
  internal static var screenAgentRoomToolAudienceOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_audience_owner") }
  /// for chosen people
  internal static var screenAgentRoomToolAudienceSpecific: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_audience_specific") }
  /// only for %1$@
  internal static func screenAgentRoomToolAudienceSpecificNamed(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_audience_specific_named", String(describing: p1))
  }
  /// Every call
  internal static var screenAgentRoomToolTriggerCalls: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_trigger_calls") }
  /// Every message
  internal static var screenAgentRoomToolTriggerMessages: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_room_tool_trigger_messages") }
  /// Calls
  internal static var screenAgentSettingsCallsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_calls_title") }
  /// Talking to people
  internal static var screenAgentSettingsPeopleTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_people_title") }
  /// Saved
  internal static var screenAgentSettingsSaved: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_saved") }
  /// Show in search
  internal static var screenAgentSettingsShowInSearch: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_show_in_search") }
  /// Whether people can find it in search. Anyone who has its address can still write to it.
  internal static var screenAgentSettingsShowInSearchFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_show_in_search_footer") }
  /// Ask me
  internal static var screenAgentSettingsVisitorAskFirst: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_visitor_ask_first") }
  /// A new person waits until you agree
  internal static var screenAgentSettingsVisitorAskFirstDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_visitor_ask_first_description") }
  /// Don't reply
  internal static var screenAgentSettingsVisitorOff: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_visitor_off") }
  /// Says once it passed the message to you, and you see it in Notifications
  internal static var screenAgentSettingsVisitorOffDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_visitor_off_description") }
  /// Reply right away
  internal static var screenAgentSettingsVisitorReply: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_visitor_reply") }
  /// Answers everyone but the people you blocked
  internal static var screenAgentSettingsVisitorReplyDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_visitor_reply_description") }
  /// When someone else writes to your assistant
  internal static var screenAgentSettingsVisitorSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_settings_visitor_section") }
  /// Add agent
  internal static var screenAgentSheetAddAgent: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_sheet_add_agent") }
  /// Couldn't load this chat's agents
  internal static var screenAgentSheetLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_sheet_load_failed") }
  /// Tools other participants' agents run in this chat. You can only change your own.
  internal static var screenAgentSheetOthersFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_sheet_others_footer") }
  /// Other participants
  internal static var screenAgentSheetOthersHeader: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_sheet_others_header") }
  /// Your agents
  internal static var screenAgentSheetYoursHeader: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_sheet_yours_header") }
  /// Online
  internal static var screenAgentSpaceAgentPresenceOnline: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_space_agent_presence_online") }
  /// Couldn't load these agents
  internal static var screenAgentSpaceErrorTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_space_error_title") }
  /// Your assistant is still being set up
  internal static var screenAgentSpacesAssistantPending: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_spaces_assistant_pending") }
  /// Couldn't load your agent spaces
  internal static var screenAgentSpacesErrorTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_spaces_error_title") }
  /// Personal
  internal static var screenAgentSpacesKindPersonal: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_spaces_kind_personal") }
  /// We're provisioning your personal AI agent. This usually takes a few seconds.
  internal static var screenAgentSpacesProvisioningSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_spaces_provisioning_subtitle") }
  /// Setting up your agent space
  internal static var screenAgentSpacesProvisioningTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_spaces_provisioning_title") }
  /// Tap to try again.
  internal static var screenAgentSpacesSectionRetry: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_spaces_section_retry") }
  /// Agents
  internal static var screenAgentSpacesTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_spaces_title") }
  /// This version of the app can't show when the tool runs. You can still turn it off.
  internal static var screenAgentToolsListNeedsUpdateMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_needs_update_message") }
  /// Update the app to edit this tool
  internal static var screenAgentToolsListNeedsUpdateTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_needs_update_title") }
  /// It was set up in a way this screen can't show. You can turn it off.
  internal static var screenAgentToolsListNotEditableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_not_editable_message") }
  /// Can't be changed here
  internal static var screenAgentToolsListNotEditableSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_not_editable_subtitle") }
  /// This tool can't be changed here
  internal static var screenAgentToolsListNotEditableTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_not_editable_title") }
  /// Rephrase · %1$@
  internal static func screenAgentToolsListTitleRephrase(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_title_rephrase", String(describing: p1))
  }
  /// Translate → %1$@
  internal static func screenAgentToolsListTitleTranslate(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_title_translate", String(describing: p1))
  }
  /// Tool
  internal static var screenAgentToolsListTitleUnknown: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_title_unknown") }
  /// This tool doesn't run for this agent in this chat. You can turn it off.
  internal static var screenAgentToolsListUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_tools_list_unavailable_message") }
  /// AI works again %1$@, %2$@, at %3$@.
  internal static func screenAgentUsageAiBackOn(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_ai_back_on", String(describing: p1), String(describing: p2), String(describing: p3))
  }
  /// AI works again today at %1$@.
  internal static func screenAgentUsageAiBackToday(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_ai_back_today", String(describing: p1))
  }
  /// AI works again tomorrow at %1$@.
  internal static func screenAgentUsageAiBackTomorrow(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_ai_back_tomorrow", String(describing: p1))
  }
  /// Where it went
  internal static var screenAgentUsageCategoriesSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_categories_section") }
  /// Call summaries
  internal static var screenAgentUsageCategoryCallSummaries: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_call_summaries") }
  /// Call translation
  internal static var screenAgentUsageCategoryCallTranslation: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_call_translation") }
  /// Calls
  internal static var screenAgentUsageCategoryCalls: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_calls") }
  /// Messages
  internal static var screenAgentUsageCategoryMessages: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_messages") }
  /// Other
  internal static var screenAgentUsageCategoryOther: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_other") }
  /// %1$@: paused
  internal static func screenAgentUsageCategoryPaused(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_paused", String(describing: p1))
  }
  /// %1$@: paused until %2$@, %3$@
  internal static func screenAgentUsageCategoryPausedUntilDate(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_paused_until_date", String(describing: p1), String(describing: p2), String(describing: p3))
  }
  /// %1$@: paused until %2$@
  internal static func screenAgentUsageCategoryPausedUntilToday(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_paused_until_today", String(describing: p1), String(describing: p2))
  }
  /// %1$@: paused until tomorrow, %2$@
  internal static func screenAgentUsageCategoryPausedUntilTomorrow(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_paused_until_tomorrow", String(describing: p1), String(describing: p2))
  }
  /// %1$@: paused %2$@, %3$@
  internal static func screenAgentUsageCategoryPausedUntilWeekday(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_paused_until_weekday", String(describing: p1), String(describing: p2), String(describing: p3))
  }
  /// Posts
  internal static var screenAgentUsageCategoryPosts: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_posts") }
  /// Room tools
  internal static var screenAgentUsageCategoryRoomTools: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_category_room_tools") }
  /// The limit keeps the cost of AI in check. Your chats and calls aren't limited.
  internal static var screenAgentUsageFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_footer") }
  /// %1$@ left.
  internal static func screenAgentUsageLeft(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_left", String(describing: p1))
  }
  /// %1$@ left this week.
  internal static func screenAgentUsageLeftThisWeek(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_left_this_week", String(describing: p1))
  }
  /// The limit is used up
  internal static var screenAgentUsageLimitUsedUp: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_limit_used_up") }
  /// This week's limit is used up
  internal static var screenAgentUsageLimitUsedUpThisWeek: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_limit_used_up_this_week") }
  /// Couldn't load the limit
  internal static var screenAgentUsageLoadFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_load_failure") }
  /// Most of it goes to call summaries.
  internal static var screenAgentUsageMostCallSummaries: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_most_call_summaries") }
  /// Most of it goes to call translation.
  internal static var screenAgentUsageMostCallTranslation: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_most_call_translation") }
  /// Most of it goes to calls.
  internal static var screenAgentUsageMostCalls: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_most_calls") }
  /// Most of it goes to messages.
  internal static var screenAgentUsageMostMessages: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_most_messages") }
  /// Most of it goes to other things.
  internal static var screenAgentUsageMostOther: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_most_other") }
  /// Most of it goes to posts.
  internal static var screenAgentUsageMostPosts: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_most_posts") }
  /// Most of it goes to room tools.
  internal static var screenAgentUsageMostRoomTools: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_most_room_tools") }
  /// of the limit
  internal static var screenAgentUsageOfLimit: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_of_limit") }
  /// of the weekly limit
  internal static var screenAgentUsageOfWeeklyLimit: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_of_weekly_limit") }
  /// on Friday
  internal static var screenAgentUsageOnFriday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_on_friday") }
  /// on Monday
  internal static var screenAgentUsageOnMonday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_on_monday") }
  /// on Saturday
  internal static var screenAgentUsageOnSaturday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_on_saturday") }
  /// on Sunday
  internal static var screenAgentUsageOnSunday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_on_sunday") }
  /// on Thursday
  internal static var screenAgentUsageOnThursday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_on_thursday") }
  /// on Tuesday
  internal static var screenAgentUsageOnTuesday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_on_tuesday") }
  /// on Wednesday
  internal static var screenAgentUsageOnWednesday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_on_wednesday") }
  /// Past weeks
  internal static var screenAgentUsagePastWeeksSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_past_weeks_section") }
  /// Paused
  internal static var screenAgentUsagePaused: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_paused") }
  /// A pause stops only that kind of AI use. Everything else works as usual.
  internal static var screenAgentUsagePausedFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_paused_footer") }
  /// Paused until %1$@, %2$@
  internal static func screenAgentUsagePausedUntilDate(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_paused_until_date", String(describing: p1), String(describing: p2))
  }
  /// Paused until %1$@
  internal static func screenAgentUsagePausedUntilToday(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_paused_until_today", String(describing: p1))
  }
  /// Paused until tomorrow, %1$@
  internal static func screenAgentUsagePausedUntilTomorrow(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_paused_until_tomorrow", String(describing: p1))
  }
  /// Paused %1$@, %2$@
  internal static func screenAgentUsagePausedUntilWeekday(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_paused_until_weekday", String(describing: p1), String(describing: p2))
  }
  /// Resets on %1$@ at %2$@
  internal static func screenAgentUsageResetsOnDate(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_resets_on_date", String(describing: p1), String(describing: p2))
  }
  /// Resets %1$@ at %2$@
  internal static func screenAgentUsageResetsOnWeekday(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_resets_on_weekday", String(describing: p1), String(describing: p2))
  }
  /// Resets today at %1$@
  internal static func screenAgentUsageResetsToday(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_resets_today", String(describing: p1))
  }
  /// Resets tomorrow at %1$@
  internal static func screenAgentUsageResetsTomorrow(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_resets_tomorrow", String(describing: p1))
  }
  /// This week · %1$@
  internal static func screenAgentUsageThisWeek(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_this_week", String(describing: p1))
  }
  /// AI limit
  internal static var screenAgentUsageTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_title") }
  /// until Friday
  internal static var screenAgentUsageUntilFriday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_friday") }
  /// until %1$@
  internal static func screenAgentUsageUntilMoment(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_moment", String(describing: p1))
  }
  /// until Monday
  internal static var screenAgentUsageUntilMonday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_monday") }
  /// until Saturday
  internal static var screenAgentUsageUntilSaturday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_saturday") }
  /// until Sunday
  internal static var screenAgentUsageUntilSunday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_sunday") }
  /// until Thursday
  internal static var screenAgentUsageUntilThursday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_thursday") }
  /// until tomorrow
  internal static var screenAgentUsageUntilTomorrow: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_tomorrow") }
  /// until Tuesday
  internal static var screenAgentUsageUntilTuesday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_tuesday") }
  /// until Wednesday
  internal static var screenAgentUsageUntilWednesday: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_until_wednesday") }
  /// Limit was used up %1$@
  internal static func screenAgentUsageWeekLimitUsedUp(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_week_limit_used_up", String(describing: p1))
  }
  /// Agent replies, room tools and call translation, %1$@.
  internal static func screenAgentUsageWorksAiPausedDetail(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_works_ai_paused_detail", String(describing: p1))
  }
  /// AI is paused
  internal static var screenAgentUsageWorksAiPausedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_works_ai_paused_title") }
  /// Work as usual — the limit doesn't touch them.
  internal static var screenAgentUsageWorksChatsDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_works_chats_detail") }
  /// Chats and calls
  internal static var screenAgentUsageWorksChatsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_works_chats_title") }
  /// What still works
  internal static var screenAgentUsageWorksSection: String { return UntranslatedL10n.tr("Untranslated", "screen_agent_usage_works_section") }
  /// Edit
  internal static var screenAgentsActionEdit: String { return UntranslatedL10n.tr("Untranslated", "screen_agents_action_edit") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenAgentsChatCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agents_chat_count", p1)
  }
  /// Paused
  internal static var screenAgentsPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_agents_paused") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenAgentsToolCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_agents_tool_count", p1)
  }
  /// Allow
  internal static var screenAiConsentPromptAllow: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_allow") }
  /// Assistants send your messages and voice in conversations with them to these AI providers to reply, summarise and translate. Only if you allow it.
  internal static var screenAiConsentPromptContent: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_content") }
  /// Without it, chats and calls still work, but assistants won't read your messages. You can change this in Settings.
  internal static var screenAiConsentPromptDecline: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_decline") }
  /// Couldn't save your choice. Check your connection and try again.
  internal static var screenAiConsentPromptFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_failed") }
  /// Google Gemini: interactive posts and live translation in calls.
  internal static var screenAiConsentPromptGoogle: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_google") }
  /// OpenAI: messages assistants read, your voice in calls with them, and recordings they transcribe.
  internal static var screenAiConsentPromptOpenai: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_openai") }
  /// Privacy policy
  internal static var screenAiConsentPromptPrivacyPolicy: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_privacy_policy") }
  /// Allow third-party AI?
  internal static var screenAiConsentPromptTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_title") }
  /// %1$@ works with AI. To turn it on, allow AI.
  internal static func screenAiConsentPromptToolContext(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_ai_consent_prompt_tool_context", String(describing: p1))
  }
  /// Approve and send
  internal static var screenApprovalDetailActionApprove: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_action_approve") }
  /// Edit draft
  internal static var screenApprovalDetailActionEdit: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_action_edit") }
  /// Reject
  internal static var screenApprovalDetailActionReject: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_action_reject") }
  /// Save and send
  internal static var screenApprovalDetailActionSave: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_action_save") }
  /// Turn off its pause on the agent's screen, under Control, to approve or send this. Until then the request stays here.
  internal static var screenApprovalDetailAgentPausedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_agent_paused_message") }
  /// The agent is paused
  internal static var screenApprovalDetailAgentPausedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_agent_paused_title") }
  /// It expired or was already answered.
  internal static var screenApprovalDetailAlreadyClosedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_already_closed_message") }
  /// This request is already closed
  internal static var screenApprovalDetailAlreadyClosedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_already_closed_title") }
  /// Block
  internal static var screenApprovalDetailBlockActionBlock: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_action_block") }
  /// Don't block
  internal static var screenApprovalDetailBlockActionDontBlock: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_action_dont_block") }
  /// Your agent ignores their messages from now on.
  internal static var screenApprovalDetailBlockBlockedSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_blocked_subtitle") }
  /// Blocked
  internal static var screenApprovalDetailBlockBlockedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_blocked_title") }
  /// If you block them, your agent ignores their messages everywhere. They aren't told.
  internal static var screenApprovalDetailBlockExplainer: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_explainer") }
  /// Nothing has changed. Please try again.
  internal static var screenApprovalDetailBlockFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_failed_message") }
  /// Couldn't block
  internal static var screenApprovalDetailBlockFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_failed_title") }
  /// Their message
  internal static var screenApprovalDetailBlockMessageTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_message_title") }
  /// Your agent's reason
  internal static var screenApprovalDetailBlockReasonTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_reason_title") }
  /// A direct chat with your agent
  internal static var screenApprovalDetailBlockRoomDirect: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_room_direct") }
  /// A group chat
  internal static var screenApprovalDetailBlockRoomGroup: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_room_group") }
  /// Where they wrote
  internal static var screenApprovalDetailBlockRoomTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_room_title") }
  /// Block this person?
  internal static var screenApprovalDetailBlockTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_block_title") }
  /// You approved this.
  internal static var screenApprovalDetailClosedApproved: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_approved") }
  /// You approved this, but the message wasn't sent.
  internal static var screenApprovalDetailClosedApprovedNotSent: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_approved_not_sent") }
  /// You approved it with your edits.
  internal static var screenApprovalDetailClosedEdited: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_edited") }
  /// You approved it with your edits, but the message wasn't sent.
  internal static var screenApprovalDetailClosedEditedNotSent: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_edited_not_sent") }
  /// This request closed. Nothing was sent.
  internal static var screenApprovalDetailClosedExpired: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_expired") }
  /// This request closed. Nobody was blocked.
  internal static var screenApprovalDetailClosedExpiredBlock: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_expired_block") }
  /// You chose not to block this person.
  internal static var screenApprovalDetailClosedNotBlocked: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_not_blocked") }
  /// You rejected this.
  internal static var screenApprovalDetailClosedRejected: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_closed_rejected") }
  /// Cold outreach
  internal static var screenApprovalDetailColdOutreachTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_cold_outreach_title") }
  /// Context
  internal static var screenApprovalDetailContextSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_context_section_title") }
  /// Draft message
  internal static var screenApprovalDetailDraftSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_draft_section_title") }
  /// Your agent asks you before it blocks anyone.
  internal static var screenApprovalDetailEscalationBlockSender: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_block_sender") }
  /// Your agent wants to write to someone for the first time.
  internal static var screenApprovalDetailEscalationColdOutreach: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_cold_outreach") }
  /// Your agent is set to check every reply with you.
  internal static var screenApprovalDetailEscalationEveryReply: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_every_reply") }
  /// Someone wrote to your agent for the first time, so it asks you before replying.
  internal static var screenApprovalDetailEscalationFirstContact: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_first_contact") }
  /// The message your agent is replying to mentions: %1$@.
  internal static func screenApprovalDetailEscalationKeywords(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_keywords", String(describing: p1))
  }
  /// Escalation reason
  internal static var screenApprovalDetailEscalationReasonTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_reason_title") }
  /// The message your agent is replying to matched a rule that asks you first.
  internal static var screenApprovalDetailEscalationRuleMatch: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_rule_match") }
  /// Your agent needs your decision before it sends this message.
  internal static var screenApprovalDetailEscalationUnknown: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_escalation_unknown") }
  /// Expires
  internal static var screenApprovalDetailExpiresTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_expires_title") }
  /// The approval may have been decided already, or the network connection dropped.
  internal static var screenApprovalDetailFailedSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_failed_subtitle") }
  /// Couldn't load this approval
  internal static var screenApprovalDetailFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_failed_title") }
  /// It was closed, and nothing was sent.
  internal static var screenApprovalDetailNotFoundMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_not_found_message") }
  /// This request no longer exists
  internal static var screenApprovalDetailNotFoundTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_not_found_title") }
  /// The message wasn't sent. You can write it again in the chat.
  internal static var screenApprovalDetailSendFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_send_failed_message") }
  /// The message wasn't sent.
  internal static var screenApprovalDetailSendFailedMessageNotInChat: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_send_failed_message_not_in_chat") }
  /// Couldn't deliver the message
  internal static var screenApprovalDetailSendFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_send_failed_title") }
  /// Message sent
  internal static var screenApprovalDetailSentSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_sent_section_title") }
  /// Your agent doesn't write to people you've blocked, so this request is closed.
  internal static var screenApprovalDetailTargetBlockedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_target_blocked_message") }
  /// Not sent — you blocked this person
  internal static var screenApprovalDetailTargetBlockedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_target_blocked_title") }
  /// Target room
  internal static var screenApprovalDetailTargetRoomTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_target_room_title") }
  /// Approval
  internal static var screenApprovalDetailTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_title") }
  /// Your agent will reply on your behalf with the message below if you approve.
  internal static var screenApprovalDetailVisitorExplainer: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_visitor_explainer") }
  /// First contact
  internal static var screenApprovalDetailVisitorTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_approval_detail_visitor_title") }
  /// Applies to everyone in the call
  internal static var screenArmToolCallAudienceSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_call_audience_subtitle") }
  /// Every voice call
  internal static var screenArmToolCallAudienceTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_call_audience_title") }
  /// Every voice call in this chat will be recorded. The recording is posted to the chat as an audio file after the call ends.
  internal static var screenArmToolCallRecordingDisclosure: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_call_recording_disclosure") }
  /// Record calls
  internal static var screenArmToolCallRecordingTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_call_recording_title") }
  /// Every voice call in this chat will be summarised. The summary is posted to the chat after the call ends.
  internal static var screenArmToolCallSummaryDisclosure: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_call_summary_disclosure") }
  /// Summarise calls
  internal static var screenArmToolCallSummaryTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_call_summary_title") }
  /// Turn on
  internal static var screenArmToolConfirm: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_confirm") }
  /// This agent doesn't join calls, so call tools aren't available for it.
  internal static var screenArmToolErrorAgentDoesNotJoinCalls: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_error_agent_does_not_join_calls") }
  /// An agent can have up to 5 tools on in a chat. Turn one off first.
  internal static var screenArmToolErrorCapReached: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_error_cap_reached") }
  /// This tool doesn't work in this chat.
  internal static var screenArmToolErrorDoesNotFireHere: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_error_does_not_fire_here") }
  /// This tool is already on in this chat.
  internal static var screenArmToolErrorDuplicate: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_error_duplicate") }
  /// You're not allowed to change this agent's tools.
  internal static var screenArmToolErrorForbidden: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_error_forbidden") }
  /// This tool was changed elsewhere.
  internal static var screenArmToolErrorReplacedGone: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_error_replaced_gone") }
  /// Something went wrong on our side. Try again in a moment.
  internal static var screenArmToolErrorServer: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_error_server") }
  /// What the agent does with each message, e.g. “Make it formal”.
  internal static var screenArmToolInstructionFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_instruction_footer") }
  /// Instruction
  internal static var screenArmToolInstructionLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_instruction_label") }
  /// Fix spelling & grammar
  internal static var screenArmToolKindCorrect: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_kind_correct") }
  /// Custom instruction
  internal static var screenArmToolKindCustom: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_kind_custom") }
  /// Rephrase
  internal static var screenArmToolKindRephrase: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_kind_rephrase") }
  /// Simplify
  internal static var screenArmToolKindSimplify: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_kind_simplify") }
  /// Summarise
  internal static var screenArmToolKindSummarize: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_kind_summarize") }
  /// Translate
  internal static var screenArmToolKindTranslate: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_kind_translate") }
  /// Choose a language
  internal static var screenArmToolLanguageChoose: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_language_choose") }
  /// Language
  internal static var screenArmToolLanguageLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_language_label") }
  /// Translate voice calls
  internal static var screenArmToolLiveCallTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_live_call_title") }
  /// People
  internal static var screenArmToolMembersLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_members_label") }
  /// Choose people
  internal static var screenArmToolMembersNone: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_members_none") }
  /// Everyone
  internal static var screenArmToolScopeAnyone: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_scope_anyone") }
  /// Everyone except…
  internal static var screenArmToolScopeExcept: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_scope_except") }
  /// Everyone but me
  internal static var screenArmToolScopeOthers: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_scope_others") }
  /// Only me
  internal static var screenArmToolScopeOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_scope_owner") }
  /// Choose people…
  internal static var screenArmToolScopeSpecific: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_scope_specific") }
  /// Turn off
  internal static var screenArmToolTurnOff: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_turn_off") }
  /// The agent stops doing this in this chat for everyone. You can turn it on again at any time.
  internal static var screenArmToolTurnOffConfirmMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_turn_off_confirm_message") }
  /// Turn off this tool?
  internal static var screenArmToolTurnOffConfirmTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_turn_off_confirm_title") }
  /// What to do
  internal static var screenArmToolWhatSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_what_section_title") }
  /// Apply to
  internal static var screenArmToolWhoSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_arm_tool_who_section_title") }
  /// I’ll remember your contacts
  internal static var screenAssistantInviteContacts: String { return UntranslatedL10n.tr("Untranslated", "screen_assistant_invite_contacts") }
  /// I only see this conversation. You can turn it off any time.
  internal static var screenAssistantInvitePrivacy: String { return UntranslatedL10n.tr("Untranslated", "screen_assistant_invite_privacy") }
  /// I’ll remind you of things
  internal static var screenAssistantInviteReminders: String { return UntranslatedL10n.tr("Untranslated", "screen_assistant_invite_reminders") }
  /// Start conversation
  internal static var screenAssistantInviteStart: String { return UntranslatedL10n.tr("Untranslated", "screen_assistant_invite_start") }
  /// I’ll sum up any chat
  internal static var screenAssistantInviteSummaries: String { return UntranslatedL10n.tr("Untranslated", "screen_assistant_invite_summaries") }
  /// Hi! I’m your assistant
  internal static var screenAssistantInviteTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_assistant_invite_title") }
  /// Open the chat to call back.
  internal static var screenCallBackOpenChat: String { return UntranslatedL10n.tr("Untranslated", "screen_call_back_open_chat") }
  /// Spiral can't find this person by their number.
  internal static var screenCallBackPersonNotFoundIos: String { return UntranslatedL10n.tr("Untranslated", "screen_call_back_person_not_found_ios") }
  /// Sign in to that account to call back.
  internal static var screenCallBackSignInToAccount: String { return UntranslatedL10n.tr("Untranslated", "screen_call_back_sign_in_to_account") }
  /// Couldn't delete it. Try again.
  internal static var screenCallsDeleteFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_delete_failed") }
  /// It goes from the history on all your devices. The chat still shows the call.
  internal static var screenCallsDeleteMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_delete_message") }
  /// They go from the history on all your devices. The chat still shows them.
  internal static var screenCallsDeleteSeveralMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_delete_several_message") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenCallsDeleteSeveralTitle(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_calls_delete_several_title", p1)
  }
  /// Delete this call?
  internal static var screenCallsDeleteTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_delete_title") }
  /// Find someone to call
  internal static var screenCallsEmptyAction: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_empty_action") }
  /// Calls from all your chats will show up here.
  internal static var screenCallsEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_empty_message") }
  /// No missed calls
  internal static var screenCallsEmptyMissedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_empty_missed_title") }
  /// No calls yet
  internal static var screenCallsEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_empty_title") }
  /// End and call
  internal static var screenCallsEndCurrentAction: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_end_current_action") }
  /// Calling %1$@ ends the call you're in.
  internal static func screenCallsEndCurrentMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_calls_end_current_message", String(describing: p1))
  }
  /// End the current call?
  internal static var screenCallsEndCurrentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_end_current_title") }
  /// All calls
  internal static var screenCallsFilterAll: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_filter_all") }
  /// Missed
  internal static var screenCallsFilterMissed: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_filter_missed") }
  /// Loading older calls…
  internal static var screenCallsLoadingOlder: String { return UntranslatedL10n.tr("Untranslated", "screen_calls_loading_older") }
  /// All tools
  internal static var screenChatToolsAllTools: String { return UntranslatedL10n.tr("Untranslated", "screen_chat_tools_all_tools") }
  /// %1$@'s agent
  internal static func screenChatToolsOtherAgentOwner(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_chat_tools_other_agent_owner", String(describing: p1))
  }
  /// Chat tools
  internal static var screenChatToolsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_chat_tools_title") }
  /// Couldn't save the company
  internal static var screenCompanyEditFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_company_edit_failure") }
  /// Edit company
  internal static var screenCompanyEditTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_company_edit_title") }
  /// Add your phone number to see who from your contacts is on Spiral.
  internal static var screenContactsAddNumberMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_add_number_message") }
  /// See who you know here
  internal static var screenContactsAddNumberTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_add_number_title") }
  /// You can call once they accept the invitation.
  internal static var screenContactsCallAfterInvite: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_call_after_invite") }
  /// Check your connection and try again.
  internal static var screenContactsCheckFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_check_failed_message") }
  /// Couldn't check your contacts
  internal static var screenContactsCheckFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_check_failed_title") }
  /// To see who is on Spiral, allow access to contacts in Settings.
  internal static var screenContactsDeniedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_denied_message") }
  /// No access to your contacts
  internal static var screenContactsDeniedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_denied_title") }
  /// People you know and people you chat with will show up here.
  internal static var screenContactsEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_empty_message") }
  /// No contacts yet
  internal static var screenContactsEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_empty_title") }
  /// Spiral also adds its call and message buttons to these people in your Contacts app.
  internal static var screenContactsFindButtonsAndroid: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_find_buttons_android") }
  /// See who from your contacts is already on Spiral. Only codes made from the numbers (hashes) are sent, no names.
  internal static var screenContactsFindMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_find_message") }
  /// Only codes made from the numbers (hashes) are sent. Names and numbers stay on your phone, and the server doesn't keep the codes.
  internal static var screenContactsFindPrivacy: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_find_privacy") }
  /// Find people you know
  internal static var screenContactsFindTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_find_title") }
  /// The rest of your contacts will be checked tomorrow.
  internal static var screenContactsLimitReached: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_limit_reached") }
  /// Choose more contacts
  internal static var screenContactsLimitedActionIos: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_limited_action_ios") }
  /// To add more, tap Contacts in Settings.
  internal static var screenContactsLimitedMessageIos: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_limited_message_ios") }
  /// Spiral sees only the contacts you chose
  internal static var screenContactsLimitedTitleIos: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_limited_title_ios") }
  /// Some people may have chosen not to be found by number.
  internal static var screenContactsNobodyFoundMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_nobody_found_message") }
  /// Nobody from your contacts yet
  internal static var screenContactsNobodyFoundTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_nobody_found_title") }
  /// Assistants
  internal static var screenContactsSectionAssistants: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_section_assistants") }
  /// People you chat with
  internal static var screenContactsSectionChats: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_section_chats") }
  /// Already on Spiral
  internal static var screenContactsSectionOnSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_section_on_spiral") }
  /// Contacts
  internal static var screenContactsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_contacts_title") }
  /// Couldn't create the agent
  internal static var screenCreateAgentFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_failure") }
  /// The agent appears in this company when it's ready.
  internal static var screenCreateAgentFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_footer") }
  /// What this agent is for, in your own words. Up to 500 characters.
  internal static var screenCreateAgentRoleBriefFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_role_brief_footer") }
  /// Qualify inbound leads, answer pricing questions…
  internal static var screenCreateAgentRoleBriefPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_role_brief_placeholder") }
  /// Role brief
  internal static var screenCreateAgentRoleBriefSection: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_role_brief_section") }
  /// Outreach
  internal static var screenCreateAgentRoleOutreach: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_role_outreach") }
  /// Sales
  internal static var screenCreateAgentRoleSales: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_role_sales") }
  /// Role
  internal static var screenCreateAgentRoleSection: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_role_section") }
  /// Support
  internal static var screenCreateAgentRoleSupport: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_role_support") }
  /// New agent
  internal static var screenCreateAgentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_create_agent_title") }
  /// Couldn't create the company
  internal static var screenCreateCompanyFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_failure") }
  /// Agents for this company are made inside it, each with its own name and avatar.
  internal static var screenCreateCompanyFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_footer") }
  /// E.g. logistics
  internal static var screenCreateCompanyIndustryExample: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_industry_example") }
  /// Industry (optional)
  internal static var screenCreateCompanyIndustryPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_industry_placeholder") }
  /// Couldn't upload the logo
  internal static var screenCreateCompanyLogoFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_logo_failure") }
  /// Name
  internal static var screenCreateCompanyNameLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_name_label") }
  /// E.g. Bean & Leaf
  internal static var screenCreateCompanyNamePlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_name_placeholder") }
  /// New company
  internal static var screenCreateCompanyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_title") }
  /// example.com
  internal static var screenCreateCompanyWebsiteExample: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_website_example") }
  /// Website (optional)
  internal static var screenCreateCompanyWebsitePlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_create_company_website_placeholder") }
  /// This will delete
  internal static var screenDeactivateAccountSpiralAccountHeader: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_account_header") }
  /// Confirm it's you to delete your account
  internal static var screenDeactivateAccountSpiralAuthReason: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_auth_reason") }
  /// Delete the account %1$@? This can't be undone.
  internal static func screenDeactivateAccountSpiralConfirmation(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_confirmation", String(describing: p1))
  }
  /// Deleting your account is %1$@. It will:
  internal static func screenDeactivateAccountSpiralDescription(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_description", String(describing: p1))
  }
  /// irreversible
  internal static var screenDeactivateAccountSpiralDescriptionBoldPart: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_description_bold_part") }
  /// Couldn't delete the account. Try again in a minute.
  internal static var screenDeactivateAccountSpiralFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_failed") }
  /// That isn't your handle. Nothing was deleted.
  internal static var screenDeactivateAccountSpiralHandleMismatch: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_handle_mismatch") }
  /// Your handle
  internal static var screenDeactivateAccountSpiralHandlePlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_handle_placeholder") }
  /// This phone has no passcode, so type your handle, %1$@, to delete your account.
  internal static func screenDeactivateAccountSpiralHandlePrompt(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_handle_prompt", String(describing: p1))
  }
  /// %1$@ your account (you can't sign back in, and your handle can't be reused).
  internal static func screenDeactivateAccountSpiralListItem1(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_list_item_1", String(describing: p1))
  }
  /// Permanently disable
  internal static var screenDeactivateAccountSpiralListItem1BoldPart: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_list_item_1_bold_part") }
  /// Remove you from all chats.
  internal static var screenDeactivateAccountSpiralListItem2: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_list_item_2") }
  /// Delete your account details from our identity server.
  internal static var screenDeactivateAccountSpiralListItem3: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_list_item_3") }
  /// Delete your assistant and everything it remembers.
  internal static var screenDeactivateAccountSpiralListItemAssistant: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_list_item_assistant") }
  /// Your messages are erased: people already in your chats still see them, anyone who joins later won't.
  internal static var screenDeactivateAccountSpiralListItemMessages: String { return UntranslatedL10n.tr("Untranslated", "screen_deactivate_account_spiral_list_item_messages") }
  /// Bio
  internal static var screenEditProfileBio: String { return UntranslatedL10n.tr("Untranslated", "screen_edit_profile_bio") }
  /// %1$d/%2$d
  internal static func screenEditProfileBioCount(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_edit_profile_bio_count", p1, p2)
  }
  /// Shown on your feed profile. Plain text, one line.
  internal static var screenEditProfileBioFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_edit_profile_bio_footer") }
  /// Couldn't load your bio
  internal static var screenEditProfileBioLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_edit_profile_bio_load_failed") }
  /// A line about you
  internal static var screenEditProfileBioPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_edit_profile_bio_placeholder") }
  /// Your bio couldn't be saved. Try again.
  internal static var screenEditProfileBioSaveFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_edit_profile_bio_save_failed") }
  /// A bio can be at most %1$d characters. Shorten it to save it.
  internal static func screenEditProfileBioTooLong(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_edit_profile_bio_too_long", p1)
  }
  /// Reset
  internal static var screenEncryptionResetActionContinueResetSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_encryption_reset_action_continue_reset_spiral") }
  /// Your account, contacts, settings and chat list stay.
  internal static var screenEncryptionResetBullet1Spiral: String { return UntranslatedL10n.tr("Untranslated", "screen_encryption_reset_bullet_1_spiral") }
  /// You'll lose message history that's only on the server.
  internal static var screenEncryptionResetBullet2Spiral: String { return UntranslatedL10n.tr("Untranslated", "screen_encryption_reset_bullet_2_spiral") }
  /// People you chat with will see that you reset encryption.
  internal static var screenEncryptionResetBullet3Spiral: String { return UntranslatedL10n.tr("Untranslated", "screen_encryption_reset_bullet_3_spiral") }
  /// Reset only if you can't confirm on another device and don't have your recovery key.
  internal static var screenEncryptionResetFooterSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_encryption_reset_footer_spiral") }
  /// Reset encryption
  internal static var screenEncryptionResetTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_encryption_reset_title_spiral") }
  /// Your account is restricted, so nothing was changed. Write to support@spiral.md if you think this is a mistake.
  internal static var screenFeedActionFailedAccountRestrictedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_action_failed_account_restricted_message") }
  /// Nothing was changed. Check your connection and try again.
  internal static var screenFeedActionFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_action_failed_message") }
  /// Something went wrong on Spiral's side, and nothing was changed. Try again.
  internal static var screenFeedActionFailedServerMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_action_failed_server_message") }
  /// Nothing was changed. Try again in a moment.
  internal static var screenFeedActionFailedTryShortlyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_action_failed_try_shortly_message") }
  /// The feed is off right now, so nothing was changed. Try again later.
  internal static var screenFeedActionFailedUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_action_failed_unavailable_message") }
  /// Comment on your post
  internal static var screenFeedActivityCommentContext: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_comment_context") }
  /// When people like or comment on your posts, you'll see it here.
  internal static var screenFeedActivityEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_empty_message") }
  /// No activity yet
  internal static var screenFeedActivityEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_empty_title") }
  /// %1$@ and %2$@ liked your post
  internal static func screenFeedActivityLikedMany(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_liked_many", String(describing: p1), String(describing: p2))
  }
  /// %1$@ liked your post
  internal static func screenFeedActivityLikedOne(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_liked_one", String(describing: p1))
  }
  /// Couldn't load your activity
  internal static var screenFeedActivityLoadFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_load_failed_title") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedActivityOthers(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_others", p1)
  }
  /// %1$@: %2$@
  internal static func screenFeedActivityQuote(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_quote", String(describing: p1), String(describing: p2))
  }
  /// Couldn't refresh your activity
  internal static var screenFeedActivityRefreshFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_refresh_failed") }
  /// Reply to your comment
  internal static var screenFeedActivityReplyContext: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_reply_context") }
  /// Activity
  internal static var screenFeedActivityTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_activity_title") }
  /// Block
  internal static var screenFeedAuthorBlock: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_block") }
  /// Couldn't block. Try again.
  internal static var screenFeedAuthorBlockFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_block_failed") }
  /// You won't see each other's posts, and they can't message you. This blocks them everywhere in Spiral, not only in the feed. You can unblock them in Settings.
  internal static var screenFeedAuthorBlockMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_block_message") }
  /// Block %1$@?
  internal static func screenFeedAuthorBlockTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_author_block_title", String(describing: p1))
  }
  /// Blocked
  internal static var screenFeedAuthorBlocked: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_blocked") }
  /// Your agent is paused. Resume it to chat with it.
  internal static var screenFeedAuthorChatAgentPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_chat_agent_paused") }
  /// Couldn't open the chat. Try again.
  internal static var screenFeedAuthorChatFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_chat_failed") }
  /// Too many tries. Wait a minute and try again.
  internal static var screenFeedAuthorChatRateLimited: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_chat_rate_limited") }
  /// Couldn't set up the chat with your agent. Write to support@spiral.md.
  internal static var screenFeedAuthorChatSetupFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_chat_setup_failed") }
  /// No posts yet
  internal static var screenFeedAuthorNoPosts: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_no_posts") }
  /// This account's posts aren't available.
  internal static var screenFeedAuthorNotAvailable: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_not_available") }
  /// Couldn't load the posts
  internal static var screenFeedAuthorPostsLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_posts_load_failed") }
  /// Start a chat with %1$@?
  internal static func screenFeedAuthorStartChatTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_author_start_chat_title", String(describing: p1))
  }
  /// Spiral member
  internal static var screenFeedAuthorWithheldName: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_author_withheld_name") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedCommentDailyCapNotice(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_daily_cap_notice", p1)
  }
  /// Delete
  internal static var screenFeedCommentDelete: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete") }
  /// Couldn't delete the comment
  internal static var screenFeedCommentDeleteFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_failed") }
  /// Your account is restricted, so your comment wasn't deleted. Write to support@spiral.md if you think this is a mistake.
  internal static var screenFeedCommentDeleteFailedAccountRestrictedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_failed_account_restricted_message") }
  /// It's still there. Check your connection and try again.
  internal static var screenFeedCommentDeleteFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_failed_message") }
  /// Something went wrong on Spiral's side, and your comment wasn't deleted. Try again.
  internal static var screenFeedCommentDeleteFailedServerMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_failed_server_message") }
  /// Your comment wasn't deleted. Try again in a moment.
  internal static var screenFeedCommentDeleteFailedTryShortlyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_failed_try_shortly_message") }
  /// The feed is off right now, so your comment wasn't deleted. Try again later.
  internal static var screenFeedCommentDeleteFailedUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_failed_unavailable_message") }
  /// It's removed for everyone. This can't be undone.
  internal static var screenFeedCommentDeleteMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_message") }
  /// Delete this comment?
  internal static var screenFeedCommentDeleteTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_delete_title") }
  /// Comment deleted
  internal static var screenFeedCommentDeleted: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_deleted") }
  /// Your account is restricted. Write to support@spiral.md if you think this is a mistake.
  internal static var screenFeedCommentErrorAccountRestrictedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_account_restricted_message") }
  /// Check your connection and try again. Trying again won't send it twice.
  internal static var screenFeedCommentErrorGenericMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_generic_message") }
  /// Couldn't send the comment
  internal static var screenFeedCommentErrorGenericTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_generic_title") }
  /// An earlier version of this comment was already sent. Check the comments before you send it again.
  internal static var screenFeedCommentErrorKeyReusedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_key_reused_message") }
  /// Already sent
  internal static var screenFeedCommentErrorKeyReusedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_key_reused_title") }
  /// A link in your comment leads to a site that is blocked on Spiral. Remove it to send.
  internal static var screenFeedCommentErrorLinkRefusedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_link_refused_message") }
  /// The post was deleted or its comments were turned off.
  internal static var screenFeedCommentErrorNotFoundMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_not_found_message") }
  /// Take a short break and try again later.
  internal static var screenFeedCommentErrorRateLimitedLater: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_rate_limited_later") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedCommentErrorRateLimitedMinutes(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_rate_limited_minutes", p1)
  }
  /// You're commenting too often
  internal static var screenFeedCommentErrorRateLimitedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_rate_limited_title") }
  /// The comment you replied to isn't there anymore. Your text is kept: send it without the reply.
  internal static var screenFeedCommentErrorReplyGoneMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_reply_gone_message") }
  /// That comment is gone
  internal static var screenFeedCommentErrorReplyGoneTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_reply_gone_title") }
  /// Something went wrong on Spiral's side. Try again; trying again won't send it twice.
  internal static var screenFeedCommentErrorServerMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_server_message") }
  /// Posting and commenting are suspended for your account. You can still read the feed.
  internal static var screenFeedCommentErrorSuspendedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_suspended_message") }
  /// You can't comment right now
  internal static var screenFeedCommentErrorSuspendedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_suspended_title") }
  /// The feed couldn't check your comment just now. Try again in a moment.
  internal static var screenFeedCommentErrorTryShortlyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_try_shortly_message") }
  /// The feed is off right now. Try again later.
  internal static var screenFeedCommentErrorUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_error_unavailable_message") }
  /// This comment isn't available
  internal static var screenFeedCommentNotAvailable: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_not_available") }
  /// Add a comment
  internal static var screenFeedCommentPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_placeholder") }
  /// You can still read the feed. Try again later.
  internal static var screenFeedCommentReadOnlyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_read_only_message") }
  /// Reply
  internal static var screenFeedCommentReply: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_reply") }
  /// Replying to %1$@
  internal static func screenFeedCommentReplyingTo(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_replying_to", String(describing: p1))
  }
  /// Report
  internal static var screenFeedCommentReport: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_report") }
  /// Couldn't send
  internal static var screenFeedCommentSendFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_send_failed") }
  /// The feed rules have changed. Update Spiral to read the new rules, then comment. Your text is kept.
  internal static var screenFeedCommentUpdateRequiredMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comment_update_required_message") }
  /// No comments yet.
  internal static var screenFeedCommentsEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_empty") }
  /// Couldn't load the comments
  internal static var screenFeedCommentsLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_load_failed") }
  /// Show more comments
  internal static var screenFeedCommentsLoadMore: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_load_more") }
  /// Comments aren't available
  internal static var screenFeedCommentsNotAvailable: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_not_available") }
  /// The author turned comments off.
  internal static var screenFeedCommentsOff: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_off") }
  /// You turned comments off. Only you can see these comments now.
  internal static var screenFeedCommentsOffAuthor: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_off_author") }
  /// Comments
  internal static var screenFeedCommentsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_title") }
  /// Couldn't change the comments
  internal static var screenFeedCommentsToggleFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_toggle_failed") }
  /// Turn off comments
  internal static var screenFeedCommentsTurnOff: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_turn_off") }
  /// Turn on comments
  internal static var screenFeedCommentsTurnOn: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_turn_on") }
  /// Comments turned off
  internal static var screenFeedCommentsTurnedOff: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_turned_off") }
  /// Comments turned on
  internal static var screenFeedCommentsTurnedOn: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_comments_turned_on") }
  /// A draft stays on this device only.
  internal static var screenFeedComposerCancelMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_cancel_message") }
  /// Keep this post?
  internal static var screenFeedComposerCancelTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_cancel_title") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedComposerCharactersLeft(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_characters_left", p1)
  }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedComposerCharactersOver(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_characters_over", p1)
  }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedComposerDailyCapNotice(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_daily_cap_notice", p1)
  }
  /// Discard
  internal static var screenFeedComposerDiscard: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_discard") }
  /// Your account is restricted. Write to support@spiral.md if you think this is a mistake.
  internal static var screenFeedComposerErrorAccountRestrictedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_account_restricted_message") }
  /// You posted the same text in the last hour.
  internal static var screenFeedComposerErrorDuplicateMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_duplicate_message") }
  /// You've already posted this
  internal static var screenFeedComposerErrorDuplicateTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_duplicate_title") }
  /// Check your connection and try again. Trying again won't post it twice.
  internal static var screenFeedComposerErrorGenericMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_generic_message") }
  /// Couldn't post
  internal static var screenFeedComposerErrorGenericTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_generic_title") }
  /// An earlier version of this post was already published. Check your posts before you post it again.
  internal static var screenFeedComposerErrorKeyReusedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_key_reused_message") }
  /// Already posted
  internal static var screenFeedComposerErrorKeyReusedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_key_reused_title") }
  /// A link in your post leads to a site that is blocked on Spiral. Remove it to post.
  internal static var screenFeedComposerErrorLinkRefusedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_link_refused_message") }
  /// This link can't be posted
  internal static var screenFeedComposerErrorLinkRefusedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_link_refused_title") }
  /// A post needs some text and at most 5,000 characters.
  internal static var screenFeedComposerErrorNotAcceptedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_not_accepted_message") }
  /// Take a short break and try again later.
  internal static var screenFeedComposerErrorRateLimitedLater: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_rate_limited_later") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedComposerErrorRateLimitedMinutes(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_rate_limited_minutes", p1)
  }
  /// You're posting too often
  internal static var screenFeedComposerErrorRateLimitedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_rate_limited_title") }
  /// You can still read the feed. Try again later.
  internal static var screenFeedComposerErrorReadOnlyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_read_only_message") }
  /// Posting is paused
  internal static var screenFeedComposerErrorReadOnlyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_read_only_title") }
  /// Something went wrong on Spiral's side. Try again; trying again won't post it twice.
  internal static var screenFeedComposerErrorServerMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_server_message") }
  /// Posting is suspended for your account. You can still read the feed.
  internal static var screenFeedComposerErrorSuspendedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_suspended_message") }
  /// You can't post right now
  internal static var screenFeedComposerErrorSuspendedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_suspended_title") }
  /// The feed couldn't check your post just now. Try again in a moment.
  internal static var screenFeedComposerErrorTryShortlyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_try_shortly_message") }
  /// The feed is off right now. Try again later.
  internal static var screenFeedComposerErrorUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_unavailable_message") }
  /// The feed can't take this kind of post yet.
  internal static var screenFeedComposerErrorUnsupportedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_error_unsupported_message") }
  /// Keep editing
  internal static var screenFeedComposerKeepEditing: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_keep_editing") }
  /// What do you want to share?
  internal static var screenFeedComposerPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_placeholder") }
  /// Post
  internal static var screenFeedComposerPost: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_post") }
  /// Posted
  internal static var screenFeedComposerPosted: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_posted") }
  /// Posting
  internal static var screenFeedComposerPosting: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_posting") }
  /// Everyone on Spiral can see your post.
  internal static var screenFeedComposerPublicNote: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_public_note") }
  /// Try again in a little while. Your text is kept.
  internal static var screenFeedComposerRulesPausedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_rules_paused_message") }
  /// Save draft
  internal static var screenFeedComposerSaveDraft: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_save_draft") }
  /// Posting is suspended for your account until %1$@.
  internal static func screenFeedComposerSuspendedNotice(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_suspended_notice", String(describing: p1))
  }
  /// New post
  internal static var screenFeedComposerTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_title") }
  /// The feed rules have changed. Update Spiral to read the new rules, then post. Your text is kept.
  internal static var screenFeedComposerUpdateRequiredMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_update_required_message") }
  /// Update Spiral to post
  internal static var screenFeedComposerUpdateRequiredTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_composer_update_required_title") }
  /// Posts from people on Spiral appear here, newest first.
  internal static var screenFeedEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_empty_message") }
  /// Be the first today
  internal static var screenFeedEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_empty_title") }
  /// Decisions about your posts and reports
  internal static var screenFeedFromSpiralSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_from_spiral_subtitle") }
  /// From Spiral
  internal static var screenFeedFromSpiralTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_from_spiral_title") }
  /// Hidden from your feed
  internal static var screenFeedHidden: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_hidden") }
  /// You hid this post. It's left out of your feed.
  internal static var screenFeedHiddenNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_hidden_notice") }
  /// Hide post
  internal static var screenFeedHideAction: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_hide_action") }
  /// Couldn't hide the post
  internal static var screenFeedHideFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_hide_failed") }
  /// Couldn't open the image
  internal static var screenFeedImageLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_image_load_failed") }
  /// Couldn't like the post
  internal static var screenFeedLikeFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_like_failed") }
  /// You're liking too fast. Try again in a minute.
  internal static var screenFeedLikeRateLimited: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_like_rate_limited") }
  /// People you can't see in the feed aren't listed.
  internal static var screenFeedLikersEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_likers_empty_message") }
  /// No likes to show
  internal static var screenFeedLikersEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_likers_empty_title") }
  /// Couldn't load who liked this
  internal static var screenFeedLikersLoadFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_likers_load_failed_title") }
  /// Likes
  internal static var screenFeedLikersTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_likers_title") }
  /// Check your connection and try again.
  internal static var screenFeedLoadFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_load_failed_message") }
  /// Couldn't load the feed
  internal static var screenFeedLoadFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_load_failed_title") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedNewPosts(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_new_posts", p1)
  }
  /// 99+ new posts
  internal static var screenFeedNewPostsMany: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_new_posts_many") }
  /// If you disagree, write to %1$@. You can also go to court.
  internal static func screenFeedNoticeAppeal(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_appeal", String(describing: p1))
  }
  /// Automated means were used.
  internal static var screenFeedNoticeAutomated: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_automated") }
  /// Automated means detected this.
  internal static var screenFeedNoticeAutomatedDetected: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_automated_detected") }
  /// A moderator decided this, without automated means.
  internal static var screenFeedNoticeByModerator: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_by_moderator") }
  /// A moderator will decide by %1$@.
  internal static func screenFeedNoticeDeadline(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_deadline", String(describing: p1))
  }
  /// It was decided automatically.
  internal static var screenFeedNoticeDecidedAutomatically: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_decided_automatically") }
  /// Your comment is hidden while a moderator reviews it
  internal static var screenFeedNoticeHeldCommentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_held_comment_title") }
  /// Your post is hidden while a moderator reviews it
  internal static var screenFeedNoticeHeldPostTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_held_post_title") }
  /// Legal ground: %1$@
  internal static func screenFeedNoticeLegalGround(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_legal_ground", String(describing: p1))
  }
  /// Your feed limits were lowered
  internal static var screenFeedNoticeLimitedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_limited_title") }
  /// Moderator's comment
  internal static var screenFeedNoticeModeratorComment: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_moderator_comment") }
  /// A moderator decided this.
  internal static var screenFeedNoticeModeratorDecided: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_moderator_decided") }
  /// A moderator acted on it.
  internal static var screenFeedNoticeOutcomeActionTaken: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_outcome_action_taken") }
  /// A moderator found that it doesn't break the rules.
  internal static var screenFeedNoticeOutcomeNoAction: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_outcome_no_action") }
  /// It was deleted before a moderator decided.
  internal static var screenFeedNoticeOutcomeTargetDeleted: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_outcome_target_deleted") }
  /// A moderator removed your comment
  internal static var screenFeedNoticeRemovedCommentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_removed_comment_title") }
  /// A moderator removed your post
  internal static var screenFeedNoticeRemovedPostTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_removed_post_title") }
  /// A moderator decided on your report
  internal static var screenFeedNoticeReportDecidedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_report_decided_title") }
  /// We received your report
  internal static var screenFeedNoticeReportReceivedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_report_received_title") }
  /// You reported a profile.
  internal static var screenFeedNoticeReportedAuthor: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_reported_author") }
  /// You reported a comment.
  internal static var screenFeedNoticeReportedComment: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_reported_comment") }
  /// You reported a post.
  internal static var screenFeedNoticeReportedPost: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_reported_post") }
  /// Your comment is back
  internal static var screenFeedNoticeRestoredCommentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_restored_comment_title") }
  /// Your post is back
  internal static var screenFeedNoticeRestoredPostTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_restored_post_title") }
  /// Rule: %1$@
  internal static func screenFeedNoticeRule(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_rule", String(describing: p1))
  }
  /// Your comment was marked as sensitive
  internal static var screenFeedNoticeSensitiveCommentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_sensitive_comment_title") }
  /// Your post was marked as sensitive
  internal static var screenFeedNoticeSensitivePostTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_sensitive_post_title") }
  /// You can't post or comment for now
  internal static var screenFeedNoticeSuspendedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_suspended_title") }
  /// You now have new-account limits: at most 30 posts and 200 comments a day.
  internal static var screenFeedNoticeTierNew: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_tier_new") }
  /// You now have standard limits: at most 200 posts and 2,000 comments a day.
  internal static var screenFeedNoticeTierStandard: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_tier_standard") }
  /// Our automatic filter flagged it.
  internal static var screenFeedNoticeTriggerFilter: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_trigger_filter") }
  /// A moderator reviewed it.
  internal static var screenFeedNoticeTriggerModerator: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_trigger_moderator") }
  /// Someone reported it.
  internal static var screenFeedNoticeTriggerReport: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_trigger_report") }
  /// Several people reported it.
  internal static var screenFeedNoticeTriggerReports: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_trigger_reports") }
  /// A report stayed open for 24 hours, so it is hidden until a moderator decides.
  internal static var screenFeedNoticeTriggerSla: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_trigger_sla") }
  /// Update Spiral to see this notice
  internal static var screenFeedNoticeUnsupported: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_unsupported") }
  /// You can post and comment again
  internal static var screenFeedNoticeUnsuspendedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_unsuspended_title") }
  /// Until %1$@
  internal static func screenFeedNoticeUntil(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_until", String(describing: p1))
  }
  /// View post
  internal static var screenFeedNoticeViewPost: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_view_post") }
  /// Why?
  internal static var screenFeedNoticeWhy: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notice_why") }
  /// Decisions about your posts and your reports appear here.
  internal static var screenFeedNoticesEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notices_empty_message") }
  /// No notices
  internal static var screenFeedNoticesEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notices_empty_title") }
  /// Couldn't load your notices
  internal static var screenFeedNoticesLoadFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notices_load_failed_title") }
  /// All notices
  internal static var screenFeedNoticesOpen: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notices_open") }
  /// Couldn't refresh your notices
  internal static var screenFeedNoticesRefreshFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notices_refresh_failed") }
  /// Comments on my posts
  internal static var screenFeedNotificationSettingsComments: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_comments") }
  /// From everyone
  internal static var screenFeedNotificationSettingsEveryone: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_everyone") }
  /// Notices about your posts and your reports always arrive.
  internal static var screenFeedNotificationSettingsFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_footer") }
  /// Likes on my posts
  internal static var screenFeedNotificationSettingsLikes: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_likes") }
  /// Couldn't load the feed's settings
  internal static var screenFeedNotificationSettingsLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_load_failed") }
  /// Off
  internal static var screenFeedNotificationSettingsOff: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_off") }
  /// Replies to my comments
  internal static var screenFeedNotificationSettingsReplies: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_replies") }
  /// Couldn't change it. Try again.
  internal static var screenFeedNotificationSettingsSaveFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_save_failed") }
  /// Feed
  internal static var screenFeedNotificationSettingsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_title") }
  /// Update Spiral to change this
  internal static var screenFeedNotificationSettingsUpdateRequired: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_notification_settings_update_required") }
  /// Official
  internal static var screenFeedOfficialLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_official_label") }
  /// Couldn't reach the feed. These are the posts you saw last.
  internal static var screenFeedOfflineBanner: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_offline_banner") }
  /// Your posts
  internal static var screenFeedOwnPosts: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_own_posts") }
  /// Pinned
  internal static var screenFeedPinnedLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_pinned_label") }
  /// Delete post
  internal static var screenFeedPostDelete: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete") }
  /// Couldn't delete the post
  internal static var screenFeedPostDeleteFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_failed") }
  /// Your account is restricted, so your post wasn't deleted. Write to support@spiral.md if you think this is a mistake.
  internal static var screenFeedPostDeleteFailedAccountRestrictedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_failed_account_restricted_message") }
  /// Your post wasn't deleted. Check your connection and try again.
  internal static var screenFeedPostDeleteFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_failed_message") }
  /// Something went wrong on Spiral's side, and your post wasn't deleted. Try again.
  internal static var screenFeedPostDeleteFailedServerMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_failed_server_message") }
  /// Your post wasn't deleted. Try again in a moment.
  internal static var screenFeedPostDeleteFailedTryShortlyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_failed_try_shortly_message") }
  /// The feed is off right now, so your post wasn't deleted. Try again later.
  internal static var screenFeedPostDeleteFailedUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_failed_unavailable_message") }
  /// It leaves the feed with its comments and likes. This can't be undone.
  internal static var screenFeedPostDeleteMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_message") }
  /// Delete this post?
  internal static var screenFeedPostDeleteTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_delete_title") }
  /// Post deleted
  internal static var screenFeedPostDeleted: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_deleted") }
  /// Deleting
  internal static var screenFeedPostDeleting: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_deleting") }
  /// Under review · only you can see it
  internal static var screenFeedPostHeldLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_held_label") }
  /// Under review, usually within 24 h. Only you can see this post for now.
  internal static var screenFeedPostHeldNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_held_notice") }
  /// Couldn't load the post
  internal static var screenFeedPostLoadFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_load_failed_title") }
  /// It may have been deleted, or you can't see it.
  internal static var screenFeedPostNotAvailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_not_available_message") }
  /// This post isn't available
  internal static var screenFeedPostNotAvailableTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_not_available_title") }
  /// Removed by a moderator · only you can see it
  internal static var screenFeedPostRemovedLabel: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_removed_label") }
  /// A moderator removed this post. Only you can see it.
  internal static var screenFeedPostRemovedNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_removed_notice") }
  /// Couldn't post
  internal static var screenFeedPostSendFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_send_failed") }
  /// Marked as sensitive. Others see this post behind “Show”.
  internal static var screenFeedPostSensitiveNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_sensitive_notice") }
  /// Couldn't load the reasons.
  internal static var screenFeedPostStatementLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_statement_load_failed") }
  /// Post
  internal static var screenFeedPostTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_title") }
  /// Update Spiral to see this post
  internal static var screenFeedPostUnsupported: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_post_unsupported") }
  /// Read more
  internal static var screenFeedReadMore: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_read_more") }
  /// Couldn't refresh the feed
  internal static var screenFeedRefreshFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_refresh_failed") }
  /// Report profile
  internal static var screenFeedReportAuthorTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_author_title") }
  /// Report comment
  internal static var screenFeedReportCommentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_comment_title") }
  /// Optional. What should the moderator know? The author never sees this, or who reported.
  internal static var screenFeedReportDetailFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_detail_footer") }
  /// Details for the moderator
  internal static var screenFeedReportDetailPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_detail_placeholder") }
  /// Your report is still open. A moderator will decide by %1$@.
  internal static func screenFeedReportExistingMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_report_existing_message", String(describing: p1))
  }
  /// You already reported this
  internal static var screenFeedReportExistingTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_existing_title") }
  /// Couldn't send the report
  internal static var screenFeedReportFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_failed_title") }
  /// It may have been deleted, or you can't see it any more.
  internal static var screenFeedReportNotAvailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_not_available_message") }
  /// This isn't available any more
  internal static var screenFeedReportNotAvailableTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_not_available_title") }
  /// Other rules
  internal static var screenFeedReportOtherHeader: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_other_header") }
  /// Report
  internal static var screenFeedReportPostAction: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_post_action") }
  /// Report post
  internal static var screenFeedReportPostTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_post_title") }
  /// You've sent 10 reports today. You can send more tomorrow.
  internal static var screenFeedReportRateLimitedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_rate_limited_message") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedReportRateLimitedMessageHours(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_report_rate_limited_message_hours", p1)
  }
  /// Too many reports today
  internal static var screenFeedReportRateLimitedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_rate_limited_title") }
  /// Child safety
  internal static var screenFeedReportReasonChildSafety: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_child_safety") }
  /// Sexualises, exploits or endangers a child
  internal static var screenFeedReportReasonChildSafetyDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_child_safety_description") }
  /// Harassment or bullying
  internal static var screenFeedReportReasonHarassment: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_harassment") }
  /// Hate
  internal static var screenFeedReportReasonHate: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_hate") }
  /// Illegal content
  internal static var screenFeedReportReasonIllegal: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_illegal") }
  /// Pretends to be someone else
  internal static var screenFeedReportReasonImpersonation: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_impersonation") }
  /// Malware or phishing
  internal static var screenFeedReportReasonMalware: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_malware") }
  /// Something else
  internal static var screenFeedReportReasonOther: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_other") }
  /// Private information
  internal static var screenFeedReportReasonPrivateInformation: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_private_information") }
  /// Someone's address, phone number or other private details
  internal static var screenFeedReportReasonPrivateInformationDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_private_information_description") }
  /// Selling drugs, weapons or other regulated goods
  internal static var screenFeedReportReasonRegulatedGoods: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_regulated_goods") }
  /// Sexual content
  internal static var screenFeedReportReasonSexualContent: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_sexual_content") }
  /// Spam or scam
  internal static var screenFeedReportReasonSpam: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_spam") }
  /// A threat to someone's life
  internal static var screenFeedReportReasonThreatToLife: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_threat_to_life") }
  /// Threatens violence, or talks of self-harm
  internal static var screenFeedReportReasonThreatToLifeDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_threat_to_life_description") }
  /// Violence or graphic content
  internal static var screenFeedReportReasonViolence: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_reason_violence") }
  /// Send
  internal static var screenFeedReportSend: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_send") }
  /// Sending the report
  internal static var screenFeedReportSending: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_sending") }
  /// A moderator will decide by %1$@. You'll find their decision in your notices.
  internal static func screenFeedReportSentMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_report_sent_message", String(describing: p1))
  }
  /// Report sent
  internal static var screenFeedReportSentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_sent_title") }
  /// A report under one of these hides it from everyone at once, until a moderator decides.
  internal static var screenFeedReportSevereFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_severe_footer") }
  /// Most serious
  internal static var screenFeedReportSevereHeader: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_severe_header") }
  /// Posting, commenting and reporting are suspended for your account. You can still read the feed.
  internal static var screenFeedReportSuspendedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_suspended_message") }
  /// You can't report right now
  internal static var screenFeedReportSuspendedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_report_suspended_title") }
  /// Couldn't save your answer. Try again.
  internal static var screenFeedRulesAcceptFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_accept_failed") }
  /// Agree and post
  internal static var screenFeedRulesAgree: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_agree") }
  /// Agree and comment
  internal static var screenFeedRulesAgreeComment: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_agree_comment") }
  /// Everyone on Spiral can read the feed. Before your first post or comment, please read its rules.
  internal static var screenFeedRulesIntro: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_intro") }
  /// Be kind: no hate, harassment or threats.
  internal static var screenFeedRulesKind: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_kind") }
  /// Nothing illegal — no drugs or weapons for sale, and no positions of troops or places of strikes.
  internal static var screenFeedRulesLaw: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_law") }
  /// Your posts and comments are public to every Spiral account. Some are held for review before they appear, and a moderator acts on reports, usually within 24 hours. Breaking these rules can get your post removed or your posting suspended. The full rules are in the Terms of Use, section 6. Questions and appeals: support@spiral.md
  internal static var screenFeedRulesModeration: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_moderation") }
  /// No sexual content, and never anything that sexualises or endangers a child.
  internal static var screenFeedRulesNoHarm: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_no_harm") }
  /// No spam, scams or links to harmful sites.
  internal static var screenFeedRulesNoScams: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_no_scams") }
  /// Post only what you have the right to share.
  internal static var screenFeedRulesOwnContent: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_own_content") }
  /// Don't share other people's private information.
  internal static var screenFeedRulesPrivacy: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_privacy") }
  /// Feed rules
  internal static var screenFeedRulesTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_rules_title") }
  /// This post was marked as possibly upsetting.
  internal static var screenFeedSensitiveMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_sensitive_message") }
  /// Show
  internal static var screenFeedSensitiveShow: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_sensitive_show") }
  /// Sensitive content
  internal static var screenFeedSensitiveTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_sensitive_title") }
  /// Share
  internal static var screenFeedShareAction: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_share_action") }
  /// Posts can be shared into Spiral chats only, not Telegram, WhatsApp or Instagram chats.
  internal static var screenFeedShareBridgedRoom: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_share_bridged_room") }
  /// Couldn't share the post.
  internal static var screenFeedShareFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_share_failed") }
  /// Share post
  internal static var screenFeedShareTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_share_title") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenFeedShared(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_shared", p1)
  }
  /// Plural format key: "%#@SENT@, %#@FAILED@"
  internal static func screenFeedSharedPartly(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_feed_shared_partly", p1, p2)
  }
  /// Slow down a little. Try again in a moment.
  internal static var screenFeedSlowDown: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_slow_down") }
  /// No connection
  internal static var screenFeedSyncNoConnection: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_sync_no_connection") }
  /// Updating…
  internal static var screenFeedSyncUpdating: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_sync_updating") }
  /// The feed is turned off for now. Your chats work as usual.
  internal static var screenFeedUnavailableMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_unavailable_message") }
  /// Feed is unavailable
  internal static var screenFeedUnavailableTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_unavailable_title") }
  /// Show in my feed
  internal static var screenFeedUnhideAction: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_unhide_action") }
  /// Couldn't show the post in your feed
  internal static var screenFeedUnhideFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_unhide_failed") }
  /// Couldn't remove your like
  internal static var screenFeedUnlikeFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_feed_unlike_failed") }
  /// Agents
  internal static var screenHomeTabAgents: String { return UntranslatedL10n.tr("Untranslated", "screen_home_tab_agents") }
  /// Calls
  internal static var screenHomeTabCalls: String { return UntranslatedL10n.tr("Untranslated", "screen_home_tab_calls") }
  /// Feed
  internal static var screenHomeTabFeed: String { return UntranslatedL10n.tr("Untranslated", "screen_home_tab_feed") }
  /// No device or recovery key?
  internal static var screenIdentityConfirmationCannotConfirmSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_cannot_confirm_spiral") }
  /// This device will be signed out of Spiral. You'll need to sign in again to use your account here.
  internal static var screenIdentityConfirmationSignOutContentSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_sign_out_content_spiral") }
  /// Sign out
  internal static var screenIdentityConfirmationSignOutSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_sign_out_spiral") }
  /// Sign out
  internal static var screenIdentityConfirmationSignOutSubmitSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_sign_out_submit_spiral") }
  /// Sign out?
  internal static var screenIdentityConfirmationSignOutTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_sign_out_title_spiral") }
  /// Once you do, this device can open your messages and send new ones securely.
  internal static var screenIdentityConfirmationSubtitleNoMethodsSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_subtitle_no_methods_spiral") }
  /// Choose one of the ways below. Then this device can open your messages and send new ones securely.
  internal static var screenIdentityConfirmationSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_subtitle_spiral") }
  /// Confirm it's you
  internal static var screenIdentityConfirmationTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_title_spiral") }
  /// Confirm on another device
  internal static var screenIdentityConfirmationUseAnotherDeviceSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_use_another_device_spiral") }
  /// Enter recovery key
  internal static var screenIdentityConfirmationUseRecoveryKeySpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_identity_confirmation_use_recovery_key_spiral") }
  /// An agent fills in posts like this — it takes a minute
  internal static var screenInteractiveCatalogAgentFillsHint: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_agent_fills_hint") }
  /// The agent will make “%1$@”
  internal static func screenInteractiveCatalogAgentMakes(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_agent_makes", String(describing: p1))
  }
  /// Your agent is still being set up. Try again in a moment.
  internal static var screenInteractiveCatalogAgentSettingUp: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_agent_setting_up") }
  /// Setting up your agent…
  internal static var screenInteractiveCatalogAgentSettingUpAction: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_agent_setting_up_action") }
  /// Couldn't check your agent. Try again.
  internal static var screenInteractiveCatalogAgentUnknown: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_agent_unknown") }
  /// All %1$d
  internal static func screenInteractiveCatalogAllCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_all_count", p1)
  }
  /// All
  internal static var screenInteractiveCatalogAllSections: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_all_sections") }
  /// Change with the agent
  internal static var screenInteractiveCatalogChangeWithAgent: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_change_with_agent") }
  /// Create an agent
  internal static var screenInteractiveCatalogCreateAgent: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_create_agent") }
  /// Every post you make with the agent, or change, is kept here.
  internal static var screenInteractiveCatalogEmptyHint: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_empty_hint") }
  /// Nothing of yours yet
  internal static var screenInteractiveCatalogEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_empty_title") }
  /// Check your connection and try again.
  internal static var screenInteractiveCatalogErrorHint: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_error_hint") }
  /// Couldn't load the catalogue
  internal static var screenInteractiveCatalogErrorTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_error_title") }
  /// Games and tools the whole chat plays — each on their own, and everyone sees the result.
  internal static var screenInteractiveCatalogExplanation: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_explanation") }
  /// Your agent fills it in with you
  internal static var screenInteractiveCatalogFactAgentFills: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_agent_fills") }
  /// Changes live for everyone
  internal static var screenInteractiveCatalogFactLive: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_live") }
  /// Made of the people in the chat
  internal static var screenInteractiveCatalogFactNames: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_names") }
  /// For the whole chat
  internal static var screenInteractiveCatalogFactPlayersGroup: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_players_group") }
  /// Everyone plays on their own
  internal static var screenInteractiveCatalogFactPlayersSolo: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_players_solo") }
  /// For two, in any chat
  internal static var screenInteractiveCatalogFactPlayersTwo: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_players_two") }
  /// One result, the same for everyone
  internal static var screenInteractiveCatalogFactSameForAll: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_same_for_all") }
  /// The score stays in the chat
  internal static var screenInteractiveCatalogFactScore: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_score") }
  /// Shown once everyone has chosen
  internal static var screenInteractiveCatalogFactSealed: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_sealed") }
  /// A move shows once both have chosen
  internal static var screenInteractiveCatalogFactSealedTwo: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_sealed_two") }
  /// Nobody can peek
  internal static var screenInteractiveCatalogFactSecret: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_secret") }
  /// Everyone sees who chose what
  internal static var screenInteractiveCatalogFactShown: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_shown") }
  /// Everyone adds their own
  internal static var screenInteractiveCatalogFactTogether: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_together") }
  /// Players take turns
  internal static var screenInteractiveCatalogFactTurns: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fact_turns") }
  /// Fill it in with the agent
  internal static var screenInteractiveCatalogFillIn: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_fill_in") }
  /// See the catalogue
  internal static var screenInteractiveCatalogIntroAction: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_action") }
  /// Describe it, and the agent makes a post in a minute
  internal static var screenInteractiveCatalogIntroAgentDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_agent_detail") }
  /// Your own, with the agent
  internal static var screenInteractiveCatalogIntroAgentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_agent_title") }
  /// Games and tools the whole chat plays.
  internal static var screenInteractiveCatalogIntroLine: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_line") }
  /// Nobody peeks until everyone has chosen
  internal static var screenInteractiveCatalogIntroSealedDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_sealed_detail") }
  /// Moves in an envelope
  internal static var screenInteractiveCatalogIntroSealedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_sealed_title") }
  /// Interactive posts
  internal static var screenInteractiveCatalogIntroTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_title") }
  /// Two of you or the whole room
  internal static var screenInteractiveCatalogIntroTogetherDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_together_detail") }
  /// Together, in any chat
  internal static var screenInteractiveCatalogIntroTogetherTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_intro_together_title") }
  /// Yours
  internal static var screenInteractiveCatalogMine: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_mine") }
  /// Couldn't load your posts
  internal static var screenInteractiveCatalogMineError: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_mine_error") }
  /// Open one to change it, or to publish it in “%1$@”.
  internal static func screenInteractiveCatalogMineFooter(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_mine_footer", String(describing: p1))
  }
  /// Describe a new one
  internal static var screenInteractiveCatalogNew: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_new") }
  /// New
  internal static var screenInteractiveCatalogNewBadge: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_new_badge") }
  /// Try another word.
  internal static var screenInteractiveCatalogNoResultsHint: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_no_results_hint") }
  /// Nothing like that yet
  internal static var screenInteractiveCatalogNoResultsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_no_results_title") }
  /// %1$d of %2$d
  internal static func screenInteractiveCatalogPagePosition(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_page_position", p1, p2)
  }
  /// The agent will ask: %1$@
  internal static func screenInteractiveCatalogPreviewAsks(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_preview_asks", String(describing: p1))
  }
  /// Try it — nothing is sent
  internal static var screenInteractiveCatalogPreviewTry: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_preview_try") }
  /// “%1$@”
  internal static func screenInteractiveCatalogRoomNameQuoted(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_room_name_quoted", String(describing: p1))
  }
  /// Game, poll, timer…
  internal static var screenInteractiveCatalogSearchPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_search_placeholder") }
  /// Interactives
  internal static var screenInteractiveCatalogTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_title") }
  /// Try it
  internal static var screenInteractiveCatalogTry: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_try") }
  /// Update
  internal static var screenInteractiveCatalogUpdateAction: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_catalog_update_action") }
  /// Someone moved first, so your move didn't count.
  internal static var screenInteractivePostMoveNotCounted: String { return UntranslatedL10n.tr("Untranslated", "screen_interactive_post_move_not_counted") }
  /// All invitations used
  internal static var screenInvitePeopleAllUsed: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_all_used") }
  /// One link for %1$d people, and it doesn't renew. Tap a person to open their profile.
  internal static func screenInvitePeopleChainFooter(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_people_chain_footer", p1)
  }
  /// Everyone you invited
  internal static var screenInvitePeopleEveryone: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_everyone") }
  /// All %1$d invitations have been used. Every person has one link with a fixed number of seats.
  internal static func screenInvitePeopleExhausted(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_people_exhausted", p1)
  }
  /// Invited %1$d of %2$d
  internal static func screenInvitePeopleInvitedCount(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_people_invited_count", p1, p2)
  }
  /// Plural format key: "%#@COUNT@"
  internal static func screenInvitePeopleInvitedTotal(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_people_invited_total", p1)
  }
  /// Invited you to Spiral
  internal static var screenInvitePeopleInvitedYou: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_invited_you") }
  /// Nobody invited yet
  internal static var screenInvitePeopleNobodyYet: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_nobody_yet") }
  /// Invite
  internal static var screenInvitePeopleSeatInvite: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_seat_invite") }
  /// Taken
  internal static var screenInvitePeopleSeatTaken: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_seat_taken") }
  /// %1$d of %2$d invitations left
  internal static func screenInvitePeopleSeatsLeft(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_people_seats_left", p1, p2)
  }
  /// Join me on Spiral — %1$@
  internal static func screenInvitePeopleShareMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_people_share_message", String(describing: p1))
  }
  /// Join me on Spiral — %1$@
  /// On iPhone: %2$@
  internal static func screenInvitePeopleShareMessageWithClip(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_people_share_message_with_clip", String(describing: p1), String(describing: p2))
  }
  /// Invite to Spiral
  internal static var screenInvitePeopleTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_title") }
  /// One link for any number of people. Tap a person to open their profile.
  internal static var screenInvitePeopleUnlimitedFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_unlimited_footer") }
  /// You
  internal static var screenInvitePeopleYou: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_people_you") }
  /// Later
  internal static var screenInviteWelcomeLater: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_later") }
  /// Message %1$@
  internal static func screenInviteWelcomeMessageAction(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_message_action", String(describing: p1))
  }
  /// Its invitation is waiting in Chats
  internal static var screenInviteWelcomeStepAssistantSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_step_assistant_subtitle") }
  /// Meet your assistant
  internal static var screenInviteWelcomeStepAssistantTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_step_assistant_title") }
  /// Games and tools right in the chat
  internal static var screenInviteWelcomeStepPlaySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_step_play_subtitle") }
  /// Play something together
  internal static var screenInviteWelcomeStepPlayTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_step_play_title") }
  /// %1$@ is waiting
  internal static func screenInviteWelcomeStepSayHelloSubtitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_step_say_hello_subtitle", String(describing: p1))
  }
  /// Say hello to %1$@
  internal static func screenInviteWelcomeStepSayHelloTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_step_say_hello_title", String(describing: p1))
  }
  /// You're on Spiral together with %1$@
  internal static func screenInviteWelcomeTogetherTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_invite_welcome_together_title", String(describing: p1))
  }
  /// If this is your own assistant, its chat can’t be restored after you decline.
  internal static var screenInvitesAssistantDeclineWarningSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_invites_assistant_decline_warning_spiral") }
  /// All languages
  internal static var screenLanguagePickerAllSection: String { return UntranslatedL10n.tr("Untranslated", "screen_language_picker_all_section") }
  /// No languages match your search.
  internal static var screenLanguagePickerEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_language_picker_empty") }
  /// Suggested
  internal static var screenLanguagePickerSuggestedSection: String { return UntranslatedL10n.tr("Untranslated", "screen_language_picker_suggested_section") }
  /// Language
  internal static var screenLanguagePickerTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_language_picker_title") }
  /// Every component's source (SOURCES.md)
  internal static var screenLegalInformationAllSourcesSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_legal_information_all_sources_spiral") }
  /// Based on Element X, by Element. The app, and the Matrix server it talks to (Synapse), are free software under the GNU Affero General Public License.
  internal static var screenLegalInformationBasedOnElementSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_legal_information_based_on_element_spiral") }
  /// Server source code (Synapse)
  internal static var screenLegalInformationServerSourceCodeSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_legal_information_server_source_code_spiral") }
  /// Source code
  internal static var screenLegalInformationSourceCodeSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_legal_information_source_code_spiral") }
  /// Request the source
  internal static var screenLegalInformationSourceRequestSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_legal_information_source_request_spiral") }
  /// Open
  internal static var screenMediaViewerOpen: String { return UntranslatedL10n.tr("Untranslated", "screen_media_viewer_open") }
  /// %1$d of %2$d
  internal static func screenMediaViewerPosition(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_media_viewer_position", p1, p2)
  }
  /// Ready
  internal static var screenNativeCallAgentBlockIdle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_block_idle") }
  /// Not delivered
  internal static var screenNativeCallAgentBlockNotDelivered: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_block_not_delivered") }
  /// Recording
  internal static var screenNativeCallAgentBlockRecording: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_block_recording") }
  /// %1$@ into %2$@
  internal static func screenNativeCallAgentCenterBoothMembers(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_booth_members", String(describing: p1), String(describing: p2))
  }
  /// you into %1$@
  internal static func screenNativeCallAgentCenterBoothYou(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_booth_you", String(describing: p1))
  }
  /// The assistant has left this chat.
  internal static var screenNativeCallAgentCenterErrorAgentLeft: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_error_agent_left") }
  /// The agent is paused — turn off its pause to add it to a call.
  internal static var screenNativeCallAgentCenterErrorAgentPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_error_agent_paused") }
  /// Someone changed this first. Please try again.
  internal static var screenNativeCallAgentCenterErrorConflict: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_error_conflict") }
  /// Couldn't start the conversation. The assistant stays silent.
  internal static var screenNativeCallAgentCenterErrorConversationRefused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_error_conversation_refused") }
  /// That agent session has already ended.
  internal static var screenNativeCallAgentCenterErrorGone: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_error_gone") }
  /// Only the owner of this session can change it.
  internal static var screenNativeCallAgentCenterErrorNotOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_error_not_owner") }
  /// The agent platform is unreachable.
  internal static var screenNativeCallAgentCenterErrorUnavailable: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_error_unavailable") }
  /// Agent
  internal static var screenNativeCallAgentCenterForeignDetailTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_foreign_detail_title") }
  /// Leaving…
  internal static var screenNativeCallAgentCenterLeaving: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_leaving") }
  /// Agents in this call
  internal static var screenNativeCallAgentCenterOpen: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_open") }
  /// Recording…
  internal static var screenNativeCallAgentCenterRecordingLive: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_recording_live") }
  /// A summary will be posted
  internal static var screenNativeCallAgentCenterSummaryOn: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_summary_on") }
  /// Assistant is talking
  internal static var screenNativeCallAgentCenterTalking: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_talking") }
  /// Agent Center
  internal static var screenNativeCallAgentCenterTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_title") }
  /// Translating %1$@
  internal static func screenNativeCallAgentCenterTranslationOn(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_center_translation_on", String(describing: p1))
  }
  /// Listening
  internal static var screenNativeCallAgentPillListening: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_listening") }
  /// Original voice
  internal static var screenNativeCallAgentPillOriginalVoice: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_original_voice") }
  /// Recording not saved
  internal static var screenNativeCallAgentPillRecordingNotSaved: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_recording_not_saved") }
  /// Summary not sent
  internal static var screenNativeCallAgentPillSummaryNotSent: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_summary_not_sent") }
  /// Taking notes
  internal static var screenNativeCallAgentPillTakingNotes: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_taking_notes") }
  /// Translating
  internal static var screenNativeCallAgentPillTranslating: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_translating") }
  /// Translation paused
  internal static var screenNativeCallAgentPillTranslationPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_translation_paused") }
  /// Your assistant
  internal static var screenNativeCallAgentPillYourAssistant: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_agent_pill_your_assistant") }
  /// All languages
  internal static var screenNativeCallAssistantsAllLanguages: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_all_languages") }
  /// Allow AI
  internal static var screenNativeCallAssistantsAllowAi: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_allow_ai") }
  /// Cancel
  internal static var screenNativeCallAssistantsCancelJoin: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_cancel_join") }
  /// AI in a call starts only when everyone in this chat has allowed it. Each person decides for themselves in Settings, and you can change your own choice there too.
  internal static var screenNativeCallAssistantsConsentRoomExplainer: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_consent_room_explainer") }
  /// Copy assistant's ID
  internal static var screenNativeCallAssistantsCopyId: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_copy_id") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenNativeCallAssistantsCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_count", p1)
  }
  /// Delivered to your chat with your assistant
  internal static var screenNativeCallAssistantsDeliveredOwnerDm: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_delivered_owner_dm") }
  /// Delivered to this chat
  internal static var screenNativeCallAssistantsDeliveredRoom: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_delivered_room") }
  /// Couldn't be delivered
  internal static var screenNativeCallAssistantsDeliveryFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_delivery_failed") }
  /// Delivering…
  internal static var screenNativeCallAssistantsDeliveryPending: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_delivery_pending") }
  /// Changed elsewhere a moment ago. Try again.
  internal static var screenNativeCallAssistantsErrorChanged: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_error_changed") }
  /// Couldn't change it. Try again.
  internal static var screenNativeCallAssistantsErrorFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_error_failed") }
  /// Your assistant has left the call
  internal static var screenNativeCallAssistantsErrorLeft: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_error_left") }
  /// Talking isn't available in this call right now
  internal static var screenNativeCallAssistantsErrorTalkRefused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_error_talk_refused") }
  /// For those who picked %1$@
  internal static func screenNativeCallAssistantsForeignForLanguage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_for_language", String(describing: p1))
  }
  /// Listening
  internal static var screenNativeCallAssistantsForeignListening: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_listening") }
  /// Doesn't talk or translate
  internal static var screenNativeCallAssistantsForeignListeningDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_listening_detail") }
  /// Takes notes of this call
  internal static var screenNativeCallAssistantsForeignNotes: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_notes") }
  /// Notes are posted in the chat after the call
  internal static var screenNativeCallAssistantsForeignNotesDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_notes_detail") }
  /// Records the call
  internal static var screenNativeCallAssistantsForeignRecordsYou: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_records_you") }
  /// The recording appears in the chat after the call
  internal static var screenNativeCallAssistantsForeignRecordsYouDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_records_you_detail") }
  /// On standby · %1$@
  internal static func screenNativeCallAssistantsForeignStandby(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_standby", String(describing: p1))
  }
  /// takes notes
  internal static var screenNativeCallAssistantsForeignStatusAlsoNotes: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_status_also_notes") }
  /// records
  internal static var screenNativeCallAssistantsForeignStatusAlsoRecords: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_status_also_records") }
  /// Records the call, you too
  internal static var screenNativeCallAssistantsForeignStatusRecordsYou: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_status_records_you") }
  /// Translates you into %1$@
  internal static func screenNativeCallAssistantsForeignStatusTranslatesYou(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_status_translates_you", String(describing: p1))
  }
  /// Talks with its owner
  internal static var screenNativeCallAssistantsForeignTalks: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_talks") }
  /// Everyone hears it
  internal static var screenNativeCallAssistantsForeignTalksDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_talks_detail") }
  /// Translates into %1$@
  internal static func screenNativeCallAssistantsForeignTranslates(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_translates", String(describing: p1))
  }
  /// Translates you into %1$@
  internal static func screenNativeCallAssistantsForeignTranslatesYou(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_translates_you", String(describing: p1))
  }
  /// you listen
  internal static var screenNativeCallAssistantsForeignYouListen: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_foreign_you_listen") }
  /// Already translated: free
  internal static var screenNativeCallAssistantsFreeSection: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_free_section") }
  /// I speak
  internal static var screenNativeCallAssistantsISpeak: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_i_speak") }
  /// You speak it and hear the translation in it
  internal static var screenNativeCallAssistantsISpeakDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_i_speak_detail") }
  /// In the call
  internal static var screenNativeCallAssistantsInCall: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_in_call") }
  /// In the call: %1$d more
  internal static func screenNativeCallAssistantsInCallMore(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_in_call_more", p1)
  }
  /// Talk
  internal static var screenNativeCallAssistantsJobConversation: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_job_conversation") }
  /// Notes
  internal static var screenNativeCallAssistantsJobSummary: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_job_summary") }
  /// Talks with you
  internal static var screenNativeCallAssistantsJobTalks: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_job_talks") }
  /// Translation
  internal static var screenNativeCallAssistantsJobTranslation: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_job_translation") }
  /// Joining the call…
  internal static var screenNativeCallAssistantsJoining: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_joining") }
  /// Joins when someone answers
  internal static var screenNativeCallAssistantsJoinsWhenAnswered: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_joins_when_answered") }
  /// Learn more
  internal static var screenNativeCallAssistantsLearnMore: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_learn_more") }
  /// Leaving…
  internal static var screenNativeCallAssistantsLeaving: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_leaving") }
  /// Translation limit reached
  internal static var screenNativeCallAssistantsLimitTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_limit_title") }
  /// Free: another assistant already translates.
  internal static var screenNativeCallAssistantsListenFree: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_listen_free") }
  /// Free: %1$@'s assistant already translates.
  internal static func screenNativeCallAssistantsListenFreeBy(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_listen_free_by", String(describing: p1))
  }
  /// Listen in %1$@
  internal static func screenNativeCallAssistantsListenLanguage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_listen_language", String(describing: p1))
  }
  /// Listen in
  internal static var screenNativeCallAssistantsListenQuestionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_listen_question_title") }
  /// Assistant's profile
  internal static var screenNativeCallAssistantsMenuProfile: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_menu_profile") }
  /// My limit
  internal static var screenNativeCallAssistantsMyLimit: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_my_limit") }
  /// Person next to you
  internal static var screenNativeCallAssistantsNeighbour: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_neighbour") }
  /// Language of the person next to you
  internal static var screenNativeCallAssistantsNeighbourLanguage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_neighbour_language") }
  /// Your assistant translates %1$@. The others are already translated, free.
  internal static func screenNativeCallAssistantsNewTranslationOthers(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_new_translation_others", String(describing: p1))
  }
  /// You don't have an assistant
  internal static var screenNativeCallAssistantsNoneOfYourOwn: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_none_of_your_own") }
  /// Not in the call
  internal static var screenNativeCallAssistantsNotInCall: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_not_in_call") }
  /// Take notes
  internal static var screenNativeCallAssistantsNotesConfirmAction: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_notes_confirm_action") }
  /// Your assistant listens to the call and posts a summary in the chat afterwards. Others see that it's taking notes.
  internal static var screenNativeCallAssistantsNotesConfirmMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_notes_confirm_message") }
  /// Take notes of the call?
  internal static var screenNativeCallAssistantsNotesConfirmTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_notes_confirm_title") }
  /// Everyone here speaks this language: nothing to translate.
  internal static var screenNativeCallAssistantsNothingToTranslate: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_nothing_to_translate") }
  /// Nothing to translate. Pick another language in “Translate into”, or turn translation on when someone speaks another language.
  internal static var screenNativeCallAssistantsNothingToTranslateDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_nothing_to_translate_detail") }
  /// Everyone already speaks %1$@
  internal static func screenNativeCallAssistantsNothingToTranslateEveryone(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_nothing_to_translate_everyone", String(describing: p1))
  }
  /// %1$@ already speaks %2$@
  internal static func screenNativeCallAssistantsNothingToTranslateOne(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_nothing_to_translate_one", String(describing: p1), String(describing: p2))
  }
  /// Only the person who added an assistant can change it.
  internal static var screenNativeCallAssistantsOthersFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_others_footer") }
  /// Owner: %1$@
  internal static func screenNativeCallAssistantsOwner(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_owner", String(describing: p1))
  }
  /// %1$@'s assistant
  internal static func screenNativeCallAssistantsOwnerAssistant(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_owner_assistant", String(describing: p1))
  }
  /// Phone language
  internal static var screenNativeCallAssistantsPhoneLanguage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_phone_language") }
  /// Remembered for this chat
  internal static var screenNativeCallAssistantsPickFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_pick_footer") }
  /// After each phrase · both ways
  internal static var screenNativeCallAssistantsPocketDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_pocket_detail") }
  /// Ask an admin to add your assistant
  internal static var screenNativeCallAssistantsReasonAskToJoinDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_ask_to_join_detail") }
  /// Weekly limit reached
  internal static var screenNativeCallAssistantsReasonBudget: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_budget") }
  /// Your assistant can join again when the limit resets
  internal static var screenNativeCallAssistantsReasonBudgetDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_budget_detail") }
  /// You can't add members to this chat
  internal static var screenNativeCallAssistantsReasonCannotAddMembers: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_cannot_add_members") }
  /// Your assistant can't join calls
  internal static var screenNativeCallAssistantsReasonCannotJoinCalls: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_cannot_join_calls") }
  /// Turn on its voice in the assistant's settings
  internal static var screenNativeCallAssistantsReasonCannotJoinCallsDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_cannot_join_calls_detail") }
  /// The AI limit page says when it's back.
  internal static var screenNativeCallAssistantsReasonCategoryPausedDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_category_paused_detail") }
  /// Your assistant listens to the call through an AI model
  internal static var screenNativeCallAssistantsReasonConsentOwnerDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_consent_owner_detail") }
  /// Not everyone in this chat has allowed AI
  internal static var screenNativeCallAssistantsReasonConsentRoom: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_consent_room") }
  /// Assistants can join when everyone has
  internal static var screenNativeCallAssistantsReasonConsentRoomDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_consent_room_detail") }
  /// Your assistant couldn't join
  internal static var screenNativeCallAssistantsReasonFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_failed") }
  /// Check your connection and try again
  internal static var screenNativeCallAssistantsReasonFailedDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_failed_detail") }
  /// Update the app to add your assistant here
  internal static var screenNativeCallAssistantsReasonNeedsUpdate: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_needs_update") }
  /// Your assistant is paused
  internal static var screenNativeCallAssistantsReasonPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_paused") }
  /// While it's paused, it doesn't join calls
  internal static var screenNativeCallAssistantsReasonPausedDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_reason_paused_detail") }
  /// Record
  internal static var screenNativeCallAssistantsRecordConfirmAction: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_record_confirm_action") }
  /// Everyone sees REC in the header. The recording appears in the chat after the call.
  internal static var screenNativeCallAssistantsRecordConfirmMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_record_confirm_message") }
  /// %1$@ is no longer recording. Your recording will come to the chat as a separate file.
  internal static func screenNativeCallAssistantsRecordConfirmMessageAfterOther(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_record_confirm_message_after_other", String(describing: p1))
  }
  /// The previous recording stopped. Your recording will come to the chat as a separate file.
  internal static var screenNativeCallAssistantsRecordConfirmMessageAfterSomeone: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_record_confirm_message_after_someone") }
  /// Record the call?
  internal static var screenNativeCallAssistantsRecordConfirmTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_record_confirm_title") }
  /// Recording
  internal static var screenNativeCallAssistantsRecording: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording") }
  /// Continue
  internal static var screenNativeCallAssistantsRecordingContinue: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording_continue") }
  /// %1$@ is already recording this call
  internal static func screenNativeCallAssistantsRecordingCovered(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording_covered", String(describing: p1))
  }
  /// Recording
  internal static var screenNativeCallAssistantsRecordingCoveredButton: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording_covered_button") }
  /// The file will come to this chat. When the recording stops, “Continue” will appear here.
  internal static var screenNativeCallAssistantsRecordingCoveredCardDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording_covered_card_detail") }
  /// Got it
  internal static var screenNativeCallAssistantsRecordingCoveredGotIt: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording_covered_got_it") }
  /// Someone is already recording this call
  internal static var screenNativeCallAssistantsRecordingCoveredSomeone: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording_covered_someone") }
  /// Stopped. What was captured will be posted.
  internal static var screenNativeCallAssistantsRecordingStopped: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_recording_stopped") }
  /// Remove
  internal static var screenNativeCallAssistantsRemove: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove") }
  /// Notes and the recording so far will still be posted.
  internal static var screenNativeCallAssistantsRemoveConfirmMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove_confirm_message") }
  /// Notes so far will still be posted.
  internal static var screenNativeCallAssistantsRemoveConfirmNotes: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove_confirm_notes") }
  /// The recording so far will still be posted.
  internal static var screenNativeCallAssistantsRemoveConfirmRecording: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove_confirm_recording") }
  /// Remove from call
  internal static var screenNativeCallAssistantsRemoveFromCall: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove_from_call") }
  /// Remove from chat
  internal static var screenNativeCallAssistantsRemoveFromChat: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove_from_chat") }
  /// Removes %1$@ from this chat, not just the call. Its tools in this chat stop. Its owner can add it again.
  internal static func screenNativeCallAssistantsRemoveFromChatMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove_from_chat_message", String(describing: p1))
  }
  /// Remove %1$@ from the chat?
  internal static func screenNativeCallAssistantsRemoveFromChatTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_remove_from_chat_title", String(describing: p1))
  }
  /// Resume
  internal static var screenNativeCallAssistantsResume: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_resume") }
  /// Search languages
  internal static var screenNativeCallAssistantsSearchLanguages: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_search_languages") }
  /// Start translation
  internal static var screenNativeCallAssistantsStartTranslation: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_start_translation") }
  /// You can start translation when someone joins.
  internal static var screenNativeCallAssistantsStartTranslationAlone: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_start_translation_alone") }
  /// Uses your limit. Anyone who picks this language listens free.
  internal static var screenNativeCallAssistantsStartTranslationDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_start_translation_detail") }
  /// Translating both ways
  internal static var screenNativeCallAssistantsStatusBothWays: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_status_both_ways") }
  /// Translation stopped: limit
  internal static var screenNativeCallAssistantsStatusLimit: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_status_limit") }
  /// Nothing to translate · everyone speaks this language
  internal static var screenNativeCallAssistantsStatusNothingToTranslate: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_status_nothing_to_translate") }
  /// The owner left the call
  internal static var screenNativeCallAssistantsStatusOwnerLeft: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_status_owner_left") }
  /// Paused
  internal static var screenNativeCallAssistantsStatusPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_status_paused") }
  /// On standby · will take over
  internal static var screenNativeCallAssistantsStatusStandby: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_status_standby") }
  /// Starting translation…
  internal static var screenNativeCallAssistantsStatusStarting: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_status_starting") }
  /// Still joining…
  internal static var screenNativeCallAssistantsStillJoining: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_still_joining") }
  /// Stop
  internal static var screenNativeCallAssistantsStopStandby: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_stop_standby") }
  /// Stop translation
  internal static var screenNativeCallAssistantsStopTranslation: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_stop_translation") }
  /// Start talking
  internal static var screenNativeCallAssistantsTalkConfirmAction: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_talk_confirm_action") }
  /// It hears only you and answers aloud — everyone in the call hears it.
  internal static var screenNativeCallAssistantsTalkConfirmMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_talk_confirm_message") }
  /// Talk with your assistant?
  internal static var screenNativeCallAssistantsTalkConfirmTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_talk_confirm_title") }
  /// It hears only you, and everyone in the call hears it. Translation is off while it talks.
  internal static var screenNativeCallAssistantsTalkInfoMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_talk_info_message") }
  /// Your assistant answers aloud
  internal static var screenNativeCallAssistantsTalkInfoTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_talk_info_title") }
  /// Translate into
  internal static var screenNativeCallAssistantsTranslateInto: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_translate_into") }
  /// You hear the call in it
  internal static var screenNativeCallAssistantsTranslateIntoDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_translate_into_detail") }
  /// Translate into %1$@
  internal static func screenNativeCallAssistantsTranslateIntoLanguage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_translate_into_language", String(describing: p1))
  }
  /// Translate into
  internal static var screenNativeCallAssistantsTranslateQuestionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_translate_question_title") }
  /// Translating into %1$@
  internal static func screenNativeCallAssistantsTranslating(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_translating", String(describing: p1))
  }
  /// Try again
  internal static var screenNativeCallAssistantsTryAgain: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_try_again") }
  /// Assistants are unavailable right now
  internal static var screenNativeCallAssistantsUnavailable: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_unavailable") }
  /// The call itself is not affected
  internal static var screenNativeCallAssistantsUnavailableDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_unavailable_detail") }
  /// Which assistant
  internal static var screenNativeCallAssistantsWhich: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_which") }
  /// Your assistant
  internal static var screenNativeCallAssistantsYourAssistant: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_assistants_your_assistant") }
  /// Bluetooth
  internal static var screenNativeCallAudioRouteBluetooth: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_audio_route_bluetooth") }
  /// Connected
  internal static var screenNativeCallAudioRouteConnected: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_audio_route_connected") }
  /// iPhone
  internal static var screenNativeCallAudioRouteIphone: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_audio_route_iphone") }
  /// Speaker
  internal static var screenNativeCallAudioRouteSpeaker: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_audio_route_speaker") }
  /// Sound
  internal static var screenNativeCallAudioRoutesTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_audio_routes_title") }
  /// Turn on camera access for Spiral in Settings to share your video.
  internal static var screenNativeCallCameraDeniedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_camera_denied_message") }
  /// Open Settings
  internal static var screenNativeCallCameraDeniedSettings: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_camera_denied_settings") }
  /// Camera access is off
  internal static var screenNativeCallCameraDeniedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_camera_denied_title") }
  /// The camera could not start, so the call continues with audio. Try the camera button again in a moment.
  internal static var screenNativeCallCameraFailedMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_camera_failed_message") }
  /// Camera unavailable
  internal static var screenNativeCallCameraFailedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_camera_failed_title") }
  /// Camera off
  internal static var screenNativeCallCameraOff: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_camera_off") }
  /// Translation into %1$@ is available
  internal static func screenNativeCallCapsuleAvailable(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_available", String(describing: p1))
  }
  /// Change
  internal static var screenNativeCallCapsuleChange: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_change") }
  /// Continue
  internal static var screenNativeCallCapsuleContinue: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_continue") }
  /// Listen
  internal static var screenNativeCallCapsuleListen: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_listen") }
  /// Translating %1$@ into %2$@
  internal static func screenNativeCallCapsuleOwnTranslating(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_own_translating", String(describing: p1), String(describing: p2))
  }
  /// Translation stopped
  internal static var screenNativeCallCapsuleStopped: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_stopped") }
  /// %1$@ · their AI limit ran out
  internal static func screenNativeCallCapsuleStoppedLimit(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_stopped_limit", String(describing: p1))
  }
  /// %1$@ · turned it off
  internal static func screenNativeCallCapsuleStoppedOwner(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_stopped_owner", String(describing: p1))
  }
  /// %1$@ · left the call
  internal static func screenNativeCallCapsuleStoppedOwnerLeft(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_stopped_owner_left", String(describing: p1))
  }
  /// Translation on, by the chat's tool
  internal static var screenNativeCallCapsuleTool: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_tool") }
  /// Translating you from %1$@
  internal static func screenNativeCallCapsuleTranslatingYou(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_translating_you", String(describing: p1))
  }
  /// Undo
  internal static var screenNativeCallCapsuleUndo: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_capsule_undo") }
  /// Assistant
  internal static var screenNativeCallControlAgent: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_control_agent") }
  /// End
  internal static var screenNativeCallControlEnd: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_control_end") }
  /// Flip
  internal static var screenNativeCallControlFlip: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_control_flip") }
  /// Mute
  internal static var screenNativeCallControlMute: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_control_mute") }
  /// Sound
  internal static var screenNativeCallControlSound: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_control_sound") }
  /// Video
  internal static var screenNativeCallControlVideo: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_control_video") }
  /// Call failed
  internal static var screenNativeCallErrorTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_error_title") }
  /// The call audio was reset by the system.
  internal static var screenNativeCallFailureAudioReset: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_failure_audio_reset") }
  /// Could not connect to the call.
  internal static var screenNativeCallFailureConnect: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_failure_connect") }
  /// The call disconnected.
  internal static var screenNativeCallFailureDisconnected: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_failure_disconnected") }
  /// Could not join the call.
  internal static var screenNativeCallFailureJoin: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_failure_join") }
  /// Couldn't start the call — check your connection.
  internal static var screenNativeCallFailureJoinConnection: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_failure_join_connection") }
  /// Couldn't join the call — check your connection.
  internal static var screenNativeCallFailureJoiningConnection: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_failure_joining_connection") }
  /// Could not reach the call server.
  internal static var screenNativeCallFailureServer: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_failure_server") }
  /// %@ on hold
  internal static func screenNativeCallHeldCallPill(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_held_call_pill", String(describing: p1))
  }
  /// is calling…
  internal static var screenNativeCallIncomingIsCalling: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_incoming_is_calling") }
  /// Spiral video call
  internal static var screenNativeCallIncomingVideo: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_incoming_video") }
  /// Spiral audio call
  internal static var screenNativeCallIncomingVoice: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_incoming_voice") }
  /// Your assistant is paused
  internal static var screenNativeCallLimitAssistantPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_limit_assistant_paused") }
  /// Your assistant is paused %1$@
  internal static func screenNativeCallLimitAssistantPausedUntil(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_limit_assistant_paused_until", String(describing: p1))
  }
  /// Translation is paused
  internal static var screenNativeCallLimitTranslationPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_limit_translation_paused") }
  /// Translation is paused %1$@
  internal static func screenNativeCallLimitTranslationPausedUntil(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_limit_translation_paused_until", String(describing: p1))
  }
  /// The AI limit is used up
  internal static var screenNativeCallLimitUsedUp: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_limit_used_up") }
  /// This week's AI limit is used up
  internal static var screenNativeCallLimitUsedUpThisWeek: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_limit_used_up_this_week") }
  /// Connecting…
  internal static var screenNativeCallParticipantConnecting: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_participant_connecting") }
  /// Reconnecting…
  internal static var screenNativeCallParticipantReconnecting: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_participant_reconnecting") }
  /// Waiting for encryption…
  internal static var screenNativeCallParticipantWaitingForKeys: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_participant_waiting_for_keys") }
  /// REC
  internal static var screenNativeCallRecordingBadge: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_recording_badge") }
  /// Call anyway
  internal static var screenNativeCallRingRefusedCallAnyway: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_ring_refused_call_anyway") }
  /// %1$@ has a device that isn't verified, so the call wasn't placed. If you call, you'll keep accepting that device, in all chats.
  internal static func screenNativeCallRingRefusedDevice(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_ring_refused_device", String(describing: p1))
  }
  /// %1$@'s verified identity was reset, so the call wasn't placed. If you call, their verification will be withdrawn in all chats.
  internal static func screenNativeCallRingRefusedIdentity(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_ring_refused_identity", String(describing: p1))
  }
  /// Couldn't secure the call. Try again, and check that this device is verified.
  internal static var screenNativeCallRingRefusedKeys: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_ring_refused_keys") }
  /// One of your devices isn't verified, so the call wasn't placed. If it's yours, open Spiral on it and verify it there. If it isn't, remove it in Settings → Security → Devices & sessions.
  internal static var screenNativeCallRingRefusedOwnDevice: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_ring_refused_own_device") }
  /// Withdraw verification and call
  internal static var screenNativeCallRingRefusedWithdrawAndCall: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_ring_refused_withdraw_and_call") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenNativeCallStatusAgentCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_agent_count", p1)
  }
  /// Connecting…
  internal static var screenNativeCallStatusConnecting: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_connecting") }
  /// Setting up encryption
  internal static var screenNativeCallStatusConnectingDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_connecting_detail") }
  /// Connection lost
  internal static var screenNativeCallStatusConnectionLost: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_connection_lost") }
  /// Call declined
  internal static var screenNativeCallStatusDeclined: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_declined") }
  /// Call ended
  internal static var screenNativeCallStatusEnded: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_ended") }
  /// Everyone left
  internal static var screenNativeCallStatusEveryoneLeft: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_everyone_left") }
  /// No answer
  internal static var screenNativeCallStatusNoAnswer: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_no_answer") }
  /// On hold
  internal static var screenNativeCallStatusOnHold: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_on_hold") }
  /// A phone call interrupted this one. It resumes when you hang up.
  internal static var screenNativeCallStatusOnHoldDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_on_hold_detail") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenNativeCallStatusPeopleCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_people_count", p1)
  }
  /// Reconnecting…
  internal static var screenNativeCallStatusReconnecting: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_reconnecting") }
  /// Your connection dropped
  internal static var screenNativeCallStatusReconnectingDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_reconnecting_detail") }
  /// Calling…
  internal static var screenNativeCallStatusRinging: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_ringing") }
  /// Waiting for others…
  internal static var screenNativeCallStatusWaiting: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_status_waiting") }
  /// Swap
  internal static var screenNativeCallSwap: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_swap") }
  /// Tap to call back
  internal static var screenNativeCallTileCallBack: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_call_back") }
  /// Cancelled call
  internal static var screenNativeCallTileCancelled: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_cancelled") }
  /// Call ended
  internal static var screenNativeCallTileEnded: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_ended") }
  /// Group call
  internal static var screenNativeCallTileGroup: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_group") }
  /// Incoming call
  internal static var screenNativeCallTileIncoming: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_incoming") }
  /// Missed call
  internal static var screenNativeCallTileMissed: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_missed") }
  /// Missed group call
  internal static var screenNativeCallTileMissedGroup: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_missed_group") }
  /// You didn't join
  internal static var screenNativeCallTileNotJoined: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_not_joined") }
  /// Outgoing call
  internal static var screenNativeCallTileOutgoing: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_tile_outgoing") }
  /// Add your translation…
  internal static var screenNativeCallTranslateAddOwn: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_add_own") }
  /// You haven't allowed AI yet
  internal static var screenNativeCallTranslateBlockConsentOwner: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_block_consent_owner") }
  /// Free
  internal static var screenNativeCallTranslateFree: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_free") }
  /// From %1$@ · free
  internal static func screenNativeCallTranslateFreeBy(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_free_by", String(describing: p1))
  }
  /// Listen to the call
  internal static var screenNativeCallTranslateMenuTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_menu_title") }
  /// My language
  internal static var screenNativeCallTranslateMyLanguage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_my_language") }
  /// Original
  internal static var screenNativeCallTranslateOriginal: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_original") }
  /// No translation
  internal static var screenNativeCallTranslateOriginalDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_original_detail") }
  /// Other language…
  internal static var screenNativeCallTranslateOtherLanguage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_other_language") }
  /// Your translation…
  internal static var screenNativeCallTranslateOwn: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_own") }
  /// %1$d of %2$d · free
  internal static func screenNativeCallTranslatePartial(_ p1: Int, _ p2: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_partial", p1, p2)
  }
  /// %1$d of %2$d · from %3$@ · free
  internal static func screenNativeCallTranslatePartialBy(_ p1: Int, _ p2: Int, _ p3: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_translate_partial_by", p1, p2, String(describing: p3))
  }
  /// On
  internal static var screenNativeCallTranslationToolEnabled: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_enabled") }
  /// If nobody translates, my assistant does
  internal static var screenNativeCallTranslationToolFallback: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_fallback") }
  /// Uses your AI limit
  internal static var screenNativeCallTranslationToolFallbackDetail: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_fallback_detail") }
  /// When this is on and someone's assistant translates a call here, you hear it in the language you pick. If your assistant translates, everyone in the chat sees the tool.
  internal static var screenNativeCallTranslationToolFooterShared: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_footer_shared") }
  /// Language
  internal static var screenNativeCallTranslationToolLanguage: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_language") }
  /// You have no assistant in this chat.
  internal static var screenNativeCallTranslationToolNoAssistant: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_no_assistant") }
  /// Couldn't save this yet. Try again later.
  internal static var screenNativeCallTranslationToolNotSaved: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_not_saved") }
  /// In this chat's calls you listen in %1$@
  internal static func screenNativeCallTranslationToolSummary(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_summary", String(describing: p1))
  }
  /// Calls in this chat start in the original
  internal static var screenNativeCallTranslationToolSummaryOff: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_summary_off") }
  /// Call translation
  internal static var screenNativeCallTranslationToolTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_translation_tool_title") }
  /// Video paused
  internal static var screenNativeCallVideoPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_native_call_video_paused") }
  /// Allow notifications
  internal static var screenNotificationOptinAllow: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_allow") }
  /// When it needs your consent
  internal static var screenNotificationOptinAssistantSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_assistant_subtitle") }
  /// Questions from your assistant
  internal static var screenNotificationOptinAssistantTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_assistant_title") }
  /// Even when Spiral is closed
  internal static var screenNotificationOptinCallsSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_calls_subtitle") }
  /// Incoming calls
  internal static var screenNotificationOptinCallsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_calls_title") }
  /// From the people and groups you talk to
  internal static var screenNotificationOptinMessagesSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_messages_subtitle") }
  /// New messages
  internal static var screenNotificationOptinMessagesTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_messages_title") }
  /// Spiral lets you know when something really matters. You can change this any time in Settings.
  internal static var screenNotificationOptinSpiralSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_spiral_subtitle") }
  /// Stay in touch
  internal static var screenNotificationOptinSpiralTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_optin_spiral_title") }
  /// Spiral Default
  internal static var screenNotificationSettingsSoundSpiralDefault: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_settings_sound_spiral_default") }
  /// Spiral Fade
  internal static var screenNotificationSettingsSoundSpiralFade: String { return UntranslatedL10n.tr("Untranslated", "screen_notification_settings_sound_spiral_fade") }
  /// Recent activity
  internal static var screenNotificationsHubActivitySection: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_activity_section") }
  /// Approvals, consent requests and your agents' activity will appear here.
  internal static var screenNotificationsHubEmptySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_empty_subtitle") }
  /// You're all caught up
  internal static var screenNotificationsHubEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_empty_title") }
  /// Approval
  internal static var screenNotificationsHubKindApproval: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_kind_approval") }
  /// Couldn't load your notifications
  internal static var screenNotificationsHubLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_load_failed") }
  /// Couldn't load what waits for you
  internal static var screenNotificationsHubNeedsActionLoadFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_needs_action_load_failure") }
  /// Needs action
  internal static var screenNotificationsHubNeedsActionSection: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_needs_action_section") }
  /// Notifications
  internal static var screenNotificationsHubTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_title") }
  /// Couldn't remove it. Try again.
  internal static var screenNotificationsHubVisitorDismissFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_visitor_dismiss_failed") }
  /// Missed call
  internal static var screenNotificationsHubVisitorMissedCall: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_visitor_missed_call") }
  /// New message
  internal static var screenNotificationsHubVisitorNewMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_visitor_new_message") }
  /// Something new
  internal static var screenNotificationsHubVisitorOther: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_visitor_other") }
  /// Update the app to see what it is.
  internal static var screenNotificationsHubVisitorOtherBody: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_visitor_other_body") }
  /// From people
  internal static var screenNotificationsHubVisitorsSection: String { return UntranslatedL10n.tr("Untranslated", "screen_notifications_hub_visitors_section") }
  /// Add targets
  internal static var screenOutreachQueueActionAddTargets: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_action_add_targets") }
  /// @bob:spiral.md
  /// @carol:spiral.md
  /// …
  internal static var screenOutreachQueueAddFieldPlaceholder: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_field_placeholder") }
  /// Duplicate
  internal static var screenOutreachQueueAddOutcomeDuplicate: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_outcome_duplicate") }
  /// Invalid
  internal static var screenOutreachQueueAddOutcomeInvalid: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_outcome_invalid") }
  /// Queued
  internal static var screenOutreachQueueAddOutcomeQueued: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_outcome_queued") }
  /// Results
  internal static var screenOutreachQueueAddResultsSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_results_section_title") }
  /// One MXID per line, up to 200 per batch.
  internal static var screenOutreachQueueAddSectionFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_section_footer") }
  /// Target MXIDs
  internal static var screenOutreachQueueAddSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_section_title") }
  /// %1$d queued
  internal static func screenOutreachQueueAddSummaryAccepted(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_summary_accepted", p1)
  }
  /// %1$d rejected
  internal static func screenOutreachQueueAddSummaryRejected(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_summary_rejected", p1)
  }
  /// Add targets
  internal static var screenOutreachQueueAddTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_title") }
  /// This agent isn't an outreach agent any more. Go back to refresh.
  internal static var screenOutreachQueueAddUnavailableSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_unavailable_subtitle") }
  /// Cannot add targets
  internal static var screenOutreachQueueAddUnavailableTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_unavailable_title") }
  /// Discard
  internal static var screenOutreachQueueAddUnsavedDiscard: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_unsaved_discard") }
  /// You haven't submitted this batch. If you leave now your typed targets will be lost.
  internal static var screenOutreachQueueAddUnsavedSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_unsaved_subtitle") }
  /// Discard targets?
  internal static var screenOutreachQueueAddUnsavedTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_add_unsaved_title") }
  /// Nothing in this agent's queue matches the current filter. Pick a different status or clear the filter.
  internal static var screenOutreachQueueEmptyFilteredSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_empty_filtered_subtitle") }
  /// No matches
  internal static var screenOutreachQueueEmptyFilteredTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_empty_filtered_title") }
  /// Tap the + button above to add target MXIDs. Your outreach agent will draft a message and ask for your approval before sending.
  internal static var screenOutreachQueueEmptySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_empty_subtitle") }
  /// Queue is empty
  internal static var screenOutreachQueueEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_empty_title") }
  /// All
  internal static var screenOutreachQueueFilterAll: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_filter_all") }
  /// Filter
  internal static var screenOutreachQueueFilterMenuTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_filter_menu_title") }
  /// Couldn't load the queue
  internal static var screenOutreachQueueLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_load_failed") }
  /// Targets
  internal static var screenOutreachQueueSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_section_title") }
  /// Blocked by target
  internal static var screenOutreachQueueStatusBlockedByTarget: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_status_blocked_by_target") }
  /// Content blocked
  internal static var screenOutreachQueueStatusContentBlocked: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_status_content_blocked") }
  /// Error
  internal static var screenOutreachQueueStatusError: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_status_error") }
  /// Awaiting approval
  internal static var screenOutreachQueueStatusPendingApproval: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_status_pending_approval") }
  /// Queued
  internal static var screenOutreachQueueStatusQueued: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_status_queued") }
  /// Sent
  internal static var screenOutreachQueueStatusSent: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_status_sent") }
  /// Outreach queue
  internal static var screenOutreachQueueTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_title") }
  /// This agent isn't an outreach agent any more, or it has been removed. Go back to refresh.
  internal static var screenOutreachQueueUnavailableSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_unavailable_subtitle") }
  /// Queue not available
  internal static var screenOutreachQueueUnavailableTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_outreach_queue_unavailable_title") }
  /// Add your phone number
  internal static var screenPhoneNumberAdd: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_add") }
  /// Change number
  internal static var screenPhoneNumberChange: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_change") }
  /// Confirmed in Telegram
  internal static var screenPhoneNumberConfirmed: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_confirmed") }
  /// The code comes in Telegram, so use a number that has Telegram.
  internal static var screenPhoneNumberEmptyFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_empty_footer") }
  /// Friends who have your number can find you on Spiral, and you can see who from your contacts is here.
  internal static var screenPhoneNumberEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_empty_message") }
  /// So friends can find you
  internal static var screenPhoneNumberEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_empty_title") }
  /// People can't find you by your number. You still see who from your contacts is here.
  internal static var screenPhoneNumberFindableOffFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_findable_off_footer") }
  /// People who have your number in their contacts can find you on Spiral.
  internal static var screenPhoneNumberFindableOnFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_findable_on_footer") }
  /// Let people find me by my number
  internal static var screenPhoneNumberFindableTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_findable_title") }
  /// Spiral doesn't keep the whole number: only a code made from it (a hash), the country, the last two digits and how many digits it has.
  internal static var screenPhoneNumberFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_footer") }
  /// The link has expired. Start again.
  internal static var screenPhoneNumberLinkExpired: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_link_expired") }
  /// This link was started on another account, so your number wasn't added. Start again in Settings → Phone number.
  internal static var screenPhoneNumberLinkOtherAccount: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_link_other_account") }
  /// Remove number
  internal static var screenPhoneNumberRemove: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_remove") }
  /// People won't find you by it, and you won't see who from your contacts is on Spiral. You can add it again later.
  internal static var screenPhoneNumberRemoveMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_remove_message") }
  /// Remove your phone number?
  internal static var screenPhoneNumberRemoveTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_remove_title") }
  /// Couldn't save this. Try again.
  internal static var screenPhoneNumberSaveFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_save_failed") }
  /// This number was added to another Spiral account less than 7 days ago, so it can't move here yet. Try again later.
  internal static var screenPhoneNumberTaken: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_taken") }
  /// Phone number
  internal static var screenPhoneNumberTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_phone_number_title") }
  /// Couldn't start this post
  internal static var screenPostFailedToStart: String { return UntranslatedL10n.tr("Untranslated", "screen_post_failed_to_start") }
  /// Unencrypted post not opened.
  internal static var screenPostNotOpenedUnencrypted: String { return UntranslatedL10n.tr("Untranslated", "screen_post_not_opened_unencrypted") }
  /// Tap to open
  internal static var screenPostTapToOpen: String { return UntranslatedL10n.tr("Untranslated", "screen_post_tap_to_open") }
  /// Couldn't open this post right now. Try again
  internal static var screenPostTryAgainLater: String { return UntranslatedL10n.tr("Untranslated", "screen_post_try_again_later") }
  /// Call
  internal static var screenProfileActionCall: String { return UntranslatedL10n.tr("Untranslated", "screen_profile_action_call") }
  /// More
  internal static var screenProfileActionMore: String { return UntranslatedL10n.tr("Untranslated", "screen_profile_action_more") }
  /// Agent
  internal static var screenProfileAgentKindAgent: String { return UntranslatedL10n.tr("Untranslated", "screen_profile_agent_kind_agent") }
  /// Assistant
  internal static var screenProfileAgentKindAssistant: String { return UntranslatedL10n.tr("Untranslated", "screen_profile_agent_kind_assistant") }
  /// Contact agent
  internal static var screenPublicProfileActionContactAgent: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_action_contact_agent") }
  /// Tap Contact agent to start a conversation. Their assistant will reply on their behalf.
  internal static var screenPublicProfileAgentsSectionFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_agents_section_footer") }
  /// Public agents
  internal static var screenPublicProfileAgentsSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_agents_section_title") }
  /// This person has no publicly-contactable agents right now. You can still try messaging them directly through their MXID.
  internal static var screenPublicProfileEmptySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_empty_subtitle") }
  /// No public agents
  internal static var screenPublicProfileEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_empty_title") }
  /// Couldn't load this profile
  internal static var screenPublicProfileLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_load_failed") }
  /// %1$@ isn't on this platform — double-check the MXID or ask them to sign up.
  internal static func screenPublicProfileNotFoundSubtitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_public_profile_not_found_subtitle", String(describing: p1))
  }
  /// User not found
  internal static var screenPublicProfileNotFoundTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_not_found_title") }
  /// Open the Agents tab to manage your own profile and agents.
  internal static var screenPublicProfileSelfSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_self_subtitle") }
  /// That's you
  internal static var screenPublicProfileSelfTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_self_title") }
  /// Profile
  internal static var screenPublicProfileTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_public_profile_title") }
  /// Do this if you lost your current key. Once you create a new one, the old key stops working.
  internal static var screenRecoveryKeyChangeDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_change_description_spiral") }
  /// Don't share it with anyone.
  internal static var screenRecoveryKeyChangeGenerateKeyDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_change_generate_key_description_spiral") }
  /// Create a new recovery key?
  internal static var screenRecoveryKeyChangeTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_change_title_spiral") }
  /// Enter your recovery key. Make sure no one can see your screen.
  internal static var screenRecoveryKeyConfirmDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_description_spiral") }
  /// Check the key and try again.
  internal static var screenRecoveryKeyConfirmErrorContentSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_error_content_spiral") }
  /// Wrong recovery key
  internal static var screenRecoveryKeyConfirmErrorTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_error_title_spiral") }
  /// It's not your sign-in phrase.
  internal static var screenRecoveryKeyConfirmKeyDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_key_description_spiral") }
  /// Paste or type your key
  internal static var screenRecoveryKeyConfirmKeyPlaceholderSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_key_placeholder_spiral") }
  /// Unlock
  internal static var screenRecoveryKeyConfirmSubmitSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_submit_spiral") }
  /// Messages unlocked
  internal static var screenRecoveryKeyConfirmSuccessSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_success_spiral") }
  /// Unlock your messages
  internal static var screenRecoveryKeyConfirmTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_confirm_title_spiral") }
  /// Recovery key copied
  internal static var screenRecoveryKeyCopiedToClipboardSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_copied_to_clipboard_spiral") }
  /// Save key
  internal static var screenRecoveryKeySaveActionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_save_action_spiral") }
  /// Save it in a password manager or an encrypted note, or write it down and keep it in a safe place.
  internal static var screenRecoveryKeySaveDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_save_description_spiral") }
  /// Copy or save it before you continue.
  internal static var screenRecoveryKeySaveKeyDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_save_key_description_spiral") }
  /// Keep your key somewhere safe
  internal static var screenRecoveryKeySaveTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_save_title_spiral") }
  /// After this step, you can't see this key again.
  internal static var screenRecoveryKeySetupConfirmationDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_setup_confirmation_description_spiral") }
  /// Saved your key?
  internal static var screenRecoveryKeySetupConfirmationTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_setup_confirmation_title_spiral") }
  /// It unlocks your message history on a new device. If you lose it, you can create a new one in Settings.
  internal static var screenRecoveryKeySetupDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_setup_description_spiral") }
  /// Don't share it with anyone.
  internal static var screenRecoveryKeySetupGenerateKeyDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_setup_generate_key_description_spiral") }
  /// Create your recovery key
  internal static var screenRecoveryKeySetupTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_setup_title_spiral") }
  /// Check your connection and try again.
  internal static var screenRecoveryKeyUnknownDescriptionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_unknown_description_spiral") }
  /// Couldn't check your recovery key
  internal static var screenRecoveryKeyUnknownTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_recovery_key_unknown_title_spiral") }
  /// Please describe what happened and what you expected. The app's logs are attached.
  internal static var screenReportProblemMailBody: String { return UntranslatedL10n.tr("Untranslated", "screen_report_problem_mail_body") }
  /// Spiral: a problem report
  internal static var screenReportProblemMailSubject: String { return UntranslatedL10n.tr("Untranslated", "screen_report_problem_mail_subject") }
  /// Reset
  internal static var screenResetEncryptionConfirmationAlertActionSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_reset_encryption_confirmation_alert_action_spiral") }
  /// This can't be undone.
  internal static var screenResetEncryptionConfirmationAlertSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_reset_encryption_confirmation_alert_subtitle_spiral") }
  /// Reset encryption now?
  internal static var screenResetEncryptionConfirmationAlertTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_reset_encryption_confirmation_alert_title_spiral") }
  /// Enter…
  internal static var screenResetEncryptionPasswordPlaceholderSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_reset_encryption_password_placeholder_spiral") }
  /// Reset
  internal static var screenResetEncryptionPasswordSubmitSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_reset_encryption_password_submit_spiral") }
  /// To reset encryption, confirm it's you.
  internal static var screenResetEncryptionPasswordSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_reset_encryption_password_subtitle_spiral") }
  /// Enter your password
  internal static var screenResetEncryptionPasswordTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_reset_encryption_password_title_spiral") }
  /// Cancels the invite to %1$@. Its owner can invite it again.
  internal static func screenRoomAgentsCancelInviteMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_agents_cancel_invite_message", String(describing: p1))
  }
  /// Removes %1$@ from this chat. Its tools in this chat stop. Its owner can add it again.
  internal static func screenRoomAgentsRemoveFromChatMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_agents_remove_from_chat_message", String(describing: p1))
  }
  /// This link doesn't lead to any chat.
  internal static var screenRoomAliasLinkNotFound: String { return UntranslatedL10n.tr("Untranslated", "screen_room_alias_link_not_found") }
  /// Agents
  internal static var screenRoomAttachmentAgentTools: String { return UntranslatedL10n.tr("Untranslated", "screen_room_attachment_agent_tools") }
  /// Interactive post
  internal static var screenRoomAttachmentInteractivePost: String { return UntranslatedL10n.tr("Untranslated", "screen_room_attachment_interactive_post") }
  /// Agents
  internal static var screenRoomDetailsAgents: String { return UntranslatedL10n.tr("Untranslated", "screen_room_details_agents") }
  /// Connecting…
  internal static var screenRoomHeaderConnecting: String { return UntranslatedL10n.tr("Untranslated", "screen_room_header_connecting") }
  /// This draft cannot be published: its code and its digest do not agree.
  internal static var screenRoomInteractiveDraftBadDigest: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_bad_digest") }
  /// Generated by your agent
  internal static var screenRoomInteractiveDraftByAgent: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_by_agent") }
  /// Checking…
  internal static var screenRoomInteractiveDraftChecking: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_checking") }
  /// Code
  internal static var screenRoomInteractiveDraftCode: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_code") }
  /// This draft can't be opened anymore
  internal static var screenRoomInteractiveDraftFileGone: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_file_gone") }
  /// Couldn't check
  internal static var screenRoomInteractiveDraftLivePostUnknown: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_live_post_unknown") }
  /// Publish to…
  internal static var screenRoomInteractiveDraftPublishTo: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_publish_to") }
  /// Published
  internal static var screenRoomInteractiveDraftPublished: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_published") }
  /// Published in %1$@
  internal static func screenRoomInteractiveDraftPublishedInto(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_published_into", String(describing: p1))
  }
  /// Publishing…
  internal static var screenRoomInteractiveDraftPublishing: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_publishing") }
  /// Updated in %1$@
  internal static func screenRoomInteractiveDraftUpdatedInto(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_updated_into", String(describing: p1))
  }
  /// Draft v%1$d
  internal static func screenRoomInteractiveDraftVersion(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_draft_version", p1)
  }
  /// Could not create it
  internal static var screenRoomInteractiveGeneratingFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_generating_failed") }
  /// Write again — I will try once more
  internal static var screenRoomInteractiveGeneratingFailedHint: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_generating_failed_hint") }
  /// Usually under a minute
  internal static var screenRoomInteractiveGeneratingHint: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_generating_hint") }
  /// Couldn't load your agents. Check your connection and try again.
  internal static var screenRoomInteractivePostAgentsFailure: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_agents_failure") }
  /// This post is too large to send to your assistant.
  internal static var screenRoomInteractivePostChangeTooLarge: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_change_too_large") }
  /// The post didn't reach the agent. Try again from the post.
  internal static var screenRoomInteractivePostCodeNotSent: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_code_not_sent") }
  /// Your description wasn't sent. Send it again in the thread.
  internal static var screenRoomInteractivePostDescriptionNotSent: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_description_not_sent") }
  /// Change
  internal static var screenRoomInteractivePostEdit: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_edit") }
  /// This post can't be opened.
  internal static var screenRoomInteractivePostFileGone: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_file_gone") }
  /// This post needs a newer version of Spiral. Update the app to use it.
  internal static var screenRoomInteractivePostLinkNeedsUpdate: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_link_needs_update") }
  /// This post is no longer in the catalogue.
  internal static var screenRoomInteractivePostLinkNotInCatalogue: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_link_not_in_catalogue") }
  /// Changing «%1$@» in «%2$@»
  internal static func screenRoomInteractivePostMarkerEditing(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_marker_editing", String(describing: p1), String(describing: p2))
  }
  /// Published in «%1$@»
  internal static func screenRoomInteractivePostMarkerPublished(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_marker_published", String(describing: p1))
  }
  /// Updated «%1$@» in «%2$@»
  internal static func screenRoomInteractivePostMarkerUpdated(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_marker_updated", String(describing: p1), String(describing: p2))
  }
  /// You have no agents yet. Create one in the Agents tab first.
  internal static var screenRoomInteractivePostNoAgents: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_no_agents") }
  /// This post was made before it could be changed from its thread.
  internal static var screenRoomInteractivePostNoOrigin: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_no_origin") }
  /// Who should build it?
  internal static var screenRoomInteractivePostPickAgentTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_pick_agent_title") }
  /// Publish as new
  internal static var screenRoomInteractivePostPublishNew: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_publish_new") }
  /// This post is too large to publish.
  internal static var screenRoomInteractivePostPublishTooLarge: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_publish_too_large") }
  /// Interactive post for «%1$@»
  internal static func screenRoomInteractivePostRequestBody(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_request_body", String(describing: p1))
  }
  /// Starting from «%1$@»
  internal static func screenRoomInteractivePostSeed(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_seed", String(describing: p1))
  }
  /// This post is larger than 2 MB, so no one could open it. It wasn't published.
  internal static var screenRoomInteractivePostTooLarge: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_too_large") }
  /// This post is over 2 MB, so it can't be sent.
  internal static var screenRoomInteractivePostTooLargeToSend: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_too_large_to_send") }
  /// Update the post
  internal static var screenRoomInteractivePostUpdate: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_update") }
  /// This post was deleted, so it can't be updated.
  internal static var screenRoomInteractivePostUpdateDeleted: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_update_deleted") }
  /// This post can't be updated.
  internal static var screenRoomInteractivePostUpdateNotPossible: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_update_not_possible") }
  /// This update is too large to send.
  internal static var screenRoomInteractivePostUpdateTooLarge: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_update_too_large") }
  /// Post updated
  internal static var screenRoomInteractivePostUpdated: String { return UntranslatedL10n.tr("Untranslated", "screen_room_interactive_post_updated") }
  /// Your agent asked to block them. Unblocking here doesn't change Block user, which covers all your agents.
  internal static var screenRoomMemberDetailsAgentBlockFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_agent_block_footer") }
  /// Blocked by %1$@
  internal static func screenRoomMemberDetailsAgentBlockTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_agent_block_title", String(describing: p1))
  }
  /// Unblock
  internal static var screenRoomMemberDetailsAgentUnblockAction: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_agent_unblock_action") }
  /// %1$@ will treat them as a new contact: its next reply to them waits for your approval. Messages sent while blocked stay unanswered.
  internal static func screenRoomMemberDetailsAgentUnblockAlertMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_agent_unblock_alert_message", String(describing: p1))
  }
  /// Unblock %1$@ for %2$@?
  internal static func screenRoomMemberDetailsAgentUnblockAlertTitle(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_agent_unblock_alert_title", String(describing: p1), String(describing: p2))
  }
  /// %1$@ no longer ignores them
  internal static func screenRoomMemberDetailsAgentUnblockDone(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_agent_unblock_done", String(describing: p1))
  }
  /// Couldn't unblock. Try again.
  internal static var screenRoomMemberDetailsAgentUnblockFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_agent_unblock_failed") }
  /// Your agents will ignore them too.
  internal static var screenRoomMemberDetailsBlockAlertAgents: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_block_alert_agents") }
  /// Erase what my assistants know about them
  internal static var screenRoomMemberDetailsEraseAssistantMemory: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory") }
  /// Erase
  internal static var screenRoomMemberDetailsEraseAssistantMemoryAlertAction: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory_alert_action") }
  /// Your assistants permanently delete what they hold about %1$@ — notes, outreach, approvals and their lines in your call transcripts — and take them out of your room tools. Your chats with them stay. This can't be undone.
  internal static func screenRoomMemberDetailsEraseAssistantMemoryAlertMessage(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory_alert_message", String(describing: p1))
  }
  /// Erase what your assistants know about %1$@?
  internal static func screenRoomMemberDetailsEraseAssistantMemoryAlertTitle(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory_alert_title", String(describing: p1))
  }
  /// Your assistants forgot %1$@ everywhere they knew them
  internal static func screenRoomMemberDetailsEraseAssistantMemoryDone(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory_done", String(describing: p1))
  }
  /// Couldn't erase it. Try again.
  internal static var screenRoomMemberDetailsEraseAssistantMemoryFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory_failed") }
  /// Your assistants had nothing about %1$@
  internal static func screenRoomMemberDetailsEraseAssistantMemoryNothing(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory_nothing", String(describing: p1))
  }
  /// This profile can't be erased from here.
  internal static var screenRoomMemberDetailsEraseAssistantMemoryRefused: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_erase_assistant_memory_refused") }
  /// Your agents stop ignoring them too, except where you approved an agent's own block.
  internal static var screenRoomMemberDetailsUnblockAlertAgents: String { return UntranslatedL10n.tr("Untranslated", "screen_room_member_details_unblock_alert_agents") }
  /// Your moves in this chat are paused by a security change.
  internal static var screenRoomSpiralPostMovesPaused: String { return UntranslatedL10n.tr("Untranslated", "screen_room_spiral_post_moves_paused") }
  /// Review
  internal static var screenRoomSpiralPostMovesPausedReview: String { return UntranslatedL10n.tr("Untranslated", "screen_room_spiral_post_moves_paused_review") }
  /// Reply to a message in a thread and it shows up here.
  internal static var screenRoomThreadListEmptyMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_room_thread_list_empty_message") }
  /// No threads yet
  internal static var screenRoomThreadListEmptyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_room_thread_list_empty_title") }
  /// Couldn't load the threads
  internal static var screenRoomThreadListLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_room_thread_list_load_failed") }
  /// This is AI, not a person
  internal static var screenRoomTimelineAiNotice: String { return UntranslatedL10n.tr("Untranslated", "screen_room_timeline_ai_notice") }
  /// Unsupported call. Ask if the caller can use Spiral.
  internal static var screenRoomTimelineLegacyCallSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_room_timeline_legacy_call_spiral") }
  /// Not translated
  internal static var screenRoomTimelineNotTranslated: String { return UntranslatedL10n.tr("Untranslated", "screen_room_timeline_not_translated") }
  /// Plural format key: "%#@COUNT@"
  internal static func screenRoomTimelineToolChanges(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_timeline_tool_changes", p1)
  }
  /// %1$@ of %2$@
  internal static func screenRoomToolsBannerIndicator(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_tools_banner_indicator", String(describing: p1), String(describing: p2))
  }
  /// %1$@ active tools
  internal static func screenRoomToolsBannerIndicatorToolsDescription(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_room_tools_banner_indicator_tools_description", String(describing: p1))
  }
  /// typing…
  internal static var screenRoomTypingDmIos: String { return UntranslatedL10n.tr("Untranslated", "screen_room_typing_dm_ios") }
  /// Your assistant
  internal static var screenRoomlistAssistantInviteName: String { return UntranslatedL10n.tr("Untranslated", "screen_roomlist_assistant_invite_name") }
  /// Start
  internal static var screenRoomlistAssistantInviteStart: String { return UntranslatedL10n.tr("Untranslated", "screen_roomlist_assistant_invite_start") }
  /// Hi! Tap to start 👋
  internal static var screenRoomlistAssistantInviteSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_roomlist_assistant_invite_subtitle") }
  /// Filter
  internal static var screenRoomlistFilterMenuTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_roomlist_filter_menu_title") }
  /// you have a chat
  internal static var screenSearchPeopleHasChat: String { return UntranslatedL10n.tr("Untranslated", "screen_search_people_has_chat") }
  /// New chat
  internal static var screenSearchPeopleNewChat: String { return UntranslatedL10n.tr("Untranslated", "screen_search_people_new_chat") }
  /// People in Spiral
  internal static var screenSearchPeopleTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_search_people_title") }
  /// Your recovery key unlocks your message history on a new device. It is not your sign-in phrase.
  internal static var screenSecurityMessagesFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_security_messages_footer") }
  /// Messages
  internal static var screenSecurityMessagesSection: String { return UntranslatedL10n.tr("Untranslated", "screen_security_messages_section") }
  /// Your sign-in phrase opens your account on a new device. Devices & sessions opens your account page in the browser.
  internal static var screenSecuritySignInFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_security_sign_in_footer") }
  /// Your ways in open your account on a new device. Devices & sessions opens your account page in the browser.
  internal static var screenSecuritySignInFooterNoPhrase: String { return UntranslatedL10n.tr("Untranslated", "screen_security_sign_in_footer_no_phrase") }
  /// Sign-in
  internal static var screenSecuritySignInSection: String { return UntranslatedL10n.tr("Untranslated", "screen_security_sign_in_section") }
  /// This device
  internal static var screenSecurityThisDeviceSection: String { return UntranslatedL10n.tr("Untranslated", "screen_security_this_device_section") }
  /// Check that your other device shows the same emoji in the same order.
  internal static var screenSessionVerificationCompareEmojisSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_compare_emojis_subtitle_spiral") }
  /// Do the emoji match?
  internal static var screenSessionVerificationCompareEmojisTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_compare_emojis_title_spiral") }
  /// Check that their device shows the same emoji in the same order.
  internal static var screenSessionVerificationCompareEmojisUserSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_compare_emojis_user_subtitle_spiral") }
  /// Your messages now open on your other device too.
  internal static var screenSessionVerificationCompleteSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_complete_subtitle_spiral") }
  /// You can now be sure you're messaging the real person.
  internal static var screenSessionVerificationCompleteUserSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_complete_user_subtitle_spiral") }
  /// Device confirmed
  internal static var screenSessionVerificationDeviceVerifiedSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_device_verified_spiral") }
  /// The request timed out, was declined, or the emoji didn't match.
  internal static var screenSessionVerificationFailedSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_failed_subtitle_spiral") }
  /// One of your devices isn't verified, so you can't verify other people yet. If it's yours, open Spiral on it and verify it there. If it isn't, remove it in Settings → Security → Devices & sessions.
  internal static var screenSessionVerificationOwnDeviceNotVerified: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_own_device_not_verified") }
  /// Continue only if you started this yourself.
  internal static var screenSessionVerificationRequestFooterSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_request_footer_spiral") }
  /// Confirm your other device so it can open your messages safely.
  internal static var screenSessionVerificationRequestSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_request_subtitle_spiral") }
  /// Confirmation request
  internal static var screenSessionVerificationRequestTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_request_title_spiral") }
  /// Continue
  internal static var screenSessionVerificationStartSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_start_spiral") }
  /// No, they don't
  internal static var screenSessionVerificationTheyDontMatchSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_they_dont_match_spiral") }
  /// Yes, they match
  internal static var screenSessionVerificationTheyMatchSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_they_match_spiral") }
  /// Use a device where you've already confirmed it's you, and keep Spiral open there.
  internal static var screenSessionVerificationUseAnotherDeviceSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_use_another_device_subtitle_spiral") }
  /// Open Spiral on another device
  internal static var screenSessionVerificationUseAnotherDeviceTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_use_another_device_title_spiral") }
  /// For extra safety, you'll each see a set of emoji. Compare them in person or on a call you trust.
  internal static var screenSessionVerificationUserInitiatorSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_user_initiator_subtitle_spiral") }
  /// Confirm this person?
  internal static var screenSessionVerificationUserInitiatorTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_user_initiator_title_spiral") }
  /// Someone wants to make sure it's really you. You'll both compare a set of emoji.
  internal static var screenSessionVerificationUserResponderSubtitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_session_verification_user_responder_subtitle_spiral") }
  /// Confirm it's you to add a sign-in phrase
  internal static var screenSettingsAddPhraseAuthReason: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_add_phrase_auth_reason") }
  /// Sign-in phrase added
  internal static var screenSettingsAddPhraseDone: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_add_phrase_done") }
  /// Couldn't start adding the phrase. Try again.
  internal static var screenSettingsAddPhraseFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_add_phrase_failed") }
  /// You will choose 12 words. They open your account on any device, alongside your other ways in. You stay signed in on this device, and your messages are not affected.
  internal static var screenSettingsAddPhraseMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_add_phrase_message") }
  /// Add sign-in phrase
  internal static var screenSettingsAddPhraseTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_add_phrase_title") }
  /// Appearance & media
  internal static var screenSettingsAppearanceMediaTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_appearance_media_title") }
  /// Add Sign in with Apple
  internal static var screenSettingsAppleAddTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_apple_add_title") }
  /// Confirm it's you to add Sign in with Apple
  internal static var screenSettingsAppleAuthReason: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_apple_auth_reason") }
  /// Connected
  internal static var screenSettingsAppleConnected: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_apple_connected") }
  /// Couldn't start adding Sign in with Apple. Try again.
  internal static var screenSettingsAppleFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_apple_failed") }
  /// Sign in with Apple added
  internal static var screenSettingsAppleLinked: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_apple_linked") }
  /// This Apple ID is already linked to another Spiral account.
  internal static var screenSettingsAppleTaken: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_apple_taken") }
  /// Sign in with Apple
  internal static var screenSettingsAppleTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_apple_title") }
  /// Devices & sessions
  internal static var screenSettingsDevicesTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_devices_title") }
  /// Add Sign in with Google
  internal static var screenSettingsGoogleAddTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_google_add_title") }
  /// Confirm it's you to add Sign in with Google
  internal static var screenSettingsGoogleAuthReason: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_google_auth_reason") }
  /// Connected
  internal static var screenSettingsGoogleConnected: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_google_connected") }
  /// Couldn't start adding Sign in with Google. Try again.
  internal static var screenSettingsGoogleFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_google_failed") }
  /// Sign in with Google added
  internal static var screenSettingsGoogleLinked: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_google_linked") }
  /// This Google account is already linked to another Spiral account.
  internal static var screenSettingsGoogleTaken: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_google_taken") }
  /// Sign in with Google
  internal static var screenSettingsGoogleTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_google_title") }
  /// Confirm it's you to change your sign-in phrase
  internal static var screenSettingsNewPhraseAuthReason: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_new_phrase_auth_reason") }
  /// Sign-in phrase changed
  internal static var screenSettingsNewPhraseDone: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_new_phrase_done") }
  /// Couldn't start changing the phrase. Try again.
  internal static var screenSettingsNewPhraseFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_new_phrase_failed") }
  /// Use this if you lost your sign-in phrase. You will choose 12 new words and the old phrase will stop working. Sign-in keys (passkeys) will be revoked, and Sign in with Google or Apple will be disconnected — you can add it again here. You stay signed in on this device, and your messages are not affected.
  internal static var screenSettingsNewPhraseMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_new_phrase_message") }
  /// Set a device passcode first — it protects changing the phrase
  internal static var screenSettingsNewPhrasePasscodeRequired: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_new_phrase_passcode_required") }
  /// New sign-in phrase
  internal static var screenSettingsNewPhraseTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_new_phrase_title") }
  /// Couldn't confirm the change. If you saved a new phrase, use it to sign in.
  internal static var screenSettingsNewPhraseUnconfirmed: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_new_phrase_unconfirmed") }
  /// Privacy
  internal static var screenSettingsPrivacyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_privacy_title") }
  /// Set a device passcode first — it protects your sign-in methods
  internal static var screenSettingsSignInPasscodeRequired: String { return UntranslatedL10n.tr("Untranslated", "screen_settings_sign_in_passcode_required") }
  /// Your account was signed out here, from another device or the web, or the account was deleted. To keep using Spiral, sign in or create an account.
  internal static var screenSignedOutContentSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signed_out_content_spiral") }
  /// Signed out on this device
  internal static var screenSignedOutTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signed_out_title_spiral") }
  /// This device will be signed out of Spiral. You'll need to sign in again to use your account here.
  internal static var screenSignoutConfirmationDialogContentSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_confirmation_dialog_content_spiral") }
  /// Sign out
  internal static var screenSignoutConfirmationDialogSubmitSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_confirmation_dialog_submit_spiral") }
  /// Sign out?
  internal static var screenSignoutConfirmationDialogTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_confirmation_dialog_title_spiral") }
  /// Sign out
  internal static var screenSignoutPreferenceItemSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_preference_item_spiral") }
  /// If you sign out now, this device stays in your account's list of devices. You can remove it there later, or stay signed in and try again when you're online.
  internal static var screenSignoutServerUnreachableContentSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_server_unreachable_content_spiral") }
  /// If this is your only device, you'll need your recovery key to restore your encrypted chats.
  internal static var screenSignoutServerUnreachableOnlyDeviceSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_server_unreachable_only_device_spiral") }
  /// Sign out anyway
  internal static var screenSignoutServerUnreachableSubmitSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_server_unreachable_submit_spiral") }
  /// Can't reach the server
  internal static var screenSignoutServerUnreachableTitleSpiral: String { return UntranslatedL10n.tr("Untranslated", "screen_signout_server_unreachable_title_spiral") }
  /// This invitation is no longer valid. Ask for a new one.
  internal static var screenStartInvitationExpired: String { return UntranslatedL10n.tr("Untranslated", "screen_start_invitation_expired") }
  /// There is no such invitation.
  internal static var screenStartInvitationUnknown: String { return UntranslatedL10n.tr("Untranslated", "screen_start_invitation_unknown") }
  /// Everyone this invite allowed has already joined. Ask another person in Spiral for an invite.
  internal static var screenStartInvitationUsedUp: String { return UntranslatedL10n.tr("Untranslated", "screen_start_invitation_used_up") }
  /// You were invited to Spiral
  internal static var screenStartInvited: String { return UntranslatedL10n.tr("Untranslated", "screen_start_invited") }
  /// %1$@ invited you to Spiral
  internal static func screenStartInvitedBy(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_start_invited_by", String(describing: p1))
  }
  /// Create an account and %1$@ will know you're here
  internal static func screenStartInvitedByHint(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_start_invited_by_hint", String(describing: p1))
  }
  /// Create an account to join.
  internal static var screenStartInvitedHint: String { return UntranslatedL10n.tr("Untranslated", "screen_start_invited_hint") }
  /// Sign in
  internal static var screenStartSignIn: String { return UntranslatedL10n.tr("Untranslated", "screen_start_sign_in") }
  /// Replies when you're busy, and asks you before every new step
  internal static var screenStartSlideAssistantSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_assistant_subtitle") }
  /// Your assistant, close at hand
  internal static var screenStartSlideAssistantTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_assistant_title") }
  /// Your assistant joins and translates live
  internal static var screenStartSlideCallsSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_calls_subtitle") }
  /// Calls with translation
  internal static var screenStartSlideCallsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_calls_title") }
  /// Games and tools, with nothing to install
  internal static var screenStartSlideGamesSubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_games_subtitle") }
  /// Play together right in the chat
  internal static var screenStartSlideGamesTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_games_title") }
  /// End-to-end encryption. No phone number needed, and your assistant only with your permission
  internal static var screenStartSlidePrivacySubtitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_privacy_subtitle") }
  /// Your conversations are yours
  internal static var screenStartSlidePrivacyTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_start_slide_privacy_title") }
  /// Only the agent's owner can change or turn off this tool.
  internal static var screenToolDetailFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_detail_footer") }
  /// When
  internal static var screenToolDetailWhen: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_detail_when") }
  /// Your messages
  internal static var screenToolDetailYourMessages: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_detail_your_messages") }
  /// Not processed
  internal static var screenToolDetailYourMessagesNotProcessed: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_detail_your_messages_not_processed") }
  /// Processed
  internal static var screenToolDetailYourMessagesProcessed: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_detail_your_messages_processed") }
  /// Couldn't check
  internal static var screenToolDetailYourMessagesUnknown: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_detail_your_messages_unknown") }
  /// The team went through the report and will send it by Friday.
  internal static var screenToolExampleCallSummary: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_call_summary") }
  /// Anna: check the figures
  internal static var screenToolExampleCallSummaryActionItem: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_call_summary_action_item") }
  /// Action items
  internal static var screenToolExampleCallSummaryActionItemsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_call_summary_action_items_title") }
  /// Send the report by Friday
  internal static var screenToolExampleCallSummaryDecision: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_call_summary_decision") }
  /// Decisions
  internal static var screenToolExampleCallSummaryDecisionsTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_call_summary_decisions_title") }
  /// I'm sending the report tomorrow.
  internal static var screenToolExampleCorrected: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_corrected") }
  /// To do: send the report by Friday.
  internal static var screenToolExampleCustom: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_custom") }
  /// Hello, how are you?
  internal static var screenToolExampleGreeting: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_greeting") }
  /// Example instruction: make it more polite
  internal static var screenToolExampleInstructionPolite: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_instruction_polite") }
  /// Example instruction: turn it into a to-do
  internal static var screenToolExampleInstructionTodo: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_instruction_todo") }
  /// Could you send me the report by Friday? I need it for the meeting.
  internal static var screenToolExampleMessage: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_message") }
  /// I would be grateful to receive the report by Friday.
  internal static var screenToolExampleRephrased: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_rephrased") }
  /// Please send the report by Friday.
  internal static var screenToolExampleSimplified: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_simplified") }
  /// The report is needed by Friday.
  internal static var screenToolExampleSummary: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_summary") }
  /// Im sending teh report tommorow
  internal static var screenToolExampleTypos: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_example_typos") }
  /// Add (%1$d)
  internal static func screenToolMemberPickerConfirmCount(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "screen_tool_member_picker_confirm_count", p1)
  }
  /// No people to choose from.
  internal static var screenToolMemberPickerEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_member_picker_empty") }
  /// In this chat
  internal static var screenToolMemberPickerSectionTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_member_picker_section_title") }
  /// Choose people
  internal static var screenToolMemberPickerTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_tool_member_picker_title") }
  /// Ongoing
  internal static var screenYourDataCallOngoing: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_call_ongoing") }
  /// A room you're not in
  internal static var screenYourDataCallUnknownRoom: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_call_unknown_room") }
  /// No calls with your assistants yet.
  internal static var screenYourDataCallsEmpty: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_calls_empty") }
  /// Export one call: its transcript, its summary and its consent log.
  internal static var screenYourDataCallsFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_calls_footer") }
  /// Couldn't load your calls
  internal static var screenYourDataCallsLoadFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_calls_load_failed") }
  /// Calls with your assistants
  internal static var screenYourDataCallsSection: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_calls_section") }
  /// Export my data
  internal static var screenYourDataExportAccount: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_export_account") }
  /// A file with what Spiral keeps about your account: your assistants, their settings and what they remember, their contacts, outreach and room tools, your calls with them (transcripts and summaries), approvals, invitations, sign-in phrase changes and your privacy requests. Your messages are in your chats, not in this file.
  internal static var screenYourDataExportAccountFooter: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_export_account_footer") }
  /// Couldn't export your data. Try again.
  internal static var screenYourDataExportFailed: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_export_failed") }
  /// To erase what your assistants know about someone, open their profile.
  internal static var screenYourDataMemoryDescription: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_memory_description") }
  /// What your assistants know about people
  internal static var screenYourDataMemoryTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_memory_title") }
  /// Your data
  internal static var screenYourDataTitle: String { return UntranslatedL10n.tr("Untranslated", "screen_your_data_title") }
  /// From %1$@
  internal static func spiralAppCardLineBy(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "spiral_app_card_line_by", String(describing: p1))
  }
  /// Update the app to open it
  internal static var spiralAppNeedsUpdate: String { return UntranslatedL10n.tr("Untranslated", "spiral_app_needs_update") }
  /// Interactive
  internal static var spiralAppNotRunning: String { return UntranslatedL10n.tr("Untranslated", "spiral_app_not_running") }
  /// Open full screen
  internal static var spiralAppOpenFullScreen: String { return UntranslatedL10n.tr("Untranslated", "spiral_app_open_full_screen") }
  /// Never enter a password or a code here.
  internal static var spiralAppViewerBanner: String { return UntranslatedL10n.tr("Untranslated", "spiral_app_viewer_banner") }
  /// Interactive post
  internal static var spiralAppViewerSubtitle: String { return UntranslatedL10n.tr("Untranslated", "spiral_app_viewer_subtitle") }
  /// %1$@ changed %2$@
  internal static func stateEventSpiralToolChanged(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_changed", String(describing: p1), String(describing: p2))
  }
  /// You changed %1$@
  internal static func stateEventSpiralToolChangedByYou(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_changed_by_you", String(describing: p1))
  }
  /// %1$@ changed Translate: %2$@ → %3$@
  internal static func stateEventSpiralToolLanguageChanged(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_language_changed", String(describing: p1), String(describing: p2), String(describing: p3))
  }
  /// You changed Translate: %1$@ → %2$@
  internal static func stateEventSpiralToolLanguageChangedByYou(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_language_changed_by_you", String(describing: p1), String(describing: p2))
  }
  /// %1$@ turned off %2$@
  internal static func stateEventSpiralToolOff(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_off", String(describing: p1), String(describing: p2))
  }
  /// %1$@ was turned off for %2$@
  internal static func stateEventSpiralToolOffBySystem(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_off_by_system", String(describing: p1), String(describing: p2))
  }
  /// You turned off %1$@
  internal static func stateEventSpiralToolOffByYou(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_off_by_you", String(describing: p1))
  }
  /// %1$@ turned on %2$@
  internal static func stateEventSpiralToolOn(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_on", String(describing: p1), String(describing: p2))
  }
  /// You turned on %1$@
  internal static func stateEventSpiralToolOnByYou(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tool_on_by_you", String(describing: p1))
  }
  /// %1$@: %2$@
  internal static func stateEventSpiralToolsActive(_ p1: Any, _ p2: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tools_active", String(describing: p1), String(describing: p2))
  }
  /// %1$@ turned all tools off
  internal static func stateEventSpiralToolsOff(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tools_off", String(describing: p1))
  }
  /// %1$@ updated agent tools
  internal static func stateEventSpiralToolsUpdated(_ p1: Any) -> String {
    return UntranslatedL10n.tr("Untranslated", "state_event_spiral_tools_updated", String(describing: p1))
  }
  /// Untranslated
  internal static var untranslated: String { return UntranslatedL10n.tr("Untranslated", "untranslated") }
  /// Plural format key: "%#@VARIABLE@"
  internal static func untranslatedPlural(_ p1: Int) -> String {
    return UntranslatedL10n.tr("Untranslated", "untranslated_plural", p1)
  }
}
// swiftlint:enable explicit_type_interface function_parameter_count identifier_name line_length
// swiftlint:enable nesting type_body_length type_name vertical_whitespace_opening_braces

// MARK: - Implementation Details

// AGENT-PLATFORM: the fork ships its own translations of the Untranslated
// table (there is no Localazy round-trip for a fork), so resolve through the
// user's preferred languages exactly like L10n.tr, falling back to en for
// keys a locale doesn't carry. `nonisolated` keeps parity with upstream's
// Swift 6.2 default-MainActor isolation change.
nonisolated extension UntranslatedL10n {
  static func tr(_ table: String, _ key: String, _ args: CVarArg...) -> String {
    // AGENT-PLATFORM (Brief 0083, question 359): the timeline's rows ask for their labels each time they're drawn.
    guard args.isEmpty else { return lookUp(table, key, args) }
    return Bundle.cachedTranslation(table: table, key: key) { lookUp(table, key, args) }
  }

  private static func lookUp(_ table: String, _ key: String, _ args: [CVarArg]) -> String {
    // Use preferredLocalizations to get a language that is in the bundle and the user's preferred list of languages.
    let languages = Bundle.overrideLocalizations ?? Bundle.app.preferredLocalizations

    for language in languages {
      if let translation = trIn(language, table, key, args) {
        return translation
      }
    }
    return trIn("en", table, key, args) ?? key
  }

  private static func trIn(_ language: String, _ table: String, _ key: String, _ args: [CVarArg]) -> String? {
    guard let bundle = Bundle.lprojBundle(for: language) else { return nil }
    let format = NSLocalizedString(key, tableName: table, bundle: bundle, comment: "")
    let translation = String(format: format, locale: Locale(identifier: language), arguments: args)
    guard translation != key,
          translation != "\(key) \(key)" // Handle double pseudo for tests
      else {
        return nil
      }
    return translation
  }
}

// swiftlint:enable all
