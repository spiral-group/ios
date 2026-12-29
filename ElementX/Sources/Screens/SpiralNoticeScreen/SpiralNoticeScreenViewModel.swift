//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): see `SpiralNoticeScreenModels.swift`. It logs nothing, its actions included.

import Combine
import MatrixRustSDK
import SwiftUI

typealias SpiralNoticeScreenViewModelType = StateStoreViewModelV2<SpiralNoticeScreenViewState, SpiralNoticeScreenViewAction>

class SpiralNoticeScreenViewModel: SpiralNoticeScreenViewModelType {
    private let checkAgain: () async -> Bool
    
    private let actionsSubject: PassthroughSubject<SpiralNoticeScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<SpiralNoticeScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    /// `checkAgain` asks the store and says whether it answered; the screen then follows `closedReasonPublisher`.
    init(closedReasonPublisher: CurrentValuePublisher<SpiralAgeClosedReason?, Never>,
         accountsPublisher: CurrentValuePublisher<[SpiralNoticeAccount], Never>,
         supportURL: URL?,
         checkAgain: @escaping () async -> Bool) {
        self.checkAgain = checkAgain
        super.init(initialViewState: .init(reason: closedReasonPublisher.value ?? .refused,
                                           accounts: accountsPublisher.value,
                                           showsDeveloperOptions: AppSettings.appBuildType != .release && !ProcessInfo.isRunningTests,
                                           supportURL: supportURL))
        
        // No reason is an app opening again: the screen keeps what it says on its way out.
        closedReasonPublisher
            .compactMap(\.self)
            .weakAssign(to: \.state.reason, on: self)
            .store(in: &cancellables)
        
        accountsPublisher
            .removeDuplicates()
            .weakAssign(to: \.state.accounts, on: self)
            .store(in: &cancellables)
    }
    
    override func process(viewAction: SpiralNoticeScreenViewAction) {
        switch viewAction {
        case .checkAgain:
            ask()
        case .showSource:
            state.bindings.isSourceShown = true
        case .showAccounts:
            actionsSubject.send(.showAccounts)
        case .signIn:
            actionsSubject.send(.signIn)
        case .exportData(let userID):
            actionsSubject.send(.exportData(userID: userID))
        case .signOut(let userID):
            actionsSubject.send(.signOut(userID: userID))
        case .deleteAccount(let userID):
            actionsSubject.send(.deleteAccount(userID: userID))
        case .developerOptions:
            actionsSubject.send(.developerOptions)
        }
    }
    
    /// SwiftUI drops an alert that is set while the one before is still closing, and the tap would end in silence.
    static let alertClosingTime = Duration.milliseconds(600)
    
    private func ask(after pause: Duration = .zero) {
        guard !state.isChecking else { return }
        state.isChecking = true
        state.bindings.alertInfo = nil
        Task { [weak self, checkAgain] in
            try? await Task.sleep(for: pause)
            let isAnswered = await checkAgain()
            guard let self else { return }
            state.isChecking = false
            if !isAnswered {
                state.bindings.alertInfo = AlertInfo(id: .notChecked,
                                                     title: UntranslatedL10n.screenAgeCheckFailed,
                                                     primaryButton: .init(title: UntranslatedL10n.screenAgeCheckTryAgain) { [weak self] in
                                                         self?.ask(after: Self.alertClosingTime)
                                                     },
                                                     secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
            }
        }
    }
}
