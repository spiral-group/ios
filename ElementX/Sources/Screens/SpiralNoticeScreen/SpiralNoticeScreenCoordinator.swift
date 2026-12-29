//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): see `SpiralNoticeScreenModels.swift`.

import SwiftUI

final class SpiralNoticeScreenCoordinator: CoordinatorProtocol {
    let viewModel: SpiralNoticeScreenViewModel
    
    init(viewModel: SpiralNoticeScreenViewModel) {
        self.viewModel = viewModel
    }
    
    func toPresentable() -> AnyView {
        AnyView(SpiralNoticeScreen(context: viewModel.context))
    }
}

/// «Data and account»: the same accounts, for a person whose age isn't known yet.
final class SpiralNoticeAccountsScreenCoordinator: CoordinatorProtocol {
    private let viewModel: SpiralNoticeScreenViewModel
    
    init(viewModel: SpiralNoticeScreenViewModel) {
        self.viewModel = viewModel
    }
    
    func toPresentable() -> AnyView {
        AnyView(SpiralNoticeAccountsScreen(context: viewModel.context))
    }
}
