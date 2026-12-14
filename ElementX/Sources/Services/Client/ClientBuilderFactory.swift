//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import MatrixRustSDK

// sourcery: AutoMockable
// AGENT-PLATFORM: Sendable, so a ClientFactory stays Sendable for the NSE's feed push token refresher.
nonisolated protocol ClientBuilderFactoryProtocol: Sendable {
    func makeBuilder() -> ClientBuilder
}

/// A wrapper around `ClientBuilder` to allow for mocked builders to be injected into tests.
nonisolated struct ClientBuilderFactory: ClientBuilderFactoryProtocol {
    func makeBuilder() -> ClientBuilder {
        ClientBuilder()
    }
}
