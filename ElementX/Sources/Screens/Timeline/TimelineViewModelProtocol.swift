//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import SwiftUI

protocol TimelineViewModelProtocol {
    var actions: AnyPublisher<TimelineViewModelAction, Never> { get }
    var context: TimelineViewModel.Context { get }
    
    func process(composerAction: ComposerToolbarViewModelAction)
    /// Updates the timeline to show and highlight the item with the corresponding event ID.
    func focusOnEvent(eventID: String) async
    /// Stops the current live location sharing
    func stopLiveLocationSharing() async
    /// Handles getting the contents to forward the given items, keeping the order of the given IDs.
    func makeForwardingPayload(for itemIDs: [TimelineItemIdentifier]) async -> MessageForwardingPayload?
    /// Ends the message selection, e.g. once the selected messages have been forwarded.
    func clearMessageSelection()
    /// On leaving the room: stops what the opening has running, and moves the read receipt and `m.fully_read` to the newest row you've seen.
    func stop()
    /// AGENT-PLATFORM (1.0.4 low defect #30): whether the chat is the screen on top, or a sheet, a pushed screen or a
    /// full-screen cover is over it, as the room's flow knows.
    func setChatOnTop(_ isOnTop: Bool)
    /// AGENT-PLATFORM (1.0.4, defect #30's remainder): the last value `setChatOnTop(_:)` was told.
    var isChatOnTopInFlow: Bool { get }
}
