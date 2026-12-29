//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SwiftUI

struct ExpressionPickerScreen: View {
    let context: ExpressionPickerScreenViewModel.Context
    
    @State var searchString = ""
    @State private var isSearching = false
    
    // AGENT-PLATFORM (Brief 0083): iOS's emoji keyboard density, eight to a row on a phone, each a 44 pt target.
    @ScaledMetric(relativeTo: .title) var minimumWidth: Double = 44
    @ScaledMetric(relativeTo: .compound.headingXL) private var imageSize: Double = 32
    // Stickers are meant to be seen large, unlike emojis.
    @ScaledMetric(relativeTo: .title) private var stickerMinimumWidth: Double = 82
    @ScaledMetric(relativeTo: .compound.headingXL) private var stickerSize: Double = 64
    
    private var isStickerPicker: Bool {
        context.viewState.mode == .sticker
    }
    
    private let feedbackGenerator = UIImpactFeedbackGenerator(style: .heavy)
    
    var body: some View {
        ElementNavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: isStickerPicker ? stickerMinimumWidth : minimumWidth), spacing: 0)], // AGENT-PLATFORM (Brief 0083)
                          spacing: CompoundDesignTokens.space1X) {
                    ForEach(context.viewState.categories) { category in
                        Section {
                            ForEach(category.emojis) { emoji in
                                Button {
                                    feedbackGenerator.impactOccurred()
                                    context.send(viewAction: .emojiTapped(emoji: emoji))
                                } label: {
                                    Group {
                                        switch emoji.item {
                                        case .emoji(let value):
                                            // AGENT-PLATFORM (Brief 0083): the keyboard's emoji size in a 44 pt circle.
                                            Text(value)
                                                .font(.compound.headingLG)
                                                .frame(minWidth: minimumWidth, minHeight: minimumWidth)
                                        case .customImage(let image):
                                            LoadableImage(mediaSource: image.mediaSource,
                                                          mediaProvider: context.mediaProvider,
                                                          transformer: { $0.scaledToFit() },
                                                          placeholder: { Color.clear })
                                                .frame(width: isStickerPicker ? stickerSize : imageSize,
                                                       height: isStickerPicker ? stickerSize : imageSize)
                                                .padding(9.0) // AGENT-PLATFORM (Brief 0083): the padding stays with the images only.
                                        }
                                    }
                                    .background(emojiBackgroundColor(for: emoji.item.key), in: .circle)
                                }
                                .accessibilityLabel(accessibilityLabel(for: emoji.item))
                            }
                        } header: {
                            ExpressionPickerScreenHeaderView(title: category.name, subtitle: category.subtitle)
                                .padding(.horizontal, CompoundDesignTokens.space2X) // AGENT-PLATFORM (Brief 0083)
                                .padding(.top, CompoundDesignTokens.space4X)
                                .padding(.bottom, CompoundDesignTokens.space1X)
                        }
                    }
                }
                .padding(.horizontal, CompoundDesignTokens.space2X) // AGENT-PLATFORM (Brief 0083)
            }
            .navigationTitle(context.viewState.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .isSearching($isSearching)
            .searchable(text: $searchString, placement: .navigationBarDrawer(displayMode: .always))
            .focusSearchIfHardwareKeyboardAvailable()
            .onSubmit(of: .search, sendFirstEmojiOnMac)
            .compoundSearchField()
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(isSearching ? .hidden : .visible)
        .onChange(of: searchString) {
            context.send(viewAction: .search(searchString: searchString))
        }
    }
    
    private func accessibilityLabel(for item: ExpressionPickerItem) -> String {
        let name = switch item {
        case .emoji(let emoji): emoji
        case .customImage(let image): image.body
        }
        
        if context.viewState.mode == .sticker {
            return L10n.a11ySendSticker(name)
        } else if context.viewState.selectedEmojis.contains(item.key) {
            return L10n.a11yRemoveReaction(name)
        } else {
            return L10n.a11yAddReaction(name)
        }
    }
    
    private func emojiBackgroundColor(for emoji: String) -> Color {
        if context.viewState.selectedEmojis.contains(emoji) {
            return .compound.bgActionPrimaryRest
        } else {
            return .clear
        }
    }
    
    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button { context.send(viewAction: .dismiss) } label: {
                Text(L10n.actionCancel)
            }
        }
    }
    
    func sendFirstEmojiOnMac() {
        // No sure-fire way to detect that the submit came from a h/w keyboard on iOS/iPadOS.
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        
        if !searchString.isBlank, let emoji = context.viewState.categories.first?.emojis.first {
            context.send(viewAction: .emojiTapped(emoji: emoji))
        }
    }
}

// MARK: - Previews

// AGENT-PLATFORM (Brief 0083): Spiral's gates, so on iOS 18 too (observe(_:) has its AsyncStream fallback).
struct ExpressionPickerScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let viewModel = ExpressionPickerScreenViewModel(selectedEmojis: ["😀", "😄"],
                                                           emojiProvider: EmojiProvider(userSettings: .mock()),
                                                           continuation: AsyncStream<ExpressionPickerItem>.makeStream().continuation)
    
    static let emoticonsViewModel = {
        let emoticons = (1...5).map { ImagePack.Image(shortcode: "windmill\($0)", body: "Windmill \($0)", mediaSource: .mockImage) }
        let imagePackProvider = ImagePackProviderMock()
        imagePackProvider.imagePacksReturnValue = .success([ImagePack(id: "windmills", displayName: "Windmills",
                                                                      isEmoticonPack: true, isStickerPack: false, images: emoticons)])
        return ExpressionPickerScreenViewModel(selectedEmojis: [],
                                               emojiProvider: EmojiProvider(userSettings: .mock()),
                                               imagePackProvider: imagePackProvider,
                                               mediaProvider: MediaProviderMock(.init()),
                                               continuation: AsyncStream<ExpressionPickerItem>.makeStream().continuation)
    }()
    
    static let stickersViewModel = {
        let stickers = (1...5).map { ImagePack.Image(shortcode: "windmill\($0)", body: "Windmill \($0)", mediaSource: .mockImage) }
        let imagePackProvider = ImagePackProviderMock()
        imagePackProvider.imagePacksReturnValue = .success([ImagePack(id: "windmills", displayName: "Windmills", attribution: "Photos by the Element team",
                                                                      isEmoticonPack: false, isStickerPack: true, images: stickers)])
        return ExpressionPickerScreenViewModel(mode: .sticker,
                                               selectedEmojis: [],
                                               emojiProvider: EmojiProvider(userSettings: .mock()),
                                               imagePackProvider: imagePackProvider,
                                               mediaProvider: MediaProviderMock(.init()),
                                               continuation: AsyncStream<ExpressionPickerItem>.makeStream().continuation)
    }()
    
    static var previews: some View {
        ExpressionPickerScreen(context: viewModel.context)
            .previewDisplayName("Screen")
            .snapshotPreferences(expect: viewModel.context.observe(\.viewState.categories).map { !$0.isEmpty })
        
        ExpressionPickerScreen(context: emoticonsViewModel.context)
            .previewDisplayName("Emoticons")
            .snapshotPreferences(expect: emoticonsViewModel.context.observe(\.viewState.categories).map { $0.first?.id == "windmills" })
        
        ExpressionPickerScreen(context: stickersViewModel.context)
            .previewDisplayName("Stickers")
            .snapshotPreferences(expect: stickersViewModel.context.observe(\.viewState.categories).map { !$0.isEmpty })
    }
}

struct ExpressionPickerScreenSheet_Previews: PreviewProvider {
    static let viewModel = ExpressionPickerScreenViewModel(selectedEmojis: ["😀", "😄"],
                                                           emojiProvider: EmojiProvider(userSettings: .mock()),
                                                           continuation: AsyncStream<ExpressionPickerItem>.makeStream().continuation)
    
    static var previews: some View {
        Text("Timeline view")
            .sheet(isPresented: .constant(true)) {
                ExpressionPickerScreen(context: viewModel.context)
            }
            .previewDisplayName("Sheet")
    }
}
