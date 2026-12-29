//
// Copyright 2026 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import Spiral
import Testing

/// AGENT-PLATFORM (Element X 26.12.3 sync): Element's test of the picker Spiral kept.
struct SpiralChatPickerScreenViewModelTests {
    @Test
    func upgradedRoomsAreNotListed() {
        let viewModel = SpiralChatPickerScreenViewModel(userSession: UserSessionMock(.init()),
                                                        roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms))))
        
        #expect(!viewModel.context.viewState.rooms.isEmpty)
        #expect(!viewModel.context.viewState.rooms.contains { $0.id == "7" }, "Upgraded rooms shouldn't be shown")
    }
}
