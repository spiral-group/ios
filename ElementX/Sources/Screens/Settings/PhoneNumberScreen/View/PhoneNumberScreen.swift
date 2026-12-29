//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100): Settings → Phone number, as in the second row of
// `~/Projects/docs/DESIGNS/calls-redesign-2026-12-24/number-settings-variants.png`: a head like Settings' own, then its cards.
//

import Combine
import Compound
import SFSafeSymbols
import SpiralComponents
import SpiralTokens
import SwiftUI

struct PhoneNumberScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    
    @Bindable var context: PhoneNumberScreenViewModel.Context
    
    var body: some View {
        content
            .navigationTitle(UntranslatedL10n.screenPhoneNumberTitle)
            .navigationBarTitleDisplayMode(.inline)
            .alert(item: $context.alertInfo)
            .onAppear { context.send(viewAction: .appeared) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { context.send(viewAction: .appeared) }
            }
    }
    
    @ViewBuilder
    private var content: some View {
        switch context.viewState.content {
        case .loading:
            page(nil)
        case .added(let number):
            page(number)
        case .missing:
            SpiralProfilePage(picture: nil) {
                PhoneNumberHead {
                    Text(UntranslatedL10n.screenPhoneNumberEmptyTitle)
                        .font(.compound.headingMDBold)
                        .accessibilityAddTraits(.isHeader)
                }
                addSection
            }
        case .failed:
            failedPage
        case .unavailable:
            Form { }
                .spiralGroupedList()
        }
    }
    
    // MARK: - Not read
    
    /// The words take the place the number was waited for in, so that Spark and the field stay where they were.
    private var failedPage: some View {
        SpiralProfilePage(picture: nil) {
            PhoneNumberHead(image: Asset.Images.sparkOffline) {
                ZStack(alignment: .top) {
                    PhoneNumberLines(number: Self.numberPlaceholder, status: UntranslatedL10n.screenPhoneNumberConfirmed)
                        .hidden()
                    VStack(spacing: CompoundDesignTokens.space1X) {
                        Text(L10n.commonSomethingWentWrong)
                            .font(.compound.headingMDBold)
                            .accessibilityAddTraits(.isHeader)
                        Text(UntranslatedL10n.screenFeedLoadFailedMessage)
                            .font(.compound.bodyMD)
                    }
                }
            }
            Section {
                Button(L10n.actionRetry) { context.send(viewAction: .retry) }
                    .buttonStyle(.compound(.primary))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
        }
    }
    
    // MARK: - No number
    
    /// What a number is for, said before the page opens, and that its code comes in Telegram.
    private var addSection: some View {
        Section {
            ListRow(kind: .custom {
                VStack(alignment: .leading, spacing: CompoundDesignTokens.space4X) {
                    Text(UntranslatedL10n.screenPhoneNumberEmptyMessage)
                        .font(.compound.bodyLG)
                        .foregroundStyle(.compound.textPrimary)
                    
                    addButton
                }
                .padding(ListRowPadding.insets)
            })
        } footer: {
            Text(UntranslatedL10n.screenPhoneNumberEmptyFooter)
                .compoundListSectionFooter()
        }
    }
    
    /// Keeps its size while the page is asked for.
    private var addButton: some View {
        let title = context.viewState.hasPageToContinue ? L10n.actionContinue : UntranslatedL10n.screenPhoneNumberAdd
        return Button {
            context.send(viewAction: .confirmNumber)
        } label: {
            Text(title)
                .opacity(context.viewState.isAddingNumber ? 0 : 1)
                .overlay {
                    if context.viewState.isAddingNumber {
                        ProgressView()
                            .tint(.compound.iconOnSolidPrimary)
                    }
                }
        }
        .buttonStyle(.compound(.primary))
        // Not `disabled`, which would grey it for the moment the page takes to open.
        .allowsHitTesting(!context.viewState.isBusy)
        .accessibilityLabel(context.viewState.isAddingNumber ? L10n.commonPleaseWait : title)
        .accessibilityIdentifier(A11yIdentifiers.phoneNumberScreen.add)
    }
    
    // MARK: - The number
    
    private static let numberPlaceholder = "+000 ••••••• 00"
    
    /// - Parameter number: `nil` while it is read: the page has its shape already, and the number fills its place.
    private func page(_ number: OwnPhoneNumber?) -> some View {
        SpiralProfilePage(picture: nil) {
            PhoneNumberHead {
                if let number {
                    let status = number.isConfirmedInTelegram ? UntranslatedL10n.screenPhoneNumberConfirmed : nil
                    PhoneNumberLines(number: number.leftToRight, status: status)
                        .accessibilityElement()
                        .accessibilityLabel([number.spoken, status].compactMap(\.self).joined(separator: ", "))
                        .accessibilityIdentifier(A11yIdentifiers.phoneNumberScreen.number)
                } else {
                    SpiralPreloader(label: L10n.commonLoading) {
                        PhoneNumberLines(number: Self.numberPlaceholder, status: UntranslatedL10n.screenPhoneNumberConfirmed)
                    }
                }
            }
            findableSection(isLoading: number == nil)
            changeSection(isLoading: number == nil)
        }
    }
    
    private func findableSection(isLoading: Bool) -> some View {
        Section {
            if isLoading {
                SpiralPreloader(label: L10n.commonLoading) {
                    ListRow(label: .default(title: UntranslatedL10n.screenPhoneNumberFindableTitle, icon: \.search), kind: .toggle(.constant(true)))
                }
            } else {
                ListRow(label: .default(title: UntranslatedL10n.screenPhoneNumberFindableTitle, icon: \.search),
                        kind: .toggle(Binding { context.viewState.isFindable } set: { context.send(viewAction: .setFindable($0)) }))
                    .accessibilityIdentifier(A11yIdentifiers.phoneNumberScreen.findable)
            }
        } footer: {
            Text(isLoading || context.viewState.isFindable ? UntranslatedL10n.screenPhoneNumberFindableOnFooter : UntranslatedL10n.screenPhoneNumberFindableOffFooter)
                .compoundListSectionFooter()
        }
    }
    
    private func changeSection(isLoading: Bool) -> some View {
        Section {
            ListRow(label: .default(title: UntranslatedL10n.screenPhoneNumberChange, icon: \.edit),
                    details: .isWaiting(context.viewState.isAddingNumber),
                    kind: .navigationLink {
                        context.send(viewAction: .confirmNumber)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.phoneNumberScreen.change)
            
            ListRow(label: .default(title: UntranslatedL10n.screenPhoneNumberRemove, icon: \.delete, role: .destructive),
                    details: .isWaiting(context.viewState.isRemoving),
                    kind: .button {
                        context.send(viewAction: .remove)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.phoneNumberScreen.remove)
        } footer: {
            Text(UntranslatedL10n.screenPhoneNumberFooter)
                .compoundListSectionFooter()
        }
        .disabled(isLoading)
    }
}

/// Spark, with his phone or as the state has him, and what is so under him, on the page's blue.
private struct PhoneNumberHead<Words: View>: View {
    var image = Asset.Images.sparkPhone
    @ViewBuilder let words: Words
    
    var body: some View {
        Section {
            VStack(spacing: CompoundDesignTokens.space2X) {
                Image(asset: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: SpiralAvatarSize.xLarge, height: SpiralAvatarSize.xLarge)
                    .accessibilityHidden(true)
                // The ink alone, as on Settings' head: the grey drops under 4.5:1 on the field.
                words
                    .foregroundStyle(.compound.textPrimary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, ListRowPadding.horizontal)
            .padding(.top, CompoundDesignTokens.space2X)
            .padding(.bottom, CompoundDesignTokens.space3X)
            .spiralProfileFieldEdge()
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
        }
    }
}

private struct PhoneNumberLines: View {
    /// The status' own, for the tick to stand on the middle of its first line.
    @ScaledMetric(relativeTo: .subheadline) private var statusCapHeight = 10.5
    
    let number: String
    let status: String?
    
    var body: some View {
        let tickOffset = statusCapHeight / 2
        VStack(spacing: CompoundDesignTokens.space1X) {
            Text(number)
                .font(.compound.headingLGBold)
                // One number on one line, however large the text.
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let status {
                HStack(alignment: .firstTextBaseline, spacing: CompoundDesignTokens.space1_5X) {
                    CompoundIcon(\.checkCircleSolid, size: .xSmall, relativeTo: .compound.bodyMD)
                        .foregroundStyle(.compound.iconSuccessPrimary)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + tickOffset }
                    Text(status)
                        .font(.compound.bodyMD)
                        .multilineTextAlignment(.leading)
                }
            }
        }
    }
}

private extension OwnPhoneNumber {
    /// The mask reads from left to right whatever the language around it.
    var leftToRight: String {
        "\u{2066}\(display)\u{2069}"
    }
    
    /// Without a «bullet» for each hidden digit.
    var spoken: String {
        display.replacing(/•+/, with: "…")
    }
}

// MARK: - Previews

struct PhoneNumberScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let addedViewModel = makeViewModel(.added(number, canLookUp: true))
    static let hiddenViewModel = makeViewModel(.added(OwnPhoneNumber(display: number.display, isFindable: false, isConfirmedInTelegram: true), canLookUp: true))
    static let otherChannelViewModel = makeViewModel(.added(OwnPhoneNumber(display: number.display, isFindable: true, isConfirmedInTelegram: false), canLookUp: true))
    static let changingViewModel = makeViewModel(.added(number, canLookUp: true), link: .finishing)
    static let missingViewModel = makeViewModel(.missing(isReconfirmNeeded: false))
    static let addingViewModel = makeViewModel(.missing(isReconfirmNeeded: false), link: .finishing)
    static let continueViewModel = makeViewModel(.missing(isReconfirmNeeded: false), hasPageToContinue: true)
    static let loadingViewModel = makeViewModel(.added(nil, canLookUp: true), isRead: nil)
    static let failedViewModel = makeViewModel(.added(nil, canLookUp: true), isRead: false)
    
    static var previews: some View {
        screen(addedViewModel)
            .previewDisplayName("Number")
        screen(hiddenViewModel)
            .previewDisplayName("Number - not to be found")
        screen(otherChannelViewModel)
            .previewDisplayName("Number - no channel")
        screen(changingViewModel)
            .previewDisplayName("Number - changing")
        screen(missingViewModel)
            .previewDisplayName("No number")
        screen(addingViewModel)
            .previewDisplayName("No number - adding")
        screen(continueViewModel)
            .previewDisplayName("No number - page left")
        screen(loadingViewModel)
            .environment(\.spiralPreloaderDelay, .zero)
            .previewDisplayName("Loading")
        screen(failedViewModel)
            .snapshotPreferences(expect: failedViewModel.context.observe(\.viewState.content).map { $0 == .failed })
            .previewDisplayName("Failed")
    }
    
    static let number = OwnPhoneNumber(display: "+380 ••••••• 67", isFindable: true, isConfirmedInTelegram: true)
    
    static func screen(_ viewModel: PhoneNumberScreenViewModel) -> some View {
        ElementNavigationStack {
            PhoneNumberScreen(context: viewModel.context)
        }
    }
    
    /// - Parameter isRead: whether the reading succeeds; `nil` for one that never ends.
    static func makeViewModel(_ state: OwnPhoneNumberState, link: PhoneLinkState = .idle, isRead: Bool? = true, hasPageToContinue: Bool = false) -> PhoneNumberScreenViewModel {
        let number = OwnPhoneNumberServiceMock()
        number.statePublisher = CurrentValueSubject(state).asCurrentValuePublisher()
        number.refreshClosure = {
            guard let isRead else {
                try? await Task.sleep(for: .seconds(3600))
                return false
            }
            return isRead
        }
        let links = PhoneLinkServiceMock()
        links.statePublisher = CurrentValueSubject(link).asCurrentValuePublisher()
        links.hasPageToContinue = hasPageToContinue
        return PhoneNumberScreenViewModel(number: number, links: links)
    }
}
