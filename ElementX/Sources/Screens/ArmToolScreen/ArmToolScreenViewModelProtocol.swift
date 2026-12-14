//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Agent Platform feature (Brief 0036 / ADR-0048).
//

import Combine

@MainActor
protocol ArmToolScreenViewModelProtocol {
    var actionsPublisher: AnyPublisher<ArmToolScreenViewModelAction, Never> { get }
    var context: ArmToolScreenViewModelType.Context { get }
    /// Feed a member selection back from the room-member picker, with the names the picker knows them by.
    func applyMemberSelection(_ members: [String], displayNames: [String: String])
    /// The names of the room's members, so an edited tool's people show by name (1.0.4 low defect #25).
    func applyMemberDisplayNames(_ displayNames: [String: String])
    /// Follows the room's members for their names (1.0.4 low defect #25).
    func showMemberNames(from roomProxy: JoinedRoomProxyProtocol)
    func applyLanguageSelection(_ code: String)
}
