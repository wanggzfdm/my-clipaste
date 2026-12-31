import AppKit
import Combine
import SwiftUI

extension ClipboardViewModel {
    func setupFilterPipeline() {
        performAsyncFilter(
            query: searchInput,
            items: items,
            groupId: selectedGroupId,
            typeFilter: currentFilter,
            builtInGroup: selectedBuiltInGroup
        )
    }

    func scheduleFilterForSearchInput() {
        searchDebounceTask?.cancel()
        let query = searchInput
        let isEffectivelyEmpty = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        searchDebounceTask = Task { [weak self] in
            if isEffectivelyEmpty == false {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard Task.isCancelled == false, let self else { return }
            self.activeSearchQuery = query
            self.performAsyncFilter(
                query: query,
                items: self.items,
                groupId: self.selectedGroupId,
                typeFilter: self.currentFilter,
                builtInGroup: self.selectedBuiltInGroup
            )
        }
    }

    func refreshFilterForDataOrScopeChange() {
        performAsyncFilter(
            query: activeSearchQuery,
            items: items,
            groupId: selectedGroupId,
            typeFilter: currentFilter,
            builtInGroup: selectedBuiltInGroup
        )
    }

    func applyImmediateScopeFilter(
        groupId: String?,
        typeFilter: ClipboardContentType?,
        builtInGroup: ClipboardBuiltInGroup?
    ) {
        guard activeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let visibleIDs = items.compactMap { item -> UUID? in
            if let groupId, item.groupIDs.contains(groupId) == false { return nil }
            if let typeFilter, item.contentType != typeFilter { return nil }
            if let builtInGroup, builtInGroup.matches(item) == false { return nil }
            return item.id
        }

        var transaction = Transaction()
        transaction.disablesAnimations = true
        transaction.animation = nil
        withTransaction(transaction) {
            applyDisplayedItemIDsIfChanged(visibleIDs)
        }

        let visibleItems = visibleIDs.compactMap(item(for:))
        Task { @MainActor in
            await ListRenderEngine.shared.prewarmTextPreviews(for: visibleItems)
        }
    }

    func performAsyncFilter(
        query: String,
        items: [ClipboardItem],
        groupId: String?,
        typeFilter: ClipboardContentType?,
        builtInGroup: ClipboardBuiltInGroup?,
        disablesPrimaryCommitAnimation: Bool = false,
        onPrimaryCommit: (@MainActor () -> Void)? = nil
    ) {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        filterTask?.cancel()
        filterGeneration &+= 1
        let thisGeneration = filterGeneration

        if cleanQuery.isEmpty && groupId == nil && typeFilter == nil && builtInGroup == nil {
            commitPrimaryDisplayedItemIDs(
                items.map(\.id),
                disablesAnimation: disablesPrimaryCommitAnimation,
                onCommit: onPrimaryCommit
            )
            return
        }

        let hasScopeFilter = groupId != nil || typeFilter != nil || builtInGroup != nil
        let needsDatabaseSupplement = hasLoadedFullHistory == false && (!cleanQuery.isEmpty || hasScopeFilter)
        let snapshots = items.map { item in
            ClipboardFilterSnapshot(
                id: item.id,
                contentTypeRawValue: item.contentType.rawValue,
                groupIDs: item.groupIDs,
                isPinned: item.isPinned,
                searchableText: item.searchableText ?? item.rawText ?? item.textPreview,
                appName: item.appName
            )
        }

        filterTask = Task(priority: .userInitiated) { [weak self] in
            let result = await ClipboardFilterEngine.filteredIDs(
                snapshots: snapshots,
                query: cleanQuery,
                groupID: groupId,
                typeFilterRawValue: typeFilter?.rawValue,
                favoritesOnly: builtInGroup == .favorites
            )

            guard case let .completed(filteredIDs) = result,
                  Task.isCancelled == false,
                  let self,
                  self.filterGeneration == thisGeneration else { return }
            self.commitPrimaryDisplayedItemIDs(
                filteredIDs,
                disablesAnimation: disablesPrimaryCommitAnimation,
                onCommit: onPrimaryCommit
            )

            guard needsDatabaseSupplement else { return }

            if cleanQuery.isEmpty {
                await self.runDatabaseScopeSupplement(
                    typeFilter: typeFilter,
                    groupId: groupId,
                    builtInGroup: builtInGroup,
                    visibleIDs: filteredIDs,
                    generation: thisGeneration
                )
            } else {
                await self.runDatabaseSearchSupplement(
                    query: cleanQuery,
                    typeFilter: typeFilter,
                    groupId: groupId,
                    builtInGroup: builtInGroup,
                    visibleIDs: filteredIDs,
                    generation: thisGeneration
                )
            }
        }
    }

    @MainActor
    private func runDatabaseScopeSupplement(
        typeFilter: ClipboardContentType?,
        groupId: String?,
        builtInGroup: ClipboardBuiltInGroup?,
        visibleIDs: [UUID],
        generation: UInt
    ) async {
        let storage = StorageManager.shared
        let dbResults = await storage.fetchItemsByScope(
            groupId: groupId,
            favoritesOnly: builtInGroup == .favorites,
            typeFilterRawValue: typeFilter?.rawValue,
            fetchLimit: 500,
            offset: 0
        )

        guard Task.isCancelled == false, filterGeneration == generation else { return }
        guard dbResults.isEmpty == false else { return }

        let existingKeys = items.map {
            ClipboardItemDeduplicationKey(id: $0.id, contentHash: $0.contentHash)
        }
        let candidateKeys = dbResults.map {
            ClipboardItemDeduplicationKey(id: $0.id, contentHash: $0.contentHash)
        }
        let acceptedIndexes = ClipboardItemDeduplicationPolicy.uniqueAppendIndexes(
            existing: existingKeys,
            incoming: candidateKeys
        )
        let newItems = acceptedIndexes.map { dbResults[$0] }

        guard newItems.isEmpty == false else { return }
        guard Task.isCancelled == false, filterGeneration == generation else { return }

        isDisplayedScopeCommitSuppressed = true
        mergeItems(newItems, prepend: false)
        isDisplayedScopeCommitSuppressed = false
        applyDisplayedItemIDsIfChanged(visibleIDs + newItems.map(\.id))
    }

    @MainActor
    private func runDatabaseSearchSupplement(
        query: String,
        typeFilter: ClipboardContentType?,
        groupId: String?,
        builtInGroup: ClipboardBuiltInGroup?,
        visibleIDs: [UUID],
        generation: UInt
    ) async {
        let storage = StorageManager.shared
        let dbResults = await storage.fetchItemsPage(
            searchText: query,
            fetchLimit: Self.databaseSearchPageSize,
            offset: 0
        )

        guard Task.isCancelled == false, filterGeneration == generation else { return }
        guard dbResults.isEmpty == false else { return }

        let scopedResults = dbResults.filter { item in
            if let typeFilter, item.contentType != typeFilter { return false }
            if let groupId, item.groupIDs.contains(groupId) == false { return false }
            if let builtInGroup, builtInGroup.matches(item) == false { return false }
            return true
        }

        let existingKeys = items.map {
            ClipboardItemDeduplicationKey(id: $0.id, contentHash: $0.contentHash)
        }
        let candidateKeys = scopedResults.map {
            ClipboardItemDeduplicationKey(id: $0.id, contentHash: $0.contentHash)
        }
        let acceptedIndexes = ClipboardItemDeduplicationPolicy.uniqueAppendIndexes(
            existing: existingKeys,
            incoming: candidateKeys
        )
        let newItems = acceptedIndexes.map { scopedResults[$0] }

        guard newItems.isEmpty == false else { return }
        guard Task.isCancelled == false, filterGeneration == generation else { return }

        isDisplayedScopeCommitSuppressed = true
        mergeItems(newItems, prepend: false)
        isDisplayedScopeCommitSuppressed = false
        applyDisplayedItemIDsIfChanged(visibleIDs + newItems.map(\.id))
    }

    private func commitPrimaryDisplayedItemIDs(
        _ newIDs: [UUID],
        disablesAnimation: Bool,
        onCommit: (@MainActor () -> Void)?
    ) {
        if disablesAnimation {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            transaction.animation = nil
            withTransaction(transaction) {
                applyDisplayedItemIDsIfChanged(newIDs)
            }
        } else {
            applyDisplayedItemIDsIfChanged(newIDs)
        }
        onCommit?()
    }

    func applyDisplayedItemIDsIfChanged(_ newIDs: [UUID]) {
        let refreshedCache = newIDs.compactMap(item(for:))
        guard displayedItemIDs != newIDs else {
            displayedItemsCache = refreshedCache
            return
        }

        displayedItemIDs = newIDs
        displayedItemsCache = refreshedCache
        listContentEpoch &+= 1
        reconcileSelectionAfterDisplayedItemsChange()
    }

}
