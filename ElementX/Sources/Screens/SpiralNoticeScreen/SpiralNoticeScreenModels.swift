//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md §§ 11-13): the closed app's one screen. The types are called a
// notice because the navigation and the state machine log their names.

import Foundation
import MatrixRustSDK

enum SpiralNoticeScreenViewModelAction {
    case exportData(userID: String)
    case signOut(userID: String)
    case deleteAccount(userID: String)
    /// «Data and account», on a page of its own.
    case showAccounts
    case signIn
    case developerOptions
}

struct SpiralNoticeAccount: Equatable, Identifiable {
    let userID: String
    let name: String
    /// Its session is restored: what the card offers goes through it.
    let isReady: Bool
    
    var id: String {
        userID
    }
}

struct SpiralNoticeScreenViewState: BindableState {
    var reason: SpiralAgeClosedReason
    var accounts: [SpiralNoticeAccount]
    /// The store is being asked.
    var isChecking = false
    let showsDeveloperOptions: Bool
    let supportURL: URL?
    
    var bindings = SpiralNoticeScreenViewStateBindings()
}

struct SpiralNoticeScreenViewStateBindings {
    var alertInfo: AlertInfo<SpiralNoticeScreenAlertType>?
    /// «Where this comes from».
    var isSourceShown = false
}

enum SpiralNoticeScreenAlertType {
    case notChecked
}

enum SpiralNoticeScreenViewAction {
    /// «Check again», and «Share»: both ask the store now.
    case checkAgain
    case showSource
    case showAccounts
    case signIn
    case exportData(userID: String)
    case signOut(userID: String)
    case deleteAccount(userID: String)
    case developerOptions
}
