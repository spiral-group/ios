//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Compound
import SpiralComponents // AGENT-PLATFORM (Brief 0083)
import SwiftUI

struct SecureBackupRecoveryKeyScreen: View {
    @Bindable var context: SecureBackupRecoveryKeyScreenViewModel.Context
    @FocusState private var focused
    private let textFieldIdentifier = "textFieldIdentifier"
    
    var body: some View {
        // AGENT-PLATFORM (Brief 0083, decision 313): the identity path's margins, for the content and the buttons alike.
        FullscreenDialog(horizontalPadding: CompoundDesignTokens.space6X, bottomHorizontalPadding: CompoundDesignTokens.space6X) {
            ScrollViewReader { reader in
                mainContent
                    .onChange(of: focused) { _, newValue in
                        guard newValue == true else { return }
                        reader.scrollTo(textFieldIdentifier)
                    }
            }
        } bottomContent: {
            footer
        }
        .toolbar { toolbar }
        .toolbar(.visible, for: .navigationBar)
        .background()
        .backgroundStyle(.compound.bgCanvasDefault)
        .navigationBarBackButtonHidden(context.viewState.isCompleted)
        .presentationDetents([.large]) // When pushed on to a smaller sheet.
        .interactiveDismissDisabled()
        .alert(item: $context.alertInfo)
        // AGENT-PLATFORM (1.0.5)
        .onAppear { context.send(viewAction: .appeared) }
        .onDisappear { context.send(viewAction: .disappeared) }
    }
    
    private var mainContent: some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space8X) { // AGENT-PLATFORM (Brief 0083, decision 313)
            header
            
            if !context.viewState.isCompleted {
                switch context.viewState.mode {
                case .setupRecovery, .changeRecovery:
                    generateRecoveryKeySection
                case .fixRecovery:
                    confirmRecoveryKeySection
                case .checkRecovery:
                    checkRecoveryKeySection
                case .unknown:
                    EmptyView()
                }
            }
        }
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 313): the identity path's leading header in place of Element's centred icon tile.
    private var header: some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space4X) {
            SpiralDialogHeader(icon: context.viewState.icon,
                               tone: context.viewState.isCompleted ? .success : .accent,
                               title: context.viewState.title,
                               message: context.viewState.subtitle)
            
            if let notice = context.viewState.completionNotice {
                Text(notice)
                    .font(.compound.bodyLG)
                    .foregroundStyle(.compound.textSecondary)
            }
        }
    }
    
    @ViewBuilder
    private var footer: some View {
        switch context.viewState.mode {
        case _ where context.viewState.isCompleted:
            completedActionButtons
        case .setupRecovery, .changeRecovery:
            recoveryCreatedActionButtons
        case .fixRecovery:
            incompleteVerificationActionButtons
        case .checkRecovery:
            checkActionButtons
        case .unknown:
            // AGENT-PLATFORM (1.0.2): the state is read again rather than left unknown.
            Button(L10n.actionRetry) {
                context.send(viewAction: .retry)
            }
            .buttonStyle(.compound(.primary))
        }
    }
    
    private var incompleteVerificationActionButtons: some View {
        VStack(spacing: 16) {
            Button {
                context.send(viewAction: .confirmKey)
            } label: {
                Text(UntranslatedL10n.screenRecoveryKeyConfirmSubmitSpiral) // AGENT-PLATFORM (Brief 0083, decision 314)
            }
            .buttonStyle(.compound(.primary))
            .disabled(context.confirmationRecoveryKey.isEmpty)
            .accessibilityIdentifier(A11yIdentifiers.secureBackupRecoveryKeyScreen.confirm)
        }
    }
    
    private var checkActionButtons: some View {
        Button(L10n.actionContinue) {
            context.send(viewAction: .submitCheckedKey)
        }
        .buttonStyle(.compound(.primary))
        .disabled(context.confirmationRecoveryKey.isEmpty || context.viewState.keyValidity == .checking)
        .accessibilityIdentifier(A11yIdentifiers.secureBackupRecoveryKeyScreen.confirm)
    }
    
    private var completedActionButtons: some View {
        Button(context.viewState.completionButtonTitle) {
            context.send(viewAction: .complete)
        }
        .buttonStyle(.compound(.primary))
        .accessibilityIdentifier(A11yIdentifiers.secureBackupRecoveryKeyScreen.finish)
    }
    
    private var recoveryCreatedActionButtons: some View {
        VStack(spacing: 16) {
            if let recoveryKey = context.viewState.recoveryKey {
                ShareLink(item: recoveryKey) {
                    Label(UntranslatedL10n.screenRecoveryKeySaveActionSpiral, icon: \.download) // AGENT-PLATFORM (Brief 0083, decision 314)
                }
                .buttonStyle(.compound(.secondary))
                .simultaneousGesture(TapGesture().onEnded { _ in
                    context.send(viewAction: .keySaved)
                })
            }
            
            // AGENT-PLATFORM (Brief 0083, decision 323): the button appears with the key, the only time it can turn on, so a
            // disabled button isn't the heaviest shape while the key is being created.
            if context.viewState.recoveryKey != nil {
                Button {
                    context.send(viewAction: .confirmKeySaved)
                } label: {
                    Text(L10n.actionContinue)
                }
                .buttonStyle(.compound(.primary))
                .disabled(context.viewState.doneButtonEnabled == false)
                .accessibilityIdentifier(A11yIdentifiers.secureBackupRecoveryKeyScreen.done)
            }
        }
    }
    
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if context.viewState.isModallyPresented, !context.viewState.isCompleted {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.actionCancel) {
                    context.send(viewAction: .cancel)
                }
            }
        }
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 313): the key in the identity path's card, labelled like a field. Upstream
    // now creates the key as the screen opens, so the card no longer holds a "Create" row first.
    private var generateRecoveryKeySection: some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space2X) {
            Text(L10n.commonRecoveryKey)
                .foregroundColor(Compound.supportsGlass ? .compound.textSecondary : .compound.textPrimary)
                .font(Compound.supportsGlass ? .compound.bodyMDSemibold : .compound.bodySMSemibold)
                .padding(.horizontal, CompoundDesignTokens.space4X)
            
            SpiralCard {
                RecoveryKeyView(recoveryKey: context.viewState.recoveryKey ?? "") {
                    context.send(viewAction: .copyKey)
                }
            }
            
            if let subtitle = context.viewState.recoveryKeySubtitle {
                Text(subtitle)
                    .foregroundColor(.compound.textSecondary)
                    .font(.compound.bodySM)
                    .padding(.horizontal, CompoundDesignTokens.space4X)
            }
        }
    }
    
    private var checkRecoveryKeySection: some View {
        SecureField(L10n.screenRecoveryKeyConfirmKeyPlaceholder, text: $context.confirmationRecoveryKey)
            .focused($focused)
            .textFieldStyle(.compound(.plain(.secure(hideLabel: L10n.a11yHidePassword, showLabel: L10n.a11yShowPassword)),
                                      labelText: L10n.screenRecoveryKeyCheckKeyTitle,
                                      // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy for a wrong key.
                                      footerText: context.viewState.keyValidity == .invalid ? UntranslatedL10n.screenRecoveryKeyConfirmErrorTitleSpiral : nil,
                                      state: context.viewState.keyValidity == .invalid ? .error : .default,
                                      accessibilityIdentifier: A11yIdentifiers.secureBackupRecoveryKeyScreen.recoveryKeyField))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit { context.send(viewAction: .submitCheckedKey) }
            .onChange(of: context.confirmationRecoveryKey) { _, _ in
                context.send(viewAction: .checkedKeyChanged)
            }
            .onAppear { focused = true }
    }
    
    private var confirmRecoveryKeySection: some View {
        SecureField(UntranslatedL10n.screenRecoveryKeyConfirmKeyPlaceholderSpiral, text: $context.confirmationRecoveryKey) // AGENT-PLATFORM (Brief 0083, decision 314)
            .focused($focused)
            .textFieldStyle(.compound(.plain(.secure(hideLabel: L10n.a11yHidePassword, showLabel: L10n.a11yShowPassword)),
                                      labelText: L10n.commonRecoveryKey,
                                      footerText: context.viewState.recoveryKeySubtitle,
                                      accessibilityIdentifier: A11yIdentifiers.secureBackupRecoveryKeyScreen.recoveryKeyField))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit {
                context.send(viewAction: .confirmKey)
            }
            .id(textFieldIdentifier)
    }
}

private struct RecoveryKeyView: View {
    /// The recovery key to show. This can be blank if `isInvisibleForLayout` is `true.`
    let recoveryKey: String
    /// Hides the view, laying it out with the expected key size so that the superview can have a consistent size.
    var isInvisibleForLayout = false
    /// The action performed when tapping the copy button.
    let copyAction: () -> Void
    
    private let placeholderRecoveryKey = Array(repeating: "XXXX", count: 12).joined(separator: " ")
    
    var body: some View {
        // AGENT-PLATFORM (Brief 0083, decision 313): the key in the primary colour at a card row's padding; the copy
        // button in the accent, with a 44 pt target.
        HStack(spacing: CompoundDesignTokens.space2X) {
            Text(isInvisibleForLayout ? placeholderRecoveryKey : recoveryKey)
                .foregroundColor(.compound.textPrimary)
                .font(.compound.bodyLG.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
            
            Button(action: copyAction) {
                CompoundIcon(\.copy)
                    .frame(minWidth: CompoundDesignTokens.space11X, minHeight: CompoundDesignTokens.space11X)
                    .contentShape(Rectangle())
            }
            .tint(.compound.iconAccentPrimary)
            .accessibilityLabel(L10n.actionCopy)
            .accessibilityIdentifier(A11yIdentifiers.secureBackupRecoveryKeyScreen.copyRecoveryKey)
        }
        .padding(.leading, CompoundDesignTokens.space4X)
        .padding(.trailing, CompoundDesignTokens.space1X)
        .padding(.vertical, CompoundDesignTokens.space3X)
        .opacity(isInvisibleForLayout ? 0 : 1)
        .accessibilityHidden(isInvisibleForLayout)
    }
}

// MARK: - Previews

// AGENT-PLATFORM (Brief 0083): opted in to Spiral's gates. Without `@available(iOS 26.0, *)` it builds for the
// iOS 18 lane, and `observe(_:)` resolves to its AsyncStream fallback.
struct SecureBackupRecoveryKeyScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let key = "EsTM njec uHYA yHmh dQdW Nj4o bNRU 9jMN XGMc KUNM UFr5 R8GY"
    static let setupViewModel = viewModel(recoveryState: .enabled, key: key)
    static let incompleteViewModel = viewModel(recoveryState: .incomplete)
    static let unknownViewModel = viewModel(recoveryState: .unknown)
    static let completedViewModel = viewModel(recoveryState: .enabled, key: key, isCompleted: true)
    static let setupCompletedViewModel = viewModel(recoveryState: .disabled, key: key, isCompleted: true)
    static let checkViewModel = viewModel(recoveryState: .enabled, isCheckingKey: true)
    static let checkInvalidViewModel = viewModel(recoveryState: .enabled, isCheckingKey: true, enteredKey: "Not the key", checkResult: .failure(.recoveryKeyRefused))
    static let checkCompletedViewModel = viewModel(recoveryState: .enabled, isCheckingKey: true, enteredKey: key)
    
    static var previews: some View {
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: setupViewModel.context)
        }
        .snapshotPreferences(expect: setupViewModel.context.observe(\.viewState.recoveryKey).map { $0 != nil })
        .previewDisplayName("Set up")
        
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: incompleteViewModel.context)
        }
        .previewDisplayName("Incomplete")
        
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: unknownViewModel.context)
        }
        .previewDisplayName("Unknown")
        
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: completedViewModel.context)
        }
        .snapshotPreferences(expect: completedViewModel.context.observe(\.viewState.isCompleted))
        .previewDisplayName("Change completed")
        
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: setupCompletedViewModel.context)
        }
        .snapshotPreferences(expect: setupCompletedViewModel.context.observe(\.viewState.isCompleted))
        .previewDisplayName("Set up completed")
        
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: checkViewModel.context)
        }
        .previewDisplayName("Check")
        
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: checkInvalidViewModel.context)
        }
        .snapshotPreferences(expect: checkInvalidViewModel.context.observe(\.viewState.keyValidity).map { $0 == .invalid })
        .previewDisplayName("Check incorrect")
        
        ElementNavigationStack {
            SecureBackupRecoveryKeyScreen(context: checkCompletedViewModel.context)
        }
        .snapshotPreferences(expect: checkCompletedViewModel.context.observe(\.viewState.isCompleted))
        .previewDisplayName("Check completed")
    }
    
    static func viewModel(recoveryState: SecureBackupRecoveryState,
                          key: String? = nil,
                          isCompleted: Bool = false,
                          isCheckingKey: Bool = false,
                          enteredKey: String? = nil,
                          checkResult: Result<Void, SecureBackupControllerError> = .success(())) -> SecureBackupRecoveryKeyScreenViewModelType {
        let backupController = SecureBackupControllerMock()
        backupController.recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(recoveryState).asCurrentValuePublisher()
        
        if let key {
            backupController.generateRecoveryKeyReturnValue = key
        }
        
        backupController.activateRecoveryKeyReturnValue = .success(())
        backupController.checkRecoveryKeyReturnValue = checkResult
        
        let viewModel = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: backupController,
                                                               userIndicatorController: UserIndicatorControllerMock(),
                                                               isModallyPresented: true,
                                                               isCheckingKey: isCheckingKey)
        
        if let enteredKey {
            viewModel.context.confirmationRecoveryKey = enteredKey
            viewModel.context.send(viewAction: .submitCheckedKey)
        }
        
        if isCompleted, !isCheckingKey {
            viewModel.context.send(viewAction: .confirmKeySaved)
            viewModel.context.alertInfo?.primaryButton.action?()
        }
        
        return viewModel
    }
}
