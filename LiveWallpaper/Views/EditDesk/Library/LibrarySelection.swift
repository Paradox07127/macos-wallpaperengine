import AppKit
import LiveWallpaperCore

struct LibrarySelection: Equatable {
    enum ClickResult: Equatable {
        case selectionChanged, open, quickApply
    }

    private(set) var ids: Set<LibraryItem.ID> = []
    private(set) var anchor: LibraryItem.ID?
    private(set) var isPicking = false

    var isEmpty: Bool {
        ids.isEmpty
    }

    func contains(_ id: LibraryItem.ID) -> Bool {
        ids.contains(id)
    }

    mutating func click(
        _ id: LibraryItem.ID, modifiers: NSEvent.ModifierFlags, in visible: [LibraryItem.ID]
    ) -> ClickResult {
        if modifiers.contains(.shift) {
            extend(to: id, in: visible)
            return .selectionChanged
        }
        if modifiers.contains(.command) || isPicking {
            toggle(id)
            return .selectionChanged
        }
        return modifiers.contains(.option) ? .quickApply : .open
    }

    mutating func toggle(_ id: LibraryItem.ID) {
        if ids.remove(id) == nil {
            ids.insert(id)
        }
        anchor = id
    }

    mutating func extend(to id: LibraryItem.ID, in visible: [LibraryItem.ID]) {
        guard let anchor, let from = visible.firstIndex(of: anchor), let to = visible.firstIndex(of: id) else {
            ids.insert(id)
            anchor = id
            return
        }
        ids.formUnion(visible[min(from, to) ... max(from, to)])
    }

    mutating func selectAll(_ visible: [LibraryItem.ID]) {
        ids = Set(visible)
    }

    mutating func setPicking(_ picking: Bool) {
        if picking {
            isPicking = true
        } else {
            self = LibrarySelection()
        }
    }

    mutating func escape() -> Bool {
        if !ids.isEmpty {
            ids = []
            anchor = nil
            return true
        }
        guard isPicking else { return false }
        isPicking = false
        return true
    }

    mutating func retain(_ visible: [LibraryItem.ID]) {
        ids.formIntersection(visible)
        if let anchor, !visible.contains(anchor) {
            self.anchor = nil
        }
    }

    mutating func reset() {
        self = LibrarySelection()
    }
}

struct LibraryDeletionPlan: Equatable {
    private(set) var removals: [LibraryItem] = []
    private(set) var deletions: [LibraryItem] = []
    private(set) var workshopRemovals: [LibraryItem] = []
    private(set) var variantRemovals: [LibraryItem] = []
    private(set) var freedBytes: Int64?
    private(set) var freedBytesIsLowerBound = false

    init(_ items: [LibraryItem], deletesFiles: (LibraryItem) -> Bool) {
        let projectIDs = Set(items.compactMap { item -> LibraryItem.ID? in
            if case .bookmark = item.source { return nil }
            return item.id
        })
        for item in items {
            switch item.source {
            case .bookmark:
                if let parentID = item.parentID, projectIDs.contains(parentID) {
                    variantRemovals.append(item)
                } else {
                    removals.append(item)
                }
            case .aerial:
                continue
            #if !LITE_BUILD
            case .workshop:
                if deletesFiles(item) {
                    deletions.append(item)
                } else {
                    workshopRemovals.append(item)
                }
            #endif
            }
        }
        #if !LITE_BUILD
        let sizes = deletions.map { item -> Int64? in
            guard case let .workshop(entry) = item.source else { return nil }
            return entry.sizeBytes.flatMap { $0 >= 0 ? $0 : nil }
        }
        let known = sizes.compactMap(\.self)
        freedBytes = known.isEmpty ? nil : known.reduce(0, +)
        freedBytesIsLowerBound = !known.isEmpty && known.count < sizes.count
        #endif
    }

    var count: Int {
        removals.count + variantRemovals.count + deletions.count + workshopRemovals.count
    }

    var isEmpty: Bool {
        count == 0
    }
}
