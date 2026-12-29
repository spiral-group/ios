//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import IntentsUI
import MatrixRustSDK
import UIKit

class TimelineController: TimelineControllerProtocol {
    private let roomProxy: JoinedRoomProxyProtocol
    private let liveTimeline: TimelineProxyProtocol
    private let liveTimelineItemProvider: TimelineItemProviderProtocol
    private let timelineItemFactory: RoomTimelineItemFactoryProtocol
    private let mediaProvider: MediaProviderProtocol
    private let userSettings: UserSettings
    
    let callbacks = PassthroughSubject<TimelineControllerCallback, Never>()
    
    private var activeTimeline: TimelineProxyProtocol
    private var activeTimelineItemProvider: TimelineItemProviderProtocol {
        didSet {
            configureActiveTimelineItemProvider()
        }
    }
    
    private(set) var timelineItems = [RoomTimelineItemProtocol]()
    private(set) var readProgress = TimelineReadProgress() // AGENT-PLATFORM (Brief 0083, question 357)
    private(set) var notTranslatedEventIDs = Set<String>() // AGENT-PLATFORM (1.0.4, lane AU)
    /// AGENT-PLATFORM (1.0.4, lane AU): what the «Not translated» scans read from events' raw JSON so far, by event ID.
    private var knownSkippedEvents = [String: SpiralSkippedTranslation.KnownEvent]()
    /// AGENT-PLATFORM (1.0.5, own ring): one timer per visible call tile whose answer turns when its ring stops,
    /// with the window it waits for.
    private var ringTimers = [TimelineItemIdentifier.UniqueID: (ringsUntil: Date, task: Task<Void, Never>)]()
    private var visibleItemIDs = Set<TimelineItemIdentifier.UniqueID>()
    private let ringStoppedSubject = PassthroughSubject<Void, Never>()
    private let sleepUntil: (Date) async -> Void
    
    private(set) var paginationState: TimelinePaginationState = .initial {
        didSet {
            callbacks.send(.paginationState(paginationState))
        }
    }
    
    var roomID: String {
        roomProxy.id
    }
    
    var timelineKind: TimelineKind {
        activeTimelineItemProvider.kind
    }
    
    let allowedGalleryItemTypes: [TimelineAllowedGalleryItemType]?
    
    init(roomProxy: JoinedRoomProxyProtocol,
         timelineProxy: TimelineProxyProtocol,
         initialFocussedEventID: String?,
         timelineItemFactory: RoomTimelineItemFactoryProtocol,
         mediaProvider: MediaProviderProtocol,
         userSettings: UserSettings,
         allowedGalleryItemTypes: [TimelineAllowedGalleryItemType]? = nil,
         sleepUntil: @escaping (Date) async -> Void = TimelineController.sleep(until:)) { // AGENT-PLATFORM (1.0.5, own ring)
        self.allowedGalleryItemTypes = allowedGalleryItemTypes
        self.sleepUntil = sleepUntil
        self.roomProxy = roomProxy
        liveTimeline = timelineProxy
        liveTimelineItemProvider = timelineProxy.timelineItemProvider
        self.timelineItemFactory = timelineItemFactory
        self.mediaProvider = mediaProvider
        self.userSettings = userSettings
        
        activeTimeline = timelineProxy
        activeTimelineItemProvider = liveTimelineItemProvider
        
        // No need for a detached timeline when the live one has already loaded the event.
        guard let initialFocussedEventID, !liveTimelineItemProvider.containsEvent(initialFocussedEventID) else {
            configureActiveTimelineItemProvider()
            return
        }
        
        Task {
            paginationState = TimelinePaginationState(backward: .paginating, forward: .paginating)
            
            switch await focusOnEvent(initialFocussedEventID, timelineSize: 100) {
            case .success:
                break
            case .failure:
                // Setup the live timeline as a fallback.
                configureActiveTimelineItemProvider()
            }
        }
    }
    
    isolated deinit {
        cancelRingTimers() // AGENT-PLATFORM (1.0.5, own ring)
    }
    
    func focusOnEvent(_ eventID: String, timelineSize: UInt16) async -> Result<Void, TimelineControllerError> {
        switch await roomProxy.timelineFocusedOnEvent(eventID: eventID, numberOfEvents: timelineSize) {
        case .success(let timeline):
            await timeline.subscribeForUpdates()
            activeTimeline = timeline
            activeTimelineItemProvider = timeline.timelineItemProvider
            return .success(())
        case .failure(let error):
            if case .eventNotFound = error {
                return .failure(.eventNotFound)
            } else {
                return .failure(.generic)
            }
        }
    }
    
    func focusLive() {
        activeTimeline = liveTimeline
        activeTimelineItemProvider = liveTimelineItemProvider
    }
    
    func paginateBackwards(requestSize: UInt16) async -> Result<Void, TimelineControllerError> {
        MXLog.info("Started back pagination request")
        switch await activeTimeline.paginateBackwards(requestSize: requestSize) {
        case .success:
            MXLog.info("Finished back pagination request")
            return .success(())
        case .failure(let error):
            MXLog.error("Failed back pagination request with error: \(error)")
            return .failure(.generic)
        }
    }
    
    func paginateForwards(requestSize: UInt16) async -> Result<Void, TimelineControllerError> {
        MXLog.info("Started forward pagination request")
        switch await activeTimeline.paginateForwards(requestSize: requestSize) {
        case .success:
            MXLog.info("Finished forward pagination request")
            return .success(())
        case .failure(let error):
            MXLog.error("Failed forward pagination request with error: \(error)")
            return .failure(.generic)
        }
    }
    
    func sendReadReceipt(for itemID: TimelineItemIdentifier) async {
        let receiptType: MatrixRustSDK.ReceiptType = userSettings.account.sharePresence ? .read : .readPrivate
        
        guard let eventID = itemID.eventID else {
            return
        }
        
        // AGENT-PLATFORM (§ 5.73): the newest item of the live timeline read
        // means the room is read to its END, hidden events included. A game's
        // move is hidden and may carry a mention; a receipt on the post before
        // it left the room's «@» there for good. The SDK's `markAsRead`
        // receipts the latest event whether or not it is shown.
        if Self.readsToTheEnd(itemID, in: timelineItems, kind: timelineKind) {
            _ = await activeTimeline.markAsRead(receiptType: receiptType)
            return
        }
        
        _ = await activeTimeline.sendReadReceipt(for: eventID, type: receiptType)
    }
    
    /// Whether reading `itemID` reads the whole room: it is the newest event
    /// of a live timeline — not a thread, not a timeline focused on the past.
    static func readsToTheEnd(_ itemID: TimelineItemIdentifier,
                              in items: [RoomTimelineItemProtocol],
                              kind: TimelineKind) -> Bool {
        guard kind == .live, itemID.eventID != nil else { return false }
        return items.last { $0.id.eventID != nil }?.id == itemID
    }
    
    var fullyReadEventID: String? {
        activeTimeline.fullyReadEventID
    }
    
    func processItemAppearance(_ itemID: TimelineItemIdentifier) async {
        visibleItemIDs.insert(itemID.uniqueID) // AGENT-PLATFORM (1.0.5, own ring)
        refreshRingTimers()
        
        guard let timelineItem = timelineItems.firstUsingStableID(itemID) else {
            return
        }
        
        if let messageTimelineItem = timelineItem as? EventBasedMessageTimelineItemProtocol {
            fetchEventDetails(for: messageTimelineItem,
                              refetchOnError: true,
                              activeTimeline: activeTimeline)
        }
    }
    
    func processItemDisappearance(_ itemID: TimelineItemIdentifier) {
        visibleItemIDs.remove(itemID.uniqueID) // AGENT-PLATFORM (1.0.5, own ring)
        ringTimers.removeValue(forKey: itemID.uniqueID)?.task.cancel()
    }
    
    // AGENT-PLATFORM (1.0.5, own ring): my own ring reads as ringing until it stops, which no event says, so the
    // timeline reads its tile again once then. Run when a tile appears and after every build: a visible tile can
    // gain a window, or a later one (its remote echo's replaces its local echo's). Rust still rings in the window's
    // last millisecond, so the read waits one more.
    private func refreshRingTimers() {
        let windows = timelineItems.reduce(into: [TimelineItemIdentifier.UniqueID: Date]()) { windows, item in
            if let ringsUntil = (item as? CallNotificationRoomTimelineItem)?.ringsUntil {
                windows[item.id.uniqueID] = ringsUntil
            }
        }
        for (uniqueID, ringsUntil) in windows where visibleItemIDs.contains(uniqueID) && ringTimers[uniqueID]?.ringsUntil != ringsUntil {
            ringTimers[uniqueID]?.task.cancel()
            let task = Task { [weak self, sleepUntil] in
                await sleepUntil(ringsUntil.addingTimeInterval(0.001))
                guard !Task.isCancelled else { return }
                self?.ringStoppedSubject.send()
            }
            ringTimers[uniqueID] = (ringsUntil, task)
        }
    }
    
    private func cancelRingTimers() {
        ringTimers.values.forEach { $0.task.cancel() }
        ringTimers.removeAll()
    }
    
    nonisolated static func sleep(until date: Date) async {
        let wait = date.timeIntervalSinceNow
        guard wait > 0 else { return }
        try? await Task.sleep(for: .seconds(wait))
    }
    
    func toggleReaction(_ reaction: String, to eventOrTransactionID: TimelineItemIdentifier.EventOrTransactionID) async {
        MXLog.info("Toggle reaction \(reaction) to \(eventOrTransactionID)")
        
        switch await activeTimeline.toggleReaction(reaction, to: eventOrTransactionID) {
        case .success:
            MXLog.info("Finished toggling reaction")
        case .failure(let error):
            MXLog.error("Failed toggling reaction with error: \(error)")
        }
    }
    
    func edit(_ eventOrTransactionID: TimelineItemIdentifier.EventOrTransactionID,
              message: String,
              html: String?,
              intentionalMentions: IntentionalMentions) async {
        MXLog.info("Edit message in \(roomID)")
        MXLog.info("Editing timeline item: \(eventOrTransactionID)")
        
        let messageContent = activeTimeline.buildMessageContentFor(message,
                                                                   html: html,
                                                                   intentionalMentions: intentionalMentions.toRustMentions())
        
        switch await activeTimeline.edit(eventOrTransactionID, newContent: .roomMessage(content: messageContent)) {
        case .success:
            MXLog.info("Finished editing message by event")
            callbacks.send(.messageSentOrEdited)
        case let .failure(error):
            MXLog.error("Failed editing message by event with error: \(error)")
        }
    }
    
    func editCaption(_ eventOrTransactionID: TimelineItemIdentifier.EventOrTransactionID,
                     message: String,
                     html: String?,
                     intentionalMentions: IntentionalMentions) async {
        MXLog.info("Editing timeline item caption: \(eventOrTransactionID) in \(roomID)")
        
        // When formattedCaption is nil, caption will be parsed as markdown and generate the HTML for us.
        let newContent = createCaptionEdit(caption: message,
                                           formattedCaption: html.map { .init(format: .html, body: $0) },
                                           mentions: intentionalMentions.toRustMentions())
        switch await activeTimeline.edit(eventOrTransactionID, newContent: newContent) {
        case .success:
            callbacks.send(.messageSentOrEdited)
            MXLog.info("Finished editing caption")
        case let .failure(error):
            MXLog.error("Failed editing caption with error: \(error)")
        }
    }
    
    func removeCaption(_ eventOrTransactionID: TimelineItemIdentifier.EventOrTransactionID) async {
        // Set a `nil` caption to remove it from the event.
        let newContent = createCaptionEdit(caption: nil, formattedCaption: nil, mentions: nil)
        switch await activeTimeline.edit(eventOrTransactionID, newContent: newContent) {
        case .success:
            MXLog.info("Finished removing caption.")
        case let .failure(error):
            MXLog.error("Failed removing caption with error: \(error)")
        }
    }
    
    func redact(_ eventOrTransactionID: TimelineItemIdentifier.EventOrTransactionID, reason: String?) async {
        MXLog.info("Send redaction in \(roomID)")
        
        switch await activeTimeline.redact(eventOrTransactionID, reason: reason) {
        case .success:
            MXLog.info("Finished redacting message")
        case .failure(let error):
            MXLog.error("Failed redacting message with error: \(error)")
        }
    }
    
    func pin(eventID: String) async {
        MXLog.info("Pinning event \(eventID) in \(roomID)")
        
        switch await activeTimeline.pin(eventID: eventID) {
        case .success(let value):
            if value {
                MXLog.info("Finished pinning event \(eventID)")
            } else {
                MXLog.error("Failed pinning event \(eventID) because is already pinned")
            }
        case .failure(let error):
            MXLog.error("Failed pinning event \(eventID) with error: \(error)")
        }
    }
    
    func unpin(eventID: String) async {
        MXLog.info("Unpinning event \(eventID) in \(roomID)")
        
        switch await activeTimeline.unpin(eventID: eventID) {
        case .success(let value):
            if value {
                MXLog.info("Finished unpinning event \(eventID)")
            } else {
                MXLog.error("Failed unpinning event \(eventID) because is not pinned")
            }
        case .failure(let error):
            MXLog.error("Failed unpinning event \(eventID) with error: \(error)")
        }
    }
    
    func messageEventContent(for timelineItemID: TimelineItemIdentifier) async -> RoomMessageEventContentWithoutRelation? {
        await activeTimeline.messageEventContent(for: timelineItemID)
    }
    
    /// Handle this parallel to the timeline items so we're not forced
    /// to bundle the Rust side objects within them
    func debugInfo(for itemID: TimelineItemIdentifier) -> TimelineItemDebugInfo {
        for timelineItemProxy in activeTimelineItemProvider.itemProxies {
            switch timelineItemProxy {
            case .event(let item):
                if item.id == itemID {
                    return item.debugInfo(roomID: roomID)
                }
            default:
                continue
            }
        }
        
        return .init(roomID: roomID, eventID: itemID.eventID, model: "Unknown item", originalJSON: nil, latestEditJSON: nil)
    }
    
    func sendHandle(for itemID: TimelineItemIdentifier) -> SendHandleProxy? {
        for timelineItemProxy in activeTimelineItemProvider.itemProxies {
            switch timelineItemProxy {
            case .event(let item):
                if item.id == itemID {
                    return item.sendHandle.map { .init(itemID: itemID, underlyingHandle: $0) }
                }
            default:
                continue
            }
        }
        
        return nil
    }
    
    func pendingSendTarget(for itemID: TimelineItemIdentifier) -> SendTarget? {
        for timelineItemProxy in activeTimelineItemProvider.itemProxies {
            switch timelineItemProxy {
            case .event(let item):
                if item.id == itemID {
                    return item.pendingSend?.target
                }
            default:
                continue
            }
        }
        
        return nil
    }
    
    // AGENT-PLATFORM (1.0.5): answers whether there was something to send again, or why not (was no result), so the
    // resolve sheet and the alert can say when a retry failed.
    @discardableResult
    func retrySend(_ itemID: TimelineItemIdentifier, target: SendTarget) async -> Result<Bool, TimelineControllerError> {
        guard let eventOrTransactionID = itemID.eventOrTransactionID else {
            MXLog.error("Cannot retry sending on \(itemID).")
            return .failure(.eventNotFound) // AGENT-PLATFORM (1.0.5): was a bare return
        }
        
        MXLog.info("Retry \(target) send in \(roomID)")
        
        switch await activeTimeline.retrySend(eventOrTransactionID, target: target) {
        case .success(let hadPendingSend):
            MXLog.info("Finished retrying send, had one pending: \(hadPendingSend)")
            return .success(hadPendingSend)
        case .failure(let error):
            MXLog.error("Failed retrying send with error: \(error)")
            return .failure(.timelineProxyError(error))
        }
    }
    
    // AGENT-PLATFORM (1.0.5): answers whether there was something to remove, or why not (was no result), so Discard
    // on the resolve sheet and Remove on the alert can say when it failed.
    @discardableResult
    func abortSend(_ itemID: TimelineItemIdentifier, target: SendTarget) async -> Result<Bool, TimelineControllerError> {
        guard let eventOrTransactionID = itemID.eventOrTransactionID else {
            MXLog.error("Cannot abort sending on \(itemID).")
            return .failure(.eventNotFound) // AGENT-PLATFORM (1.0.5): was a bare return
        }
        
        MXLog.info("Abort \(target) send in \(roomID)")
        
        switch await activeTimeline.abortSend(eventOrTransactionID, target: target) {
        case .success(let hadPendingSend):
            MXLog.info("Finished aborting send, had one pending: \(hadPendingSend)")
            return .success(hadPendingSend)
        case .failure(let error):
            MXLog.error("Failed aborting send with error: \(error)")
            return .failure(.timelineProxyError(error))
        }
    }
    
    // MARK: - Sending
    
    func sendMessage(_ message: String,
                     html: String?,
                     inReplyToEventID: String?,
                     intentionalMentions: IntentionalMentions) async {
        MXLog.info("Send message in \(roomID)")
        
        switch await activeTimeline.sendMessage(message,
                                                html: html,
                                                inReplyToEventID: inReplyToEventID,
                                                intentionalMentions: intentionalMentions) {
        case .success:
            MXLog.info("Finished sending message")
            callbacks.send(.messageSentOrEdited)
            await donateSendMessageIntent()
        case .failure(let error):
            MXLog.error("Failed sending message with error: \(error)")
        }
    }
    
    func sendMedia(_ mediaInfos: [MediaInfo],
                   caption: String?,
                   galleryEnabled: Bool) async -> Result<Int, TimelineProxyError> {
        let result = await activeTimeline.sendMedia(mediaInfos, caption: caption, galleryEnabled: galleryEnabled)
        
        if case .success = result {
            callbacks.send(.messageSentOrEdited)
        }
        
        return result
    }
    
    func sendLocation(body: String,
                      geoURI: GeoURI,
                      description: String?,
                      zoomLevel: UInt8?,
                      assetType: AssetType?) async -> Result<Void, TimelineControllerError> {
        switch await activeTimeline.sendLocation(body: body, geoURI: geoURI, description: description, zoomLevel: zoomLevel, assetType: assetType).mapError(TimelineControllerError.timelineProxyError) {
        case .success:
            callbacks.send(.messageSentOrEdited)
            return .success(())
        case .failure(let error):
            return .failure(error)
        }
    }
    
    func sendVoiceMessage(url: URL,
                          audioInfo: MatrixRustSDK.AudioInfo,
                          waveform: [Float],
                          inReplyToEventID: String?,
                          requestHandle: @MainActor (SendAttachmentJoinHandleProtocol) -> Void) async -> Result<Void, TimelineControllerError> {
        switch await activeTimeline.sendVoiceMessage(url: url,
                                                     audioInfo: audioInfo,
                                                     waveform: waveform,
                                                     inReplyToEventID: inReplyToEventID,
                                                     requestHandle: requestHandle).mapError(TimelineControllerError.timelineProxyError) {
        case .success:
            callbacks.send(.messageSentOrEdited)
            return .success(())
        case .failure(let error):
            return .failure(error)
        }
    }
    
    // MARK: - Polls
    
    func sendSticker(_ image: ImagePack.Image) async -> Result<Void, TimelineControllerError> {
        switch await activeTimeline.sendSticker(image).mapError(TimelineControllerError.timelineProxyError) {
        case .success:
            callbacks.send(.messageSentOrEdited)
            return .success(())
        case .failure(let error):
            return .failure(error)
        }
    }
    
    func createPoll(question: String, answers: [String], maxSelections: Int, pollKind: Poll.Kind) async -> Result<Void, TimelineControllerError> {
        switch await activeTimeline.createPoll(question: question, answers: answers, maxSelections: maxSelections, pollKind: pollKind).mapError(TimelineControllerError.timelineProxyError) {
        case .success:
            callbacks.send(.messageSentOrEdited)
            return .success(())
        case .failure(let error):
            return .failure(error)
        }
    }
    
    func editPoll(original eventID: String, question: String, answers: [String], maxSelections: Int, pollKind: Poll.Kind) async -> Result<Void, TimelineControllerError> {
        await activeTimeline.editPoll(original: eventID, question: question, answers: answers, maxSelections: maxSelections, pollKind: pollKind).mapError(TimelineControllerError.timelineProxyError)
    }
    
    func sendPollResponse(pollStartID: String, answers: [String]) async -> Result<Void, SpiralDirectSendFailure> { // AGENT-PLATFORM (1.0.5)
        await activeTimeline.sendPollResponse(pollStartID: pollStartID, answers: answers)
    }
    
    func endPoll(pollStartID: String, text: String) async -> Result<Void, SpiralDirectSendFailure> { // AGENT-PLATFORM (1.0.5)
        await activeTimeline.endPoll(pollStartID: pollStartID, text: text)
    }
    
    // MARK: - Private
    
    /// The cancellable used to update the timeline items.
    private var updateTimelineItemsCancellable: AnyCancellable?
    private var fullyReadEventIDCancellable: AnyCancellable?
    /// The controller is switching the `activeTimelineItemProvider`.
    private var isSwitchingTimelines = false
    /// How long after a rebuild the next one waits.
    static let rebuildWindow: Duration = .milliseconds(50)
    
    /// Configures the controller to listen to `activeTimeline` for events.
    /// - Parameter clearExistingItems: Whether or not to clear any existing items before loading the timeline's contents.
    private func configureActiveTimelineItemProvider() {
        updateTimelineItemsCancellable = nil
        cancelRingTimers() // AGENT-PLATFORM (1.0.5, own ring): the new timeline's builds start their own.
        
        fullyReadEventIDCancellable = activeTimeline.fullyReadEventIDPublisher
            .prepend(activeTimeline.fullyReadEventID)
            .removeDuplicates()
            .sink { [weak self] eventID in
                self?.callbacks.send(.fullyReadEventID(eventID))
            }
        
        isSwitchingTimelines = true
        
        // Inform the world that the initial items are loading from the store
        paginationState = TimelinePaginationState(backward: .paginating, forward: .paginating)
        callbacks.send(.isLive(activeTimelineItemProvider.kind == liveTimelineItemProvider.kind))
        
        let contentSizeChangePublisher = NotificationCenter.default.publisher(for: UIContentSizeCategory.didChangeNotification)
        // AGENT-PLATFORM: items bake in `isDM`, which flips when an agent joins or
        // leaves the room (agents are service members, excluded from the DM/group
        // boundary). Without this the call tile keeps the stale group wording.
        let isDMChangePublisher = roomProxy.infoPublisher.map(\.isDM).removeDuplicates().dropFirst()
        // AGENT-PLATFORM (1.0.4, lane AU): «Not translated» trusts an agent's marker only while the agent is joined.
        let ownUserID = roomProxy.ownUserID
        let joinedAgentsChangePublisher = roomProxy.membersPublisher
            .map { Self.joinedAgentIDs(in: $0, ownUserID: ownUserID) }
            .removeDuplicates()
            .dropFirst()

        // AGENT-PLATFORM: every source only asks for a rebuild, and a build reads
        // the provider's state when it starts. Carrying snapshots through
        // `merge` + `.values` let a stale one (taken by a rebuild trigger while
        // the items were still loading) be built after a newer one, and the
        // newest never: a room opened just after its invite was accepted stayed
        // without the event the SDK had (dev E2E S04/S06). Keeping only the
        // newest request still guarantees one build after the last change.
        let provider = activeTimelineItemProvider
        // AGENT-PLATFORM (1.0.4, lane AU): a thread's or the pinned list's markers arrive in the room's timeline.
        let roomMarkersChangePublisher = roomEventsProvider(for: provider.kind)?.updatePublisher.map { _ in () }.eraseToAnyPublisher()
            ?? Empty().eraseToAnyPublisher()
        let (rebuildRequests, rebuildContinuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let rebuildSubscription = provider.updatePublisher.map { _ in () }
            .merge(with: contentSizeChangePublisher.map { _ in () }, isDMChangePublisher.map { _ in () }, joinedAgentsChangePublisher.map { _ in () })
            .merge(with: roomMarkersChangePublisher, ringStoppedSubject.eraseToAnyPublisher())
            .sink { rebuildContinuation.yield() }

        let updateTask = Task { [weak self] in
            for await _ in rebuildRequests {
                await self?.updateTimelineItems(itemProxies: provider.itemProxies, paginationState: provider.paginationState)
                // AGENT-PLATFORM (Brief 0083, question 359): a rebuild goes through every row, and the SDK can send several
                // batches a frame. So a lone update lands at once, and what follows it in a burst lands together.
                try? await Task.sleep(for: Self.rebuildWindow)
            }
        }

        updateTimelineItemsCancellable = AnyCancellable {
            rebuildSubscription.cancel()
            rebuildContinuation.finish()
            updateTask.cancel()
        }
    }
    
    private func updateTimelineItems(itemProxies: [TimelineItemProxy], paginationState: TimelinePaginationState) async {
        let signpost = TimelineSignposts.beginInterval("Build items", count: itemProxies.count) // AGENT-PLATFORM (Brief 0083, question 359)
        defer { TimelineSignposts.endInterval("Build items", signpost) }
        
        let isDM = roomProxy.infoPublisher.value.isDM
        let displayName = roomProxy.infoPublisher.value.displayName
        let hasPredecessor = roomProxy.predecessorRoom != nil
        let ownUserID = roomProxy.ownUserID
        // AGENT-PLATFORM (1.0.4, lane AU)
        let joinedAgentIDs = Self.joinedAgentIDs(in: roomProxy.membersPublisher.value, ownUserID: ownUserID)
        let roomEvents = roomEventsProvider(for: activeTimelineItemProvider.kind)?.itemProxies ?? []
        let skippedEventsSoFar = knownSkippedEvents
        
        let built = await Task.detached { [timelineItemFactory, activeTimeline] in
            var newTimelineItems = [RoomTimelineItemProtocol]()
            
            // AGENT-PLATFORM (1.0.4, lane AU): a «Not translated» marker is drawn under its message and has no row, so it
            // doesn't split a run of state changes into two folds either.
            let skippedTranslations = SpiralSkippedTranslation.scan(itemProxies,
                                                                    roomEvents: roomEvents,
                                                                    known: skippedEventsSoFar,
                                                                    joinedUserIDs: joinedAgentIDs,
                                                                    ownUserID: ownUserID)
            let rowProxies = skippedTranslations.markerIDs.isEmpty ? itemProxies : itemProxies.filter { itemProxy in
                guard case let .event(eventItem) = itemProxy else { return true }
                return !skippedTranslations.markerIDs.contains(eventItem.id.uniqueID)
            }
            let collapsibleChunks = rowProxies.groupBy { $0.isItemCollapsible }
            
            // AGENT-PLATFORM: the SDK puts its read marker before the first event from
            // someone else, counting events with no row here (`m.call.member`, sent by
            // every call). Show «New» only above a row from someone else. An agent's
            // echo of your own tool change is a row from you.
            var readMarkerIndex: Int?
            var isReadMarkerFollowed = false
            
            for collapsibleChunk in collapsibleChunks {
                var hasRowFromOthers = false
                let items = collapsibleChunk.compactMap { itemProxy -> RoomTimelineItemProtocol? in
                    let item = self.buildTimelineItem(for: itemProxy,
                                                      isDM: isDM,
                                                      hasPredecessor: hasPredecessor,
                                                      roomDisplayName: displayName,
                                                      timelineItemFactory: timelineItemFactory,
                                                      activeTimeline: activeTimeline)
                    if item != nil, case .event(let eventItem) = itemProxy, !eventItem.isOwn,
                       (item as? StateRoomTimelineItem)?.isAgentToolChangeByYou != true {
                        hasRowFromOthers = true
                    }
                    return item
                }
                
                if items.isEmpty {
                    continue
                }
                
                if readMarkerIndex != nil, hasRowFromOthers {
                    isReadMarkerFollowed = true
                }
                
                if items.count == 1, let timelineItem = items.first {
                    if timelineItem is ReadMarkerRoomTimelineItem {
                        readMarkerIndex = newTimelineItems.endIndex
                    }
                    
                    newTimelineItems.append(timelineItem)
                } else {
                    newTimelineItems.append(CollapsibleTimelineItem(items: items))
                }
            }
            
            if let readMarkerIndex, !isReadMarkerFollowed {
                newTimelineItems.remove(at: readMarkerIndex)
            }
            
            // AGENT-PLATFORM (1.0.4, lane AU): the SDK dates every event it has, a marker included, so a day whose only
            // events have no row would show a divider over nothing. A receipt on an event with no row, a marker
            // included, counts for every event before it: the read progress is built from every event, not the rows.
            return (timelineItems: Self.droppingDividersWithoutRows(InteractiveGeneratingRoomTimelineItem.droppingSuperseded(newTimelineItems)),
                    readProgress: TimelineReadProgress(events: itemProxies.compactMap(\.readProgressEvent), ownUserID: ownUserID),
                    notTranslatedEventIDs: skippedTranslations.notTranslatedEventIDs,
                    learntSkippedEvents: skippedTranslations.learnt)
        }.value
        
        // AGENT-PLATFORM: a build still running when the timeline was switched
        // holds the old timeline's items; the new timeline's loop builds its own.
        guard !Task.isCancelled else { return }
        
        let isNewTimeline = isSwitchingTimelines
        isSwitchingTimelines = false
        
        var newTimelineItems = built.timelineItems
        
        // Kept while idle too, so the indicator doesn't flash between pages until the start of the timeline.
        switch paginationState.backward {
        case .idle, .paginating:
            newTimelineItems.insert(PaginationIndicatorRoomTimelineItem(position: .start), at: 0)
        case .endReached:
            break
        }
        
        switch paginationState.forward {
        case .paginating:
            newTimelineItems.insert(PaginationIndicatorRoomTimelineItem(position: .end), at: newTimelineItems.count)
        case .idle, .endReached:
            break
        }
        
        timelineItems = newTimelineItems
        refreshRingTimers() // AGENT-PLATFORM (1.0.5, own ring)
        readProgress = built.readProgress
        notTranslatedEventIDs = built.notTranslatedEventIDs // AGENT-PLATFORM (1.0.4, lane AU)
        knownSkippedEvents.merge(built.learntSkippedEvents) { known, _ in known }
        
        callbacks.send(.updatedTimelineItems(timelineItems: newTimelineItems, isSwitchingTimelines: isNewTimeline))
        self.paginationState = paginationState
    }
    
    private nonisolated func buildTimelineItem(for itemProxy: TimelineItemProxy,
                                               isDM: Bool,
                                               hasPredecessor: Bool,
                                               roomDisplayName: String?,
                                               timelineItemFactory: RoomTimelineItemFactoryProtocol,
                                               activeTimeline: TimelineProxyProtocol) -> RoomTimelineItemProtocol? {
        switch itemProxy {
        case .event(let eventTimelineItem):
            let timelineItem = timelineItemFactory.buildTimelineItem(for: eventTimelineItem, isDM: isDM)
            
            if let messageTimelineItem = timelineItem as? EventBasedMessageTimelineItemProtocol {
                // Avoid fetching this over and over again as it changes states if it keeps failing to load
                // Errors will be handled again on appearance
                fetchEventDetails(for: messageTimelineItem,
                                  refetchOnError: false,
                                  activeTimeline: activeTimeline)
            }
            
            return timelineItem
        case .virtual(let virtualItem, let uniqueID):
            switch virtualItem {
            case .dateDivider(let timestamp):
                let date = Date(timeIntervalSince1970: TimeInterval(timestamp / 1000))
                return SeparatorRoomTimelineItem(id: .virtual(uniqueID: uniqueID), timestamp: date)
            case .readMarker:
                return ReadMarkerRoomTimelineItem(id: .virtual(uniqueID: uniqueID))
            case .timelineStart:
                // We always display the timeline start item, if there is a predecessor room.
                guard !hasPredecessor else {
                    return TimelineStartRoomTimelineItem(name: roomDisplayName)
                }
                // If not we only display the timeline start item if this is not a DM.
                return isDM ? nil : TimelineStartRoomTimelineItem(name: roomDisplayName)
            }
        case .unknown:
            return nil
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, lane AU): the room's live timeline, where a thread's or the pinned list's «Not translated»
    /// markers are, and the Tools' replies: a marker references the message and names neither (1.0.4 hardening: pinned).
    private func roomEventsProvider(for kind: TimelineKind) -> TimelineItemProviderProtocol? {
        switch kind {
        case .thread, .pinned: roomProxy.timeline.timelineItemProvider
        case .live, .detached, .media: nil
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, lane AU): this server's agents that are joined members of the room.
    private nonisolated static func joinedAgentIDs(in members: [RoomMemberProxyProtocol], ownUserID: String) -> Set<String> {
        Set(members.lazy
            .filter { $0.membership == .join && SpiralAgentID.isLocalAgent($0.userID, ownUserID: ownUserID) }
            .map(\.userID))
    }
    
    /// AGENT-PLATFORM (1.0.4, lane AU): the items without a day divider that has no row under it before the next one.
    nonisolated static func droppingDividersWithoutRows(_ items: [RoomTimelineItemProtocol]) -> [RoomTimelineItemProtocol] {
        var kept = [RoomTimelineItemProtocol]()
        kept.reserveCapacity(items.count)
        var openDividerIndex: Int?
        
        for item in items {
            if item is SeparatorRoomTimelineItem {
                if let openDividerIndex {
                    kept.remove(at: openDividerIndex)
                }
                openDividerIndex = kept.endIndex
            } else if !(item is ReadMarkerRoomTimelineItem || item is TimelineStartRoomTimelineItem) {
                openDividerIndex = nil
            }
            kept.append(item)
        }
        if let openDividerIndex {
            kept.remove(at: openDividerIndex)
        }
        return kept
    }
    
    private nonisolated func fetchEventDetails(for timelineItem: EventBasedMessageTimelineItemProtocol,
                                               refetchOnError: Bool,
                                               activeTimeline: TimelineProxyProtocol) {
        guard let eventID = timelineItem.id.eventID else {
            return
        }
        
        switch timelineItem.properties.replyDetails {
        case .notLoaded:
            Task { @MainActor in
                activeTimeline.fetchDetails(for: eventID)
            }
        case .error:
            if refetchOnError {
                Task { @MainActor in
                    activeTimeline.fetchDetails(for: eventID)
                }
            }
        default:
            break
        }
    }
    
    func eventTimestamp(for itemID: TimelineItemIdentifier) -> Date? {
        for itemProxy in activeTimelineItemProvider.itemProxies {
            switch itemProxy {
            case .event(let eventTimelineItemProxy):
                if eventTimelineItemProxy.id == itemID {
                    return eventTimelineItemProxy.timestamp
                }
            case .virtual:
                break
            case .unknown:
                break
            }
        }
        return nil
    }
    
    private func donateSendMessageIntent() async {
        guard let displayName = roomProxy.details.name ?? roomProxy.details.canonicalAlias, !displayName.isEmpty else {
            MXLog.error("Failed donating send message intent, room missing name or alias.")
            return
        }
        
        let groupName = INSpeakableString(spokenPhrase: displayName)
        
        // The sender tells a share made from this suggestion which account the room was used with.
        let sender = INPerson(personHandle: INPersonHandle(value: roomProxy.ownUserID, type: .unknown),
                              nameComponents: nil,
                              displayName: nil,
                              image: nil,
                              contactIdentifier: nil,
                              customIdentifier: nil,
                              isMe: true)
        
        let sendMessageIntent = INSendMessageIntent(recipients: nil,
                                                    outgoingMessageType: .outgoingMessageText,
                                                    content: nil,
                                                    speakableGroupName: groupName,
                                                    conversationIdentifier: roomProxy.id,
                                                    serviceName: nil,
                                                    sender: sender,
                                                    attachments: nil)
        
        let avatarURL: URL? = switch roomProxy.details.avatar {
        case .room(_, _, let avatarURL),
             .direct(_, _, let avatarURL),
             .space(_, _, let avatarURL):
            avatarURL
        case .heroes(let userProfiles):
            userProfiles.first?.avatarURL
        case .tombstoned:
            nil
        }
        
        func addPlacehoder() {
            if let imageData = Avatars.generatePlaceholderAvatarImageData(name: displayName, id: roomProxy.id, size: .init(width: 100, height: 100)) {
                sendMessageIntent.setImage(INImage(imageData: imageData), forParameterNamed: \.speakableGroupName)
            }
        }
        
        if let avatarURL, let mediaSource = try? MediaSourceProxy(url: avatarURL, mimeType: nil) {
            // Request a generous size so the square crop of a non-square avatar keeps enough resolution.
            if case let .success(avatarData) = await mediaProvider.loadThumbnailForSource(source: mediaSource, size: .init(width: 256, height: 256)) {
                if let squareAvatarData = Self.squareAvatarImageData(from: avatarData) {
                    sendMessageIntent.setImage(INImage(imageData: squareAvatarData), forParameterNamed: \.speakableGroupName)
                } else {
                    MXLog.error("Failed processing the room avatar for the send message intent, using a placeholder.")
                    addPlacehoder()
                }
            } else {
                addPlacehoder()
            }
        } else {
            addPlacehoder()
        }
        
        let interaction = INInteraction(intent: sendMessageIntent, response: nil)
        
        do {
            try await interaction.donate()
        } catch {
            MXLog.error("Failed donating send message intent with error: \(error)")
        }
    }
}

private extension TimelineController {
    /// Media repo thumbnails are scaled, not cropped, so they keep the source's aspect
    /// ratio. The share sheet's conversation suggestions stretch the donated image to fill
    /// their circle, so centre-crop it to a square first.
    static func squareAvatarImageData(from data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        
        let side = min(image.size.width, image.size.height)
        guard side > 0 else { return nil }
        
        if image.size.width == image.size.height {
            return data
        }
        
        let format = UIGraphicsImageRendererFormat()
        // UIImage(data:) decodes at scale 1; pin the renderer to that so the
        // output isn't silently multiplied by the device's screen scale.
        format.scale = image.scale
        
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .pngData { _ in
                // Round the offsets to pixel boundaries so the crop is a straight
                // copy rather than resampling (and softening) the whole image.
                image.draw(at: CGPoint(x: ((side - image.size.width) / 2).rounded(),
                                       y: ((side - image.size.height) / 2).rounded()))
            }
    }
}

private nonisolated extension TimelineItemProxy {
    var readProgressEvent: TimelineReadProgress.Event? {
        guard case let .event(eventItem) = self else { return nil }
        let deliveryStatus = eventItem.deliveryStatus
        return .init(uniqueID: eventItem.id.uniqueID,
                     isOwn: eventItem.isOwn,
                     isOnServer: deliveryStatus == nil || deliveryStatus == .sent,
                     receipts: ReadReceipt.ordered(eventItem.readReceipts))
    }
    
    var isItemCollapsible: Bool {
        if case let .event(eventItem) = self {
            switch eventItem.content {
            case .profileChange, .roomMembership, .state:
                return true
            default:
                return false
            }
        }
        
        return false
    }
}

private extension TimelineItemProviderProtocol {
    func containsEvent(_ eventID: String) -> Bool {
        itemProxies.contains { item in
            guard case let .event(eventItem) = item else { return false }
            return eventItem.id.eventID == eventID
        }
    }
}
