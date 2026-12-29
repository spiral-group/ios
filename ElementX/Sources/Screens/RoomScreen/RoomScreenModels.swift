//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import OrderedCollections

enum RoomScreenViewModelAction: Equatable {
    case focusEvent(eventID: String)
    case displayThread(threadRootEventID: String, focussedEventID: String)
    case displayPinnedEventsTimeline
    case displayRoomDetails
    case displayCall(isVoiceCall: Bool)
    case removeComposerFocus
    case displayKnockRequests
    case displayRoom(roomID: String, via: [String])
    case displayMessageForwarding(MessageForwardingPayload)
    case stopLiveLocationSharing
    case displayLiveLocation
    // AGENT-PLATFORM: open the chat's tools (Brief 0036).
    case displayAgentTools
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): «Review» on the banner for a post's refused move.
    case displaySpiralMovesPausedReview(SpiralMovesPaused)
}

enum RoomScreenViewAction {
    case tappedPinnedEventsBanner
    case viewAllPins
    // AGENT-PLATFORM: user tapped the active-tools banner (Brief 0036).
    case tappedActiveToolsBanner
    case rotateActiveToolsBanner
    case displayRoomDetails
    case displayCall(isVoiceCall: Bool)
    case footerViewAction(RoomScreenFooterViewAction)
    case acceptKnock(eventID: String)
    case dismissKnockRequests
    case viewKnockRequests
    case displaySuccessorRoom
    case tappedOpenLiveLocation
    case tappedStopLiveLocation
}

struct RoomScreenViewState: BindableState {
    var roomTitle = ""
    var roomAvatar: RoomAvatar
    var dmRecipientDetails = RoomHeaderView.DMRecipientDetails()
    // AGENT-PLATFORM (Brief 0083, question 392): a group's joined people, as on the room's page — the agents the
    // room's member hint names left out (1.0.4).
    // Nil in a DM, where the line is the person's status, and while the room doesn't know yet.
    var memberCount: Int?
    /// AGENT-PLATFORM (operator 2026-12-12): sync isn't live, so the header says «Connecting…» instead of presence or typing.
    var isConnecting = false
    /// The header's line under a group's name, which typing takes over the way it does a DM's status.
    var headerSubtitle: String? {
        memberCount.map(L10n.commonMemberCount)
    }

    var lastScrollDirection: ScrollDirection?
    // This is used to control the banner
    var pinnedEventsBannerState: PinnedEventsBannerState = .loading(numbersOfEvents: 0)
    var shouldShowPinnedEventsBanner: Bool {
        !pinnedEventsBannerState.isEmpty && lastScrollDirection != .top
    }

    // AGENT-PLATFORM (Brief 0044): the all-participant tools banner,
    // timeline-native (fed by com.spiral.tools events, per
    // ActiveToolsBannerState). Visible to every participant live. Like the
    // pinned-events banner, it hides once the user scrolls to the top of the
    // timeline (`lastScrollDirection == .top`) so it never obscures the
    // messages the user just scrolled up to read.
    var activeToolsBannerState: ActiveToolsBannerState = .loading
    var shouldShowActiveToolsBanner: Bool {
        !activeToolsBannerState.isEmpty && lastScrollDirection != .top
    }

    var isSharingLiveLocation = false
    
    var canSendMessage = true
    
    /// Whether or not starting a call is supported.
    var isCallingEnabled = true
    /// Whether or not calls are using the experimental native implementation.
    var isNativeCallingEnabled = false
    /// Whether or not the user is allowed to join calls in this room.
    var canJoinCall = false
    /// Whether or not this room currently has a call in progress to join: with nobody but oneself or an assistant left
    /// in it there is none (AGENT-PLATFORM 1.0.5, `RoomInfoProxyProtocol.hasCallToJoin`).
    var hasOngoingCall: Bool
    /// The ongoing call nature (audio or video), null if not advertised by the participants
    var activeRoomCallIntent: CallIntent?
    /// Whether or not the user is already part of a call in another room.
    var isParticipatingInOngoingCall = false
    var shouldShowCallButton: Bool {
        isCallingEnabled && !isParticipatingInOngoingCall // Hide the join call button when already in the call
    }
    
    /// Whether the current room is a DM
    var isDM: Bool
    // AGENT-PLATFORM (Brief 0063): native group voice call entry point.
    /// Voice is exposed in every non-DM room (ADR-0079 D3).
    var canStartGroupVoiceCall = false
    
    var isKnockableRoom = false
    var canAcceptKnocks = false
    var canDeclineKnocks = false
    var canBan = false
    var unseenKnockRequests: [KnockRequestInfo] = []
    var handledEventIDs: Set<String> = []
    
    var hasSuccessor: Bool
    
    var displayedKnockRequests: [KnockRequestInfo] {
        unseenKnockRequests.filter { !handledEventIDs.contains($0.eventID) }
    }
    
    var shouldSeeKnockRequests: Bool {
        isKnockableRoom &&
            !displayedKnockRequests.isEmpty &&
            (canAcceptKnocks || canDeclineKnocks || canBan)
    }
    
    /// The current history sharing state.
    var roomHistorySharingState: RoomHistorySharingState?
    
    var footerDetails: RoomScreenFooterViewDetails?
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): the last refused post move's banner, until it is closed or reviewed, or
    /// the room view closes. Shown over Element's identity banner, which comes back once it goes.
    var spiralMovesPaused: SpiralMovesPaused?
    
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): the one banner above the composer.
    var shownFooterDetails: RoomScreenFooterViewDetails? {
        spiralMovesPaused.map { .spiralMovesPaused($0) } ?? footerDetails
    }
    
    var bindings = RoomScreenViewStateBindings()
}

struct RoomScreenViewStateBindings {
    /// The view model used to present a QuickLook media preview.
    var mediaPreviewViewModel: TimelineMediaPreviewViewModel?
    var alertInfo: AlertInfo<RoomScreenAlertType>?
}

enum RoomScreenAlertType {
    case unknown
}

enum RoomScreenFooterViewAction {
    case resolvePinViolation(userID: String)
    case resolveVerificationViolation(userID: String)
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): the banner for a post's refused move.
    case reviewSpiralMovesPaused
    case closeSpiralMovesPaused
}

enum RoomScreenFooterViewDetails {
    case pinViolation(member: RoomMemberProxyProtocol, learnMoreURL: URL)
    case verificationViolation(member: RoomMemberProxyProtocol, learnMoreURL: URL)
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): a post's move refused for a security change.
    case spiralMovesPaused(SpiralMovesPaused)
}

enum PinnedEventsBannerState: Equatable {
    case loading(numbersOfEvents: Int)
    case loaded(state: PinnedEventsState)
    
    var isEmpty: Bool {
        switch self {
        case .loaded(let state):
            return state.pinnedEventContents.isEmpty
        case .loading(let numberOfEvents):
            return numberOfEvents == 0
        }
    }
    
    var isLoading: Bool {
        switch self {
        case .loading:
            return true
        default:
            return false
        }
    }
    
    var selectedPinnedEventID: String? {
        switch self {
        case .loaded(let state):
            return state.selectedPinnedEventID
        default:
            return nil
        }
    }
    
    var count: Int {
        switch self {
        case .loaded(let state):
            return state.pinnedEventContents.count
        case .loading(let numberOfEvents):
            return numberOfEvents
        }
    }
    
    var selectedPinnedIndex: Int {
        switch self {
        case .loaded(let state):
            return state.selectedPinnedIndex
        case .loading(let numbersOfEvents):
            // We always want the index to be the last one when loading, since is the default one.
            return numbersOfEvents - 1
        }
    }
    
    var displayedMessage: AttributedString {
        switch self {
        case .loading:
            return AttributedString(L10n.screenRoomPinnedBannerLoadingDescription)
        case .loaded(let state):
            return state.selectedPinnedContent
        }
    }
    
    var bannerIndicatorDescription: AttributedString {
        let index = selectedPinnedIndex + 1
        let boldPlaceholder = "{bold}"
        var finalString = AttributedString(L10n.screenRoomPinnedBannerIndicatorDescription(boldPlaceholder))
        var boldString = AttributedString(L10n.screenRoomPinnedBannerIndicator(index, count))
        boldString.bold()
        finalString.replace(boldPlaceholder, with: boldString)
        return finalString
    }
    
    mutating func previousPin() {
        switch self {
        case .loaded(var state):
            state.previousPin()
            self = .loaded(state: state)
        default:
            break
        }
    }
    
    mutating func setPinnedEventContents(_ pinnedEventContents: OrderedDictionary<String, AttributedString>) {
        switch self {
        case .loading:
            // The default selected event should always be the last one.
            self = .loaded(state: .init(pinnedEventContents: pinnedEventContents, selectedPinnedEventID: pinnedEventContents.keys.last))
        case .loaded(var state):
            state.pinnedEventContents = pinnedEventContents
            self = .loaded(state: state)
        }
    }
    
    /// Note that if we are setting this value, this is definitely sent from the pinned events timeline
    /// so we can assume that the pinned events timeline is already loaded and we only need to set the
    /// selection for the loaded state
    mutating func setSelectedPinnedEventID(_ eventID: String) {
        switch self {
        case .loaded(var state):
            state.selectedPinnedEventID = eventID
            self = .loaded(state: state)
        case .loading:
            break
        }
    }
}

struct PinnedEventsState: Equatable {
    var pinnedEventContents: OrderedDictionary<String, AttributedString> = [:] {
        didSet {
            if selectedPinnedEventID == nil, !pinnedEventContents.keys.isEmpty {
                // The default selected event should always be the last one.
                selectedPinnedEventID = pinnedEventContents.keys.last
            } else if pinnedEventContents.isEmpty {
                selectedPinnedEventID = nil
            } else if let selectedPinnedEventID, !pinnedEventContents.keys.set.contains(selectedPinnedEventID) {
                self.selectedPinnedEventID = pinnedEventContents.keys.last
            }
        }
    }
    
    var selectedPinnedEventID: String?
    
    var selectedPinnedIndex: Int {
        let defaultValue = pinnedEventContents.isEmpty ? 0 : pinnedEventContents.count - 1
        guard let selectedPinnedEventID else {
            return defaultValue
        }
        return pinnedEventContents.keys.firstIndex(of: selectedPinnedEventID) ?? defaultValue
    }
    
    var selectedPinnedContent: AttributedString {
        var content = AttributedString(" ")
        if let selectedPinnedEventID,
           let pinnedEventContent = pinnedEventContents[selectedPinnedEventID] {
            content = pinnedEventContent
        }
        content.font = .compound.bodyMD
        content.link = nil
        return content
    }
    
    mutating func previousPin() {
        guard !pinnedEventContents.isEmpty else {
            return
        }
        let currentIndex = selectedPinnedIndex
        let nextIndex = currentIndex - 1
        if nextIndex == -1 {
            selectedPinnedEventID = pinnedEventContents.keys.last
        } else {
            selectedPinnedEventID = pinnedEventContents.keys[nextIndex % pinnedEventContents.count]
        }
    }
}
