import AppKit
import QuartzCore
import SwiftUI

struct ClipboardPasteHorizontalView: View {
    var viewModel: ClipboardViewModel
    @FocusState var focusedField: ClipboardPanelFocusField?
    @AppStorage("requireCmdToDelete") private var requireCmdToDelete: Bool = false
    @AppStorage("singleClickPaste") private var singleClickPaste = false
    @State private var quickPasteIndexesByItemID: [UUID: Int] = [:]
    @State private var isListScrolling = false

    private let quickPasteCoordinateSpaceName = "ClipboardHorizontalQuickPasteSpace"
    /// 滚回列表起点用的左缘哨兵，必须放在 horizontal padding **之外**，
    /// 否则 scrollTo(哨兵) 仍会把 33pt 左边距滚出视口。
    private static let leadingEdgeAnchorID = "clipboard-horizontal-leading-edge"
    /// 与历史实现一致：卡片与面板左缘的固定空隙。
    private static let horizontalPadding: CGFloat = 24
    static let verticalPadding: CGFloat = 16
    static let bottomPadding: CGFloat = 16
    static let cardSpacing: CGFloat = 16
    private var shouldKillListAnimations: Bool {
        isListScrolling || viewModel.suppressListAnimations
    }

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewportProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    // 哨兵在 padding 外：scrollTo(leading) ≡ contentOffset 0，左边距与其它分组一致。
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: 0, height: 1)
                            .id(Self.leadingEdgeAnchorID)
                            .background {
                                ScrollActivityObserver(isScrolling: $isListScrolling)
                                    .frame(width: 0, height: 0)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }

                        ClipboardPasteHorizontalCardsView(
                            viewModel: viewModel,
                            quickPasteIndexesByItemID: quickPasteIndexesByItemID,
                            isListScrolling: isListScrolling,
                            pasteHelpText: pasteHelpText,
                            quickPasteCoordinateSpaceName: quickPasteCoordinateSpaceName,
                            horizontalPadding: Self.horizontalPadding
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
                .disableAnimationsWhenScrolling(shouldKillListAnimations)
                .coordinateSpace(name: quickPasteCoordinateSpaceName)
                .onPreferenceChange(ClipboardQuickPasteVisibleFramePreferenceKey.self) { frames in
                    guard !isListScrolling else { return }
                    updateQuickPasteIndexes(
                        frames: frames,
                        viewportSize: viewportProxy.size
                    )
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focusedField, equals: .clipList)
                .simultaneousGesture(TapGesture().onEnded {
                    focusedField = .clipList
                    if viewModel.isQuickLookActive {
                        viewModel.dismissQuickLook()
                    }
                })
                .onDeleteCommand {
                    guard !requireCmdToDelete else { return }
                    guard !viewModel.selectedItemIDs.isEmpty else { return }
                    viewModel.batchDelete()
                }
                .task {
                    await Task.yield()
                    if !scrollToFirstSearchResultIfNeeded(with: proxy) {
                        scrollToPrimarySelection(with: proxy, animated: false)
                    }
                }
                .onChange(of: viewModel.searchResultScrollGeneration) { _, _ in
                    scrollToFirstSearchResultIfNeeded(with: proxy)
                }
                .onChange(of: viewModel.listScrollRequest) { _, request in
                    guard let request else { return }
                    scrollToItem(
                        with: proxy,
                        itemID: request.id,
                        animated: request.animated
                    )
                }
                .onChange(of: viewModel.scopeCommitGeneration) { _, _ in
                    scrollToLeadingEdge(with: proxy, animated: false)
                }
                .onChange(of: viewModel.isQuickPasteModifierHeld) { _, isHeld in
                    guard !isHeld, !quickPasteIndexesByItemID.isEmpty else { return }
                    quickPasteIndexesByItemID = [:]
                }
                .onChange(of: isListScrolling) { _, scrolling in
                    if scrolling, !quickPasteIndexesByItemID.isEmpty {
                        quickPasteIndexesByItemID = [:]
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }


    private var pasteHelpText: Text {
        if singleClickPaste {
            Text("Click to copy, double-click to paste into active app")
        } else {
            Text("Double-click to paste into active app")
        }
    }

    private func updateQuickPasteIndexes(
        frames: [ClipboardQuickPasteVisibleFrame],
        viewportSize: CGSize
    ) {
        guard viewModel.isQuickPasteModifierHeld else {
            guard !quickPasteIndexesByItemID.isEmpty else { return }
            quickPasteIndexesByItemID = [:]
            return
        }

        let resolvedIndexes = ClipboardQuickPasteVisibleIndexResolver.resolve(
            frames: frames,
            viewportSize: viewportSize,
            axis: .horizontal,
            itemIDsInDisplayOrder: viewModel.displayedItemIDs
        )

        guard resolvedIndexes != quickPasteIndexesByItemID else { return }
        quickPasteIndexesByItemID = resolvedIndexes
    }

    private func scrollToPrimarySelection(with proxy: ScrollViewProxy, animated: Bool) {
        guard let selectedID = viewModel.lastSelectedID ?? viewModel.selectedItemIDs.first else { return }
        scrollToItem(with: proxy, itemID: selectedID, animated: animated)
    }

    @discardableResult
    private func scrollToFirstSearchResultIfNeeded(with proxy: ScrollViewProxy) -> Bool {
        guard let firstItemID = viewModel.displayedItemIDs.first,
              firstItemID == viewModel.searchResultScrollTargetID,
              viewModel.handledSearchResultScrollGeneration != viewModel.searchResultScrollGeneration else {
            return false
        }

        viewModel.handledSearchResultScrollGeneration = viewModel.searchResultScrollGeneration
        scrollToItem(with: proxy, itemID: firstItemID, animated: false, anchor: .leading)
        return true
    }

    private func scrollToLeadingEdge(with proxy: ScrollViewProxy, animated: Bool = false) {
        if animated {
            withAnimation(.easeInOut(duration: 0.22)) {
                proxy.scrollTo(Self.leadingEdgeAnchorID, anchor: .leading)
            }
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        transaction.animation = nil
        withTransaction(transaction) {
            proxy.scrollTo(Self.leadingEdgeAnchorID, anchor: .leading)
        }
        CATransaction.commit()
    }

    private func scrollToItem(
        with proxy: ScrollViewProxy,
        itemID: UUID,
        animated: Bool,
        anchor: UnitPoint = .center
    ) {
        // 滚到「当前列表第一张」：视为回到列表起点，保留左侧空白。
        let isListHead = itemID == viewModel.displayedItemIDs.first
        if isListHead {
            scrollToLeadingEdge(with: proxy, animated: animated)
            return
        }

        if animated {
            withAnimation(.easeInOut(duration: 0.18)) {
                proxy.scrollTo(itemID, anchor: anchor)
            }
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        transaction.animation = nil
        withTransaction(transaction) {
            proxy.scrollTo(itemID, anchor: anchor)
        }
        CATransaction.commit()
    }
}

private struct ClipboardPasteHorizontalCardsView: View {
    var viewModel: ClipboardViewModel
    let quickPasteIndexesByItemID: [UUID: Int]
    let isListScrolling: Bool
    let pasteHelpText: Text
    let quickPasteCoordinateSpaceName: String
    let horizontalPadding: CGFloat
    @AppStorage(ClipboardLinkDisplayMode.defaultsKey) private var linkDisplayMode: ClipboardLinkDisplayMode = .rich

    var body: some View {
        LazyHStack(alignment: .top, spacing: ClipboardPasteHorizontalView.cardSpacing) {
            ForEach(Array(viewModel.displayedItemIDs.enumerated()), id: \.element) { index, id in
                if let item = viewModel.item(for: id) {
                    card(for: item, id: id, sourceIndex: index)
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, ClipboardPasteHorizontalView.verticalPadding)
        .padding(.bottom, ClipboardPasteHorizontalView.bottomPadding)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func card(for item: ClipboardItem, id: UUID, sourceIndex: Int) -> some View {
        ClipboardPasteCardView(
            item: item,
            viewModel: viewModel,
            isSelected: viewModel.selectedItemIDs.contains(id),
            searchHighlight: viewModel.activeSearchQuery,
            isQuickPasteModifierHeld: viewModel.isQuickPasteModifierHeld,
            isAIEnabled: viewModel.aiSettingsViewModel.isAIEnabled,
            quickPasteIndex: quickPasteIndexesByItemID[id],
            isListScrolling: isListScrolling,
            isQuickLookPresented: viewModel.quickLookItem?.id == id,
            linkDisplayMode: linkDisplayMode
        )
        .equatable()
        .id(id)
        .contentShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
        .help(pasteHelpText)
        .clipboardQuickPasteVisibleFrame(
            id: id,
            sourceIndex: sourceIndex,
            coordinateSpaceName: quickPasteCoordinateSpaceName,
            isTrackingEnabled: viewModel.isQuickPasteModifierHeld && !isListScrolling
        )
        .transition(.opacity)
    }
}

#Preview {
    ClipboardPasteHorizontalPreview()
}

private struct ClipboardPasteHorizontalPreview: View {
    @FocusState private var focusedField: ClipboardPanelFocusField?

    var body: some View {
        ClipboardPasteHorizontalView(
            viewModel: ClipboardViewModel(),
            focusedField: _focusedField
        )
    }
}
