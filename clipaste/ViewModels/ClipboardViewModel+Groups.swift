import AppKit
import Combine
import SwiftUI

extension ClipboardViewModel {
    func selectGroup(_ groupID: UUID?) {
        selectedGroupID = groupID
    }

    func addNewGroup() {
        print("触发添加新分组")
    }

    func loadCustomGroups() {
        // 分组数据量极小,直接在 MainActor 用 mainContext 同步读取,
        // 避免 @ModelActor(Background QoS) 读被 MainActor(user-interactive) await
        // 产生的优先级反转 (Hang Risk)。
        let latestGroups = StorageManager.shared.fetchAllGroupsOnMain()
        applyCustomGroups(latestGroups)
    }

    func applyCustomGroups(_ latestGroups: [ClipboardGroupItem]) {
        customGroups = latestGroups

        if let selectedGroupId,
           latestGroups.contains(where: { $0.id == selectedGroupId }) == false {
            self.selectedGroupId = nil
            scopeCommitGeneration &+= 1
        }

        if let draggedGroup,
           latestGroups.contains(where: { $0.id == draggedGroup.id }) == false {
            self.draggedGroup = nil
        }
    }

    func moveGroup(from sourceId: String, relativeTo destinationId: String, insertAfter: Bool) {
        guard sourceId != destinationId,
              let sourceIndex = customGroups.firstIndex(where: { $0.id == sourceId }),
              customGroups.contains(where: { $0.id == destinationId }) else { return }

        let draggedGroup = customGroups.remove(at: sourceIndex)
        guard let destinationIndex = customGroups.firstIndex(where: { $0.id == destinationId }) else {
            customGroups.insert(draggedGroup, at: min(sourceIndex, customGroups.count))
            return
        }

        let insertionIndex = insertAfter ? destinationIndex + 1 : destinationIndex
        customGroups.insert(draggedGroup, at: min(max(insertionIndex, 0), customGroups.count))
    }

    func saveGroupOrder() {
        StorageManager.shared.updateGroupOrder(groupIDs: customGroups.map(\.id))
    }

    func createNewGroup(name: String, systemIconName: String? = nil) {
        StorageManager.shared.createGroup(name: name, systemIconName: systemIconName)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            self.loadCustomGroups()
        }
    }

    func assignItemToGroup(item: ClipboardItem, group: ClipboardGroupItem) {
        updateItem(id: item.id) { updatedItem in
            if updatedItem.groupIDs.contains(group.id) == false {
                updatedItem.groupIDs.append(group.id)
            }
        }

        StorageManager.shared.assignToGroup(hash: item.contentHash, groupId: group.id)
    }

    func renameGroup(group: ClipboardGroupItem, newName: String) {
        if let index = customGroups.firstIndex(where: { $0.id == group.id }) {
            customGroups[index] = ClipboardGroupItem(id: group.id, name: newName, systemIconName: group.systemIconName, sortOrder: group.sortOrder)
        }
        StorageManager.shared.renameGroup(id: group.id, newName: newName)
    }

    func updateGroupIcon(group: ClipboardGroupItem, newIcon: String?) {
        if let index = customGroups.firstIndex(where: { $0.id == group.id }) {
            customGroups[index] = ClipboardGroupItem(id: group.id, name: group.name, systemIconName: newIcon, sortOrder: group.sortOrder)
        }
        StorageManager.shared.updateGroupIcon(id: group.id, newIcon: newIcon)
    }

    func deleteGroup(group: ClipboardGroupItem) {
        if selectedGroupId == group.id {
            selectedGroupId = nil
            scopeCommitGeneration &+= 1
        }
        if draggedGroup?.id == group.id {
            draggedGroup = nil
        }
        withAnimation {
            customGroups.removeAll(where: { $0.id == group.id })
            var updatedItems = items
            var didMutateItems = false
            for index in updatedItems.indices where updatedItems[index].groupIDs.contains(group.id) {
                updatedItems[index].groupIDs.removeAll(where: { $0 == group.id })
                didMutateItems = true
            }
            if didMutateItems {
                isDisplayedScopeCommitSuppressed = true
                items = updatedItems
                isDisplayedScopeCommitSuppressed = false
            }
            refreshDisplayedItemsFromCurrentScope()
        }
        StorageManager.shared.deleteGroup(id: group.id)
    }

    var visibleSmartFilters: [ClipboardContentType] {
        isSmartGroupsEnabled ? ClipboardContentType.filterCategories : []
    }

    var visibleBuiltInGroups: [ClipboardBuiltInGroup] {
        [.favorites]
    }

    var isAllScopeSelected: Bool {
        currentFilter == nil && selectedBuiltInGroup == nil && selectedGroupId == nil
    }

    func isSmartFilterSelected(_ type: ClipboardContentType) -> Bool {
        currentFilter == type && selectedBuiltInGroup == nil && selectedGroupId == nil
    }

    func isBuiltInGroupSelected(_ group: ClipboardBuiltInGroup) -> Bool {
        selectedBuiltInGroup == group && currentFilter == nil && selectedGroupId == nil
    }

    func isCustomGroupSelected(_ groupID: String) -> Bool {
        selectedGroupId == groupID
    }

    func showAllItems() {
        activateDisplayedScope(filter: nil, builtInGroup: nil, groupID: nil)
    }

    func showCustomGroup(_ groupID: String) {
        activateDisplayedScope(filter: nil, builtInGroup: nil, groupID: groupID)
    }

    func showSmartFilter(_ type: ClipboardContentType) {
        activateDisplayedScope(filter: type, builtInGroup: nil, groupID: nil)
    }

    func showBuiltInGroup(_ group: ClipboardBuiltInGroup) {
        activateDisplayedScope(filter: nil, builtInGroup: group, groupID: nil)
    }

    func selectNextGroup() {
        let slots = unifiedGroups
        guard slots.count > 1 else { return }
        let index = slots.firstIndex(of: currentSlot) ?? 0
        let next = (index + 1) % slots.count
        applySlot(slots[next])
    }

    func selectPreviousGroup() {
        let slots = unifiedGroups
        guard slots.count > 1 else { return }
        let index = slots.firstIndex(of: currentSlot) ?? 0
        let previous = (index - 1 + slots.count) % slots.count
        applySlot(slots[previous])
    }

    func setupGroupSwitchSubscriptions() {
        NotificationCenter.default.publisher(for: .selectNextGroup)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.selectNextGroup() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .selectPreviousGroup)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.selectPreviousGroup() }
            .store(in: &cancellables)
    }

    func setupSmartGroupsGuard() {
        UserDefaults.standard.publisher(for: \.enable_smart_groups)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isEnabled in
                guard let self else { return }
                self.isSmartGroupsEnabled = isEnabled
                let slots = self.unifiedGroups
                if !slots.contains(self.currentSlot), let first = slots.first {
                    self.applySlot(first)
                }
            }
            .store(in: &cancellables)
    }
}

private extension ClipboardViewModel {
    var unifiedGroups: [UnifiedGroupSlot] {
        var slots: [UnifiedGroupSlot] = [.all]
        slots += customGroups.map { .userGroup($0.id) }
        slots += visibleBuiltInGroups.map { .builtIn($0) }
        if isSmartGroupsEnabled {
            slots += ClipboardContentType.filterCategories.map { .smartFilter($0) }
        }
        return slots
    }

    var currentSlot: UnifiedGroupSlot {
        if let groupId = selectedGroupId {
            return .userGroup(groupId)
        }
        if let filter = currentFilter {
            return .smartFilter(filter)
        }
        if let selectedBuiltInGroup {
            return .builtIn(selectedBuiltInGroup)
        }
        return .all
    }

    func applySlot(_ slot: UnifiedGroupSlot) {
        switch slot {
        case .all:
            showAllItems()
        case .smartFilter(let type):
            showSmartFilter(type)
        case .builtIn(let group):
            showBuiltInGroup(group)
        case .userGroup(let id):
            showCustomGroup(id)
        }
    }

    func activateDisplayedScope(filter: ClipboardContentType?, builtInGroup: ClipboardBuiltInGroup?, groupID: String?) {
        guard currentFilter != filter || selectedBuiltInGroup != builtInGroup || selectedGroupId != groupID else {
            return
        }

        shouldResetSelectionToFirstDisplayedItem = true
        scopePresentationGeneration &+= 1
        let generation = scopePresentationGeneration
        isScopeRefreshSuppressed = true
        currentFilter = filter
        selectedBuiltInGroup = builtInGroup
        selectedGroupId = groupID
        isScopeRefreshSuppressed = false

        commitDisplayedScope(
            groupId: groupID,
            typeFilter: filter,
            builtInGroup: builtInGroup,
            generation: generation
        )
    }

    private func commitDisplayedScope(
        groupId: String?,
        typeFilter: ClipboardContentType?,
        builtInGroup: ClipboardBuiltInGroup?,
        generation: UInt
    ) {
        guard activeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            performAsyncFilter(
                query: activeSearchQuery,
                items: items,
                groupId: groupId,
                typeFilter: typeFilter,
                builtInGroup: builtInGroup,
                disablesPrimaryCommitAnimation: true
            ) { [weak self] in
                guard let self, self.scopePresentationGeneration == generation else { return }
                self.scopeCommitGeneration &+= 1
            }
            return
        }

        let visibleIDs = items.compactMap { item -> UUID? in
            if let groupId, item.groupIDs.contains(groupId) == false { return nil }
            if let typeFilter, item.contentType != typeFilter { return nil }
            if let builtInGroup, builtInGroup.matches(item) == false { return nil }
            return item.id
        }
        let visibleItems = visibleIDs.compactMap(item(for:))

        let requiresDatabaseSnapshot = hasLoadedFullHistory == false && (groupId != nil || typeFilter != nil || builtInGroup != nil)
        if requiresDatabaseSnapshot {
            resolveScopeSnapshotBeforeCommit(
                groupId: groupId,
                typeFilter: typeFilter,
                builtInGroup: builtInGroup,
                generation: generation
            )
            return
        }

        commitResolvedScope(
            resolvedIDs: visibleIDs,
            resolvedItems: visibleItems,
            generation: generation
        )
    }

    private func resolveScopeSnapshotBeforeCommit(
        groupId: String?,
        typeFilter: ClipboardContentType?,
        builtInGroup: ClipboardBuiltInGroup?,
        generation: UInt
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let databaseItems = await StorageManager.shared.fetchItemsByScope(
                groupId: groupId,
                favoritesOnly: builtInGroup == .favorites,
                typeFilterRawValue: typeFilter?.rawValue,
                fetchLimit: 500,
                offset: 0
            )
            guard !Task.isCancelled, self.scopePresentationGeneration == generation else { return }

            let existingKeys = self.items.map {
                ClipboardItemDeduplicationKey(id: $0.id, contentHash: $0.contentHash)
            }
            let candidateKeys = databaseItems.map {
                ClipboardItemDeduplicationKey(id: $0.id, contentHash: $0.contentHash)
            }
            let newItems = ClipboardItemDeduplicationPolicy.uniqueAppendIndexes(
                existing: existingKeys,
                incoming: candidateKeys
            ).map { databaseItems[$0] }
            if !newItems.isEmpty {
                self.isDisplayedScopeCommitSuppressed = true
                self.mergeItems(newItems, prepend: false)
                self.isDisplayedScopeCommitSuppressed = false
            }

            var seenIDs: Set<UUID> = []
            let resolvedIDs: [UUID] = databaseItems.compactMap { dbItem in
                let canonicalID = self.item(for: dbItem.id)?.id
                    ?? self.itemIndexByHash[dbItem.contentHash].map { self.items[$0].id }
                guard let canonicalID, seenIDs.insert(canonicalID).inserted else { return nil }
                return canonicalID
            }
            let resolvedItems = resolvedIDs.compactMap(self.item(for:))
            self.commitResolvedScope(
                resolvedIDs: resolvedIDs,
                resolvedItems: resolvedItems,
                generation: generation
            )
        }
    }

    private func commitResolvedScope(
        resolvedIDs: [UUID],
        resolvedItems: [ClipboardItem],
        generation: UInt
    ) {
        guard scopePresentationGeneration == generation else { return }

        var transaction = Transaction()
        transaction.disablesAnimations = true
        transaction.animation = nil
        withTransaction(transaction) {
            applyDisplayedItemIDsIfChanged(resolvedIDs)
            if shouldResetSelectionToFirstDisplayedItem {
                shouldResetSelectionToFirstDisplayedItem = false
                selectFirstDisplayedItem(animatedScroll: false)
            }
            scopeCommitGeneration &+= 1
        }

        Task.detached(priority: .utility) { [weak self] in
            await self?.prepareDisplayedScopeResources(resolvedItems, generation: generation)
        }
    }


    func prepareDisplayedScopeResources(_ visibleItems: [ClipboardItem], generation: UInt) async {
        guard scopePresentationGeneration == generation else { return }

        let layoutRaw = UserDefaults.standard.string(forKey: "clipboardLayout") ?? AppLayoutMode.horizontal.rawValue
        let layout = AppLayoutMode(rawValue: layoutRaw) ?? .horizontal
        let thumbnailMaxPixelSize = layout == .horizontal ? 320 : 160

        let firstPageItems = Array(visibleItems.prefix(ClipboardHistoryWarmCache.defaultLimit))
        await ListRenderEngine.shared.prewarmTextPreviews(for: firstPageItems)
        for item in firstPageItems where item.hasImagePreview || item.hasImageData {
            guard scopePresentationGeneration == generation else { return }
            _ = await ClipboardImagePipeline.shared.thumbnail(for: item.id, maxPixelSize: thumbnailMaxPixelSize)
        }
    }
}
