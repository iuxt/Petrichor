import SwiftUI

struct LibrarySidebarView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @Binding var selectedFilterType: LibraryFilterType
    @Binding var selectedFilterItem: LibraryFilterItem?
    @Binding var pendingFilter: LibraryFilterRequest?
    @Binding var filteredItems: [LibraryFilterItem]
    @Binding var selectedSidebarItem: LibrarySidebarItem?

    @State private var searchText = ""
    @State private var pendingAlbumScrollID: UUID?
    @State private var sortAscending = true
    @State private var sortCache: SortCache?

    private struct SortCache {
        let input: [LibraryFilterItem]
        let sortAscending: Bool
        let filterType: LibraryFilterType
        let output: [LibraryFilterItem]
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header with filter type and search
            headerSection

            Divider()

            // Sidebar content
            ScrollViewReader { proxy in
                SidebarView(
                    filterItems: filteredItems,
                    filterType: selectedFilterType,
                    totalTracksCount: libraryManager.globalSearchText.isEmpty ?
                        libraryManager.totalTrackCount :
                        libraryManager.searchResults.count,
                    selectedItem: $selectedSidebarItem,
                    showAllItem: !libraryManager.globalSearchText.isEmpty,
                    onItemTap: { item in
                        handleItemSelection(item)
                    },
                    contextMenuItems: { item in
                        createContextMenuItems(for: item)
                    }
                )
                .onChange(of: pendingAlbumScrollID) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id, anchor: .center)
                    pendingAlbumScrollID = nil
                }
            }
        }
        .onAppear {
            // First update the filtered items
            updateFilteredItems()

            // Then initialize selection after items are available
            DispatchQueue.main.async {
               initializeSelection()
            }
        }
        .onChange(of: searchText) {
            updateFilteredItems()
        }
        .onChange(of: selectedFilterType) { _, newType in
            if pendingFilter?.filterType == newType { applyPendingFilter() }
            else { handleFilterTypeChange(newType) }
        }
        .onChange(of: libraryManager.tracks) {
            updateFilteredItems()
        }
        .onChange(of: sortAscending) {
            // Re-sort items when sort order changes
            updateFilteredItems()
        }
        .onChange(of: libraryManager.globalSearchText) { oldValue, newValue in
            updateFilteredItems()
            if !oldValue.isEmpty && newValue.isEmpty, selectedFilterItem?.isAllItem == true {
                selectedFilterItem = filteredItems.first
                selectedSidebarItem = selectedFilterItem.map { LibrarySidebarItem(filterItem: $0) }
            }
        }
        .onChange(of: pendingFilter, initial: true) {
            if let request = pendingFilter, selectedFilterType != request.filterType {
                selectedFilterType = request.filterType
            } else {
                applyPendingFilter()
            }
        }
        .onChange(of: libraryManager.searchResults) {
            updateFilteredItems()
            if !libraryManager.globalSearchText.isEmpty, selectedFilterItem?.isAllItem == true {
                selectAllSearchResults()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange)) { _ in
            updateFilteredItems()
        }
    }

    // MARK: - Header Section

    private var headerSection: some View {
        ListHeader(opaque: true) {
            // Filter type dropdown - now icons-only
            IconOnlyDropdown(
                items: LibraryFilterType.allCases,
                selection: $selectedFilterType,
                iconProvider: { $0.icon },
                tooltipProvider: { $0.pluralDisplayName }
            )

            // Filter bar
            SearchInputField(
                text: $searchText,
                placeholder: selectedFilterType.filterPlaceholder,
                fontSize: 11
            )

            // Sort button
            Button {
                sortAscending.toggle()
            } label: {
                Image(Icons.sortIcon(for: sortAscending))
                    .renderingMode(.template)
                    .scaleEffect(0.8)
            }
            .buttonStyle(.borderless)
            .hoverEffect(scale: 1.1)
            .help(sortAscending ? String(appLocalized: "Sort descending") : String(appLocalized: "Sort ascending"))
        }
    }

    // MARK: - Helper Methods

    private func applyPendingFilter() {
        guard let request = pendingFilter, request.filterType == selectedFilterType else { return }
        pendingFilter = nil
        let items = libraryManager.getLibraryFilterItems(for: request.filterType)
        guard let item = items.first(where: request.matches) else { return }
        libraryManager.globalSearchText = ""
        searchText = request.filterType == .albums ? "" : item.name
        updateFilteredItems()
        // The sort cache can reuse rows with different UUIDs from the manager's items.
        let row = filteredItems.first(where: request.matches) ?? item
        selectedFilterItem = row
        selectedSidebarItem = LibrarySidebarItem(filterItem: row)
        if request.filterType == .albums {
            pendingAlbumScrollID = row.id
        }
    }

    private func selectAllSearchResults() {
        let count = libraryManager.searchResults.count
        selectedFilterItem = LibraryFilterItem.allItem(for: selectedFilterType, totalCount: count)
        selectedSidebarItem = LibrarySidebarItem(allItemFor: selectedFilterType, count: count)
    }

    private func initializeSelection() {
        // When not in search mode and no selection exists, select the first item if available
        if selectedFilterItem == nil {
            if !libraryManager.globalSearchText.isEmpty {
                // In search mode, we can still use the "All" item
                let allItem = LibraryFilterItem.allItem(for: selectedFilterType, totalCount: libraryManager.searchResults.count)
                selectedFilterItem = allItem
            } else if !filteredItems.isEmpty {
                // Not in search mode, select the first available item
                selectedFilterItem = filteredItems.first
            }
        } else if let current = selectedFilterItem, !current.isAllItem,
                  let matching = filteredItems.first(where: { $0.name == current.name && $0.albumId == current.albumId }) {
            // Re-anchor to the current filteredItems instance so selection IDs align after the
            // sidebar was destroyed and recreated (e.g., after switching tabs).
            selectedFilterItem = matching
        }

        // Always sync the sidebar selection with the filter selection
        if let filterItem = selectedFilterItem {
            if filterItem.isAllItem {
                selectedSidebarItem = LibrarySidebarItem(allItemFor: selectedFilterType, count: libraryManager.searchResults.count)
            } else {
                selectedSidebarItem = LibrarySidebarItem(filterItem: filterItem)
            }
        }
    }

    private func handleItemSelection(_ item: LibrarySidebarItem) {
        if let filterItem = item.filterItem {
            selectedFilterItem = filterItem
        } else {
            selectAllSearchResults()
        }
    }

    private func handleFilterTypeChange(_ newType: LibraryFilterType) {
        // Update filtered items first to get the available items
        updateFilteredItems()
        
        // Reset selection when filter type changes
        if !libraryManager.globalSearchText.isEmpty {
            // In search mode, select "All"
            let totalCount = libraryManager.searchResults.count
            let allItem = LibraryFilterItem.allItem(for: newType, totalCount: totalCount)
            selectedFilterItem = allItem
            selectedSidebarItem = LibrarySidebarItem(allItemFor: newType, count: totalCount)
        } else if !filteredItems.isEmpty {
            // Not in search mode, select the first available item
            selectedFilterItem = filteredItems.first
            if let filterItem = selectedFilterItem {
                selectedSidebarItem = LibrarySidebarItem(filterItem: filterItem)
            }
        } else {
            // No items available
            selectedFilterItem = nil
            selectedSidebarItem = nil
        }

        searchText = ""
    }

    private func updateFilteredItems() {
        // Get items based on whether we're in search mode or not
        var items: [LibraryFilterItem]

        if !libraryManager.globalSearchText.isEmpty {
            items = selectedFilterType.getFilterItems(from: libraryManager.searchResults)
        } else {
            items = libraryManager.getLibraryFilterItems(for: selectedFilterType)
        }

        // Apply local sidebar search filter if present
        if !searchText.isEmpty {
            let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            items = items.filter { item in
                item.name.localizedCaseInsensitiveContains(trimmedSearch)
            }
        }

        // Apply custom sorting
        filteredItems = sortItemsWithUnknownLast(items)
    }

    // MARK: - Custom Sorting

    private func sortItemsWithUnknownLast(_ items: [LibraryFilterItem]) -> [LibraryFilterItem] {
        if let cache = sortCache,
           cache.sortAscending == sortAscending,
           cache.filterType == selectedFilterType,
           cache.input == items {
            return cache.output
        }

        var unknownItems: [LibraryFilterItem] = []
        var regularItems: [LibraryFilterItem] = []

        for item in items {
            if isUnknownItem(item) {
                unknownItems.append(item)
            } else {
                regularItems.append(item)
            }
        }

        // Sort regular items based on sortAscending state
        regularItems.sort { item1, item2 in
            let comparison = item1.name.localizedCaseInsensitiveCompare(item2.name)
            if comparison == .orderedSame, item1.filterType == .albums {
                return (item1.albumId ?? 0) < (item2.albumId ?? 0)
            }
            return sortAscending ?
                comparison == .orderedAscending :
                comparison == .orderedDescending
        }

        let result = regularItems + unknownItems
        sortCache = SortCache(
            input: items,
            sortAscending: sortAscending,
            filterType: selectedFilterType,
            output: result
        )
        return result
    }

    private func isUnknownItem(_ item: LibraryFilterItem) -> Bool {
        item.name == selectedFilterType.unknownPlaceholder
    }

    private func createContextMenuItems(for item: LibrarySidebarItem) -> [ContextMenuItem] {
        // Don't show context menu for "All" items
        guard let filterItem = item.filterItem else { return [] }
        return libraryManager.contextMenuItems(filterType: filterItem.filterType, filterValue: filterItem.name, albumId: filterItem.albumId)
    }
}

#Preview {
    @Previewable @State var selectedFilterType: LibraryFilterType = .artists
    @Previewable @State var selectedFilterItem: LibraryFilterItem?
    @Previewable @State var pendingFilter: LibraryFilterRequest?
    @Previewable @State var filteredItems: [LibraryFilterItem] = []
    @Previewable @State var selectedSidebarItem: LibrarySidebarItem?

    LibrarySidebarView(
        selectedFilterType: $selectedFilterType,
        selectedFilterItem: $selectedFilterItem,
        pendingFilter: $pendingFilter,
        filteredItems: $filteredItems,
        selectedSidebarItem: $selectedSidebarItem
    )
    .environmentObject(LibraryManager())
    .frame(width: 250, height: 500)
}
