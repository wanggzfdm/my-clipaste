import AppKit
import Combine
import SwiftUI

extension ClipboardViewModel {
    func loadData(mode: DataLoadMode = .fullRefresh) {
        dataLoadGeneration &+= 1
        let generation = dataLoadGeneration
        historyLoadTask?.cancel()

        if items.isEmpty {
            isInitialHistoryLoading = true
        }

        // 读路径的优先级反转由 StorageManager.detachedRead 统一兜底,
        // 这里保持普通 MainActor Task 即可。
        historyLoadTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }

            let firstPage = await StorageManager.shared.fetchItemsPage(
                searchText: "",
                fetchLimit: Self.initialVisibleItemBatchSize,
                offset: 0
            )

            guard !Task.isCancelled else { return }
            self.applyInitialHistoryPage(
                firstPage,
                generation: generation,
                mode: mode
            )

            guard firstPage.count == Self.initialVisibleItemBatchSize else {
                self.finishHistoryLoadingIfCurrent(generation: generation, loadedCount: firstPage.count)
                return
            }

            var offset = firstPage.count
            var totalLoaded = firstPage.count

            while !Task.isCancelled {
                // 内存窗口护栏：超过上限后停止后台分页，后续搜索走 SQL 直查路径，
                // 避免常驻数组无界增长导致的内存压力和搜索遍历放大。
                guard totalLoaded < Self.backgroundLoadMaxItems else {
                    self.finishHistoryLoadingIfCurrent(
                        generation: generation,
                        loadedCount: totalLoaded,
                        fullyLoaded: false
                    )
                    return
                }

                let remainingCap = Self.backgroundLoadMaxItems - totalLoaded
                let pageLimit = min(Self.backgroundPageBatchSize, remainingCap)

                let page = await StorageManager.shared.fetchItemsPage(
                    searchText: "",
                    fetchLimit: pageLimit,
                    offset: offset
                )

                guard !Task.isCancelled else { return }

                if page.isEmpty {
                    self.finishHistoryLoadingIfCurrent(generation: generation, loadedCount: totalLoaded)
                    return
                }

                totalLoaded += page.count
                offset += page.count
                self.appendHistoryPage(page, generation: generation, loadedCount: totalLoaded)

                if page.count < pageLimit {
                    self.finishHistoryLoadingIfCurrent(generation: generation, loadedCount: totalLoaded)
                    return
                }
            }
        }
    }

    func applyLoadedItems(_ mappedItems: [ClipboardItem]) {
        let shouldAnimateVisibleDiff = isPanelPresentationActive && !displayedItemIDs.isEmpty
        let wasInitialLoading = isInitialHistoryLoading
        let previousFirstID = displayedItemIDs.first

        isDisplayedScopeCommitSuppressed = true
        replaceItems(mappedItems)
        isDisplayedScopeCommitSuppressed = false

        // Keep displayedItemIDs in sync with the newly loaded items before
        // reconciling selection. Relying on the async filter pipeline alone can
        // leave one activation frame using the previous display order.
        if shouldAnimateVisibleDiff {
            isInitialHistoryLoading = false
            withAnimation(.easeInOut(duration: 0.24)) {
                refreshDisplayedItemsFromCurrentScope()
            }
        } else if wasInitialLoading && !mappedItems.isEmpty {
            withAnimation(.easeOut(duration: 0.18)) {
                isInitialHistoryLoading = false
                refreshDisplayedItemsFromCurrentScope()
            }
        } else {
            isInitialHistoryLoading = false
            refreshDisplayedItemsFromCurrentScope()
        }

        if !activeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refreshFilterForDataOrScopeChange()
        }

        if applyDeferredAutoSelectFirstItemIfNeeded(
            animatedScroll: shouldAnimateVisibleDiff && displayedItemIDs.first != previousFirstID
        ) {
            return
        }

        let validIDs = Set(mappedItems.map(\.id))
        let staleIDs = selectedItemIDs.subtracting(validIDs)
        if !staleIDs.isEmpty {
            selectedItemIDs.subtract(staleIDs)
        }
        if let anchor = lastSelectedID, !validIDs.contains(anchor) {
            lastSelectedID = nil
        }

        reconcileSelectionAfterDisplayedItemsChange()
    }

    @MainActor
    func applyInitialHistoryPage(_ pageItems: [ClipboardItem], generation: UInt, mode: DataLoadMode) {
        guard generation == dataLoadGeneration else { return }

        if mode == .visibleFirst, items.isEmpty == false {
            let shouldAnimateVisibleDiff = isPanelPresentationActive && !displayedItemIDs.isEmpty
            let previousFirstID = displayedItemIDs.first

            isDisplayedScopeCommitSuppressed = true
            mergeItems(pageItems, prepend: true)
            isDisplayedScopeCommitSuppressed = false

            if shouldAnimateVisibleDiff {
                withAnimation(.easeInOut(duration: 0.24)) {
                    refreshDisplayedItemsFromCurrentScope()
                }
            } else {
                refreshDisplayedItemsFromCurrentScope()
            }

            if applyDeferredAutoSelectFirstItemIfNeeded(
                animatedScroll: shouldAnimateVisibleDiff && displayedItemIDs.first != previousFirstID
            ) {
                isInitialHistoryLoading = false
                isLoadingMoreHistory = pageItems.count == Self.initialVisibleItemBatchSize
                loadedHistoryCount = items.count
                hasLoadedFullHistory = ClipboardHistoryPagingState.isComplete(
                    count: pageItems.count,
                    limit: Self.initialVisibleItemBatchSize
                )
                return
            }

            reconcileSelectionAfterDisplayedItemsChange()
        } else {
            applyLoadedItems(pageItems)
        }

        isInitialHistoryLoading = false
        isLoadingMoreHistory = pageItems.count == Self.initialVisibleItemBatchSize
        loadedHistoryCount = items.count
        hasLoadedFullHistory = ClipboardHistoryPagingState.isComplete(
            count: pageItems.count,
            limit: Self.initialVisibleItemBatchSize
        )
    }

    @MainActor
    func appendHistoryPage(_ pageItems: [ClipboardItem], generation: UInt, loadedCount: Int) {
        guard generation == dataLoadGeneration else { return }

        isDisplayedScopeCommitSuppressed = true
        mergeItems(pageItems, prepend: false)
        isDisplayedScopeCommitSuppressed = false
        refreshDisplayedItemsFromCurrentScope()
        isInitialHistoryLoading = false
        isLoadingMoreHistory = true
        loadedHistoryCount = loadedCount
    }

    @MainActor
    func finishHistoryLoadingIfCurrent(generation: UInt, loadedCount: Int, fullyLoaded: Bool = true) {
        guard generation == dataLoadGeneration else { return }
        isInitialHistoryLoading = false
        isLoadingMoreHistory = false
        loadedHistoryCount = loadedCount
        // 内存窗口达到上限时 hasLoadedFullHistory 维持 false，让搜索路径知道
        // 需要回退到 SQL 直查；自然到达表尾时仍标记为 true。
        hasLoadedFullHistory = fullyLoaded && ClipboardHistoryPagingState.isComplete(
            count: loadedCount,
            limit: Self.backgroundLoadMaxItems
        )
    }

    @discardableResult
    private func applyDeferredAutoSelectFirstItemIfNeeded(animatedScroll: Bool = false) -> Bool {
        guard shouldAutoSelectFirstItemAfterNextRefresh else { return false }
        shouldAutoSelectFirstItemAfterNextRefresh = false

        guard displayedItemsForInteraction.isEmpty == false else {
            clearSelection()
            return true
        }

        selectFirstDisplayedItem(animatedScroll: animatedScroll)
        return true
    }
}
