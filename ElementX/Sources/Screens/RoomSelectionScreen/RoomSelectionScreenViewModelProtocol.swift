//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine

protocol RoomSelectionScreenViewModelProtocol {
    var actionsPublisher: AnyPublisher<RoomSelectionScreenViewModelAction, Never> { get }
    var context: RoomSelectionScreenViewModelType.Context { get }
    /// AGENT-PLATFORM (1.0.5): text is on its way to the picked rooms; it goes on if the share sheet closes.
    var isSendingText: Bool { get }
    
    func stop()
}
