//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: invite links (Brief 0073 / ADR-0008).
//

import Foundation

enum InvitePeopleScreenViewModelAction: Equatable {
    /// A person who joined through the link was tapped.
    case openUser(userID: String)
    /// 1.0.5: the page of everyone who came by an unlimited link.
    case showEveryone(InvitedPeople)
}

struct InvitePeopleScreenViewState: BindableState {
    /// 1.0.3 (concept C, operator 2026-11-21): the caller, the middle of the chain — whose link they came by above,
    /// who came by theirs below.
    var ownProfile: UserProfile
    var invite: MyInvite?
    var isLoading = true
    /// Who registered through the caller's links, newest first.
    var joined: [UserProfile] = []
    /// 1.0.5: who came by a link without a limit, a page at a time; nil for a link with seats, which `joined` fills.
    var everyone: InvitedPeople.State?
    /// 1.0.3 (operator 2026-11-21: «щоб бачили і другу сторону»): whose link the caller registered with, if a person's.
    var invitedBy: UserProfile?
    var bindings = InvitePeopleScreenViewStateBindings()
    
    var shareText: String? {
        invite?.link.shareMessage()
    }
    
    /// Brief 0083, question 359: the link's read is out. The page has its shape; only the link's values wait.
    var isLoadingInvite: Bool {
        invite == nil && isLoading
    }
    
    /// 1.0.5: the link is known to have no limit, and who came by it isn't read yet. The way to invite already works then, and
    /// the page has the shape it has with nine people or more, so that with as many nothing moves when they come.
    var isLoadingEveryone: Bool {
        invite != nil && everyone?.isWaiting == true
    }
    
    /// 1.0.5: the row to everyone who came by an unlimited link, or the one to ask for them again, is under the faces.
    var hasEveryoneRow: Bool {
        guard invite != nil, let everyone else { return false }
        return !everyone.isRead || everyone.total > 0
    }
    
    /// Under «You»: the seats taken, or for an unlimited link how many people came. Nil while it is read, or couldn't be.
    var invitedText: String? {
        guard let invite else { return nil }
        guard let everyone else { return UntranslatedL10n.screenInvitePeopleInvitedCount(invite.used, invite.maxUses) }
        guard everyone.isRead else { return nil }
        return everyone.total == 0 ? UntranslatedL10n.screenInvitePeopleNobodyYet : UntranslatedL10n.screenInvitePeopleInvitedTotal(everyone.total)
    }
    
    /// Who came through the link while their read is out: the link already counts them. Ten places at most, though more may
    /// have come: a limit put back on a link that had none (1.0.5).
    var joinedPlaceholderCount: Int {
        guard let invite, isLoading, joined.isEmpty else { return 0 }
        return min(invite.used, Self.seatsWhileLoading)
    }
    
    /// The link's seats in order: who came, the taken seats the list doesn't name, then the free ones — the first of
    /// them the way to invite. While the link's read is out, its seats wait at the count every link has.
    ///
    /// 1.0.5: an unlimited link has no seats. The way to invite comes first, then the newest of those who came. And a link
    /// whose limit was put back after more than ten people came shows everybody the list names, but adds nameless places only
    /// up to ten.
    var seats: [InviteSeat] {
        guard let invite else {
            return isLoadingInvite ? (0..<Self.seatsWhileLoading).map { .loading($0) } : []
        }
        if let everyone {
            guard !everyone.isWaiting else { return [.invite] + (1...Self.newestFaces).map { .loading($0) } }
            return [.invite] + everyone.people.prefix(Self.newestFaces).map { .joined($0.profile) }
        }
        var seats = joined.prefix(invite.maxUses).map { InviteSeat.joined($0) }
        seats += (0..<joinedPlaceholderCount).map { .loading($0) }
        // The link counts seats the list of who came doesn't name: someone mid sign-up, an account since deleted (its
        // seat stays counted, nameless — migration 0078), or a list that failed to load. The client can't tell them
        // apart, so they are just taken.
        let taken = max(0, invite.used - joined.count - joinedPlaceholderCount)
        seats += (0..<max(0, min(taken, Self.seatsWhileLoading - seats.count))).map { .taken($0) }
        // Counted from the link: not every seat taken has a disc.
        let free = max(0, invite.maxUses - max(invite.used, joined.count))
        seats += (0..<free).map { $0 == 0 ? .invite : .free($0) }
        return seats
    }
    
    /// Every link has ten seats (the operator, 2026-10-06).
    static let seatsWhileLoading = 10
    /// With the way to invite they fill the places of ten seats (1.0.5).
    static let newestFaces = 9
}

/// One seat of the caller's link.
enum InviteSeat: Hashable, Identifiable {
    case joined(UserProfile)
    /// A person the link counts whose profile is still being read, or a seat of a link still being read.
    case loading(Int)
    /// A seat the link counts that the list of who came doesn't name.
    case taken(Int)
    /// The first free seat: a tap shares the link.
    case invite
    case free(Int)
    
    /// A person keeps their seat's identity when their name lands.
    var id: String {
        switch self {
        case .joined(let user): "joined:\(user.id)"
        case .loading(let index): "loading:\(index)"
        case .taken(let index): "taken:\(index)"
        case .invite: "invite"
        case .free(let index): "free:\(index)"
        }
    }
}

struct InvitePeopleScreenViewStateBindings {
    var alertInfo: AlertInfo<InvitePeopleScreenAlertType>?
}

enum InvitePeopleScreenAlertType: Hashable {
    case loadFailed
}

enum InvitePeopleScreenViewAction {
    case copyLink
    case openUser(UserProfile)
    case retry
    case showEveryone
    case retryEveryone
}
