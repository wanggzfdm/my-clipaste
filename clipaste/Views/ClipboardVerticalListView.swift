import SwiftUI

struct ClipboardVerticalListView: View {
    var viewModel: ClipboardViewModel
    @FocusState var focusedField: ClipboardPanelFocusField?
    @AppStorage("clipboardLayout") private var clipboardLayout: AppLayoutMode = .horizontal
    @AppStorage("previewPanelMode") private var previewPanelMode: PreviewPanelMode = .disabled
    @AppStorage("autoPreview") private var autoPreview = true
    @AppStorage("appTheme") private var appTheme: AppTheme = .system
    @State private var previewPanelViewModel = ClipboardPreviewPanelViewModel()
    @State private var quickPasteIndexesByItemID: [UUID: Int] = [:]

    // Layout constants
    private let previewAnimationDuration: Double = 0.3
    private let quickPasteCoordinateSpaceName = "ClipboardVerticalQuickPasteSpace"

    private var isCompact: Bool {
        clipboardLayout == .compact
    }

    private var isPreviewEnabled: Bool {
        previewPanelMode == .enabled
    }

    private var shouldAutoPreview: Bool {
        clipboardLayout == .vertical && isPreviewEnabled && autoPreview
    }

    private var shouldUseQuickLookAutoPreview: Bool {
        clipboardLayout == .vertical && autoPreview && !isPreviewEnabled
    }

    private var itemSpacing: CGFloat {
        isCompact ? 2 : 8
    }

    private var horizontalPadding: CGFloat {
        isCompact ? 4 : 12
    }

    private var verticalPadding: CGFloat {
        isCompact ? 6 : 12
    }

    var body: some View {
        HStack(spacing: 0) {
            // Main list content
            listContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Preview panel
            if isPreviewEnabled, let previewItem = previewPanelViewModel.selectedItem {
                ClipboardItemPreviewView(item: previewItem)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
        .animation(.spring(response: previewAnimationDuration, dampingFraction: 0.85), value: previewPanelViewModel.selectedItem?.id)
        .onChange(of: viewModel.selectedItemIDs) { _, _ in
            previewPanelViewModel.handleSelectionChange(
                items: viewModel.displayedItems,
                selectedItemIDs: viewModel.selectedItemIDs,
                isPreviewEnabled: shouldAutoPreview
            )
            viewModel.scheduleAutoPreviewForSelectionIfNeeded(
                isEnabled: shouldUseQuickLookAutoPreview
            )
        }
        .onChange(of: viewModel.listContentEpoch) { _, _ in
            previewPanelViewModel.reconcile(
                items: viewModel.displayedItems,
                selectedItemIDs: viewModel.selectedItemIDs,
                isPreviewEnabled: shouldAutoPreview
            )
        }
        .onChange(of: previewPanelMode) { _, _ in
            previewPanelViewModel.handlePreviewModeChange(
                items: viewModel.displayedItems,
                selectedItemIDs: viewModel.selectedItemIDs,
                isPreviewEnabled: shouldAutoPreview
            )
            viewModel.presentAutoPreviewForSelectionIfNeeded(
                isEnabled: shouldUseQuickLookAutoPreview
            )
        }
        .onChange(of: autoPreview) { _, _ in
            previewPanelViewModel.handlePreviewModeChange(
                items: viewModel.displayedItems,
                selectedItemIDs: viewModel.selectedItemIDs,
                isPreviewEnabled: shouldAutoPreview
            )
            viewModel.presentAutoPreviewForSelectionIfNeeded(
                isEnabled: shouldUseQuickLookAutoPreview
            )
        }
        .onAppear {
            previewPanelViewModel.handlePreviewModeChange(
                items: viewModel.displayedItems,
                selectedItemIDs: viewModel.selectedItemIDs,
                isPreviewEnabled: shouldAutoPreview
            )
        }
    }

    @ViewBuilder
    private var listContent: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewportProxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: itemSpacing) {
                        ForEach(Array(viewModel.displayedItemIDs.enumerated()), id: \.element) { index, itemID in
                            if let item = viewModel.item(for: itemID) {
                            verticalItem(
                                item: item,
                                index: index
                            )
                                .id(item.id)
                                .clipboardQuickPasteVisibleFrame(
                                    id: item.id,
                                    sourceIndex: index,
                                    coordinateSpaceName: quickPasteCoordinateSpaceName
                                )
                                .transition(.opacity)
                            }
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                }
                .coordinateSpace(name: quickPasteCoordinateSpaceName)
                .onPreferenceChange(ClipboardQuickPasteVisibleFramePreferenceKey.self) { frames in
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
                })
                .onDeleteCommand {
                    viewModel.deleteSelection(isCommandHeld: false)
                }
                .onAppear {
                    scrollToPrimarySelection(with: proxy, animated: false)
                    previewPanelViewModel.handlePreviewModeChange(
                        items: viewModel.displayedItems,
                        selectedItemIDs: viewModel.selectedItemIDs,
                        isPreviewEnabled: shouldAutoPreview
                    )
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
                    guard let firstID = viewModel.displayedItemIDs.first else { return }
                    scrollToItem(with: proxy, itemID: firstID, animated: false)
                }
                .frame(maxHeight: .infinity)
            }
        }
        // 材质由 ClipboardMainView 最外层统一提供，此处不做局部 background
    }

    @ViewBuilder
    private func verticalItem(item: ClipboardItem, index: Int) -> some View {
        let quickPasteIndex = quickPasteIndexesByItemID[item.id]
        let onHover: (Bool) -> Void = { isHovering in
            previewPanelViewModel.handleHoverChange(
                for: item,
                isHovering: isHovering,
                items: viewModel.displayedItems,
                selectedItemIDs: viewModel.selectedItemIDs,
                isPreviewEnabled: shouldAutoPreview
            )
        }

        if appTheme.panelVisualStyle == .paste {
            ClipboardPasteVerticalItemView(
                item: item,
                viewModel: viewModel,
                quickPasteIndex: quickPasteIndex,
                usesPreviewPanel: isPreviewEnabled,
                allowsAutoPreview: clipboardLayout == .vertical,
                onHoverChange: onHover
            )
        } else {
            ClipboardVerticalItemView(
                item: item,
                viewModel: viewModel,
                quickPasteIndex: quickPasteIndex,
                usesPreviewPanel: isPreviewEnabled,
                allowsAutoPreview: clipboardLayout == .vertical,
                onHoverChange: onHover
            )
        }
    }

    private func updateQuickPasteIndexes(
        frames: [ClipboardQuickPasteVisibleFrame],
        viewportSize: CGSize
    ) {
        let resolvedIndexes = ClipboardQuickPasteVisibleIndexResolver.resolve(
            frames: frames,
            viewportSize: viewportSize,
            axis: .vertical,
            itemIDsInDisplayOrder: viewModel.displayedItemIDs
        )

        guard resolvedIndexes != quickPasteIndexesByItemID else { return }
        quickPasteIndexesByItemID = resolvedIndexes
    }

    // MARK: - Scroll Management

    private func scrollToPrimarySelection(with proxy: ScrollViewProxy, animated: Bool) {
        guard let selectedID = viewModel.lastSelectedID ?? viewModel.selectedItemIDs.first else { return }
        scrollToItem(with: proxy, itemID: selectedID, animated: animated)
    }

    private func scrollToItem(with proxy: ScrollViewProxy, itemID: UUID, animated: Bool) {
        let targetAnchor: UnitPoint = itemID == viewModel.displayedItemIDs.first ? .top : .center
        if animated {
            withAnimation(.easeInOut(duration: 0.16)) {
                proxy.scrollTo(itemID, anchor: targetAnchor)
            }
        } else {
            proxy.scrollTo(itemID, anchor: targetAnchor)
        }
    }
}

#Preview {
    ClipboardVerticalListPreview()
}

private struct ClipboardVerticalListPreview: View {
    @FocusState private var focusedField: ClipboardPanelFocusField?

    var body: some View {
        ClipboardVerticalListView(
            viewModel: ClipboardViewModel(),
            focusedField: _focusedField
        )
    }
}
