import AppKit
import OMSCore

extension QuickAccessController {
    /// Active cards, including overflow cards, hold their captures. With history off, evicted captures stay held while
    /// they remain restorable from Recently Closed.
    public func heldCaptureIDs(for retention: HistoryRetention) -> Set<UUID> {
        guard retention == .never else { return itemIDs }
        return itemIDs.union(recentlyClosed.compactMap { $0.evicted ? $0.item.id : nil })
    }

    private func rememberSavedCopies(for item: QuickAccessItem) {
        setSavedCopies(SavedCopies(saved: item.savedFile, owned: item.ownedFile), for: item.id)
    }

    private func setSavedCopies(_ copies: SavedCopies, for id: UUID) {
        if copies.saved == nil && copies.owned == nil {
            savedCopiesByID[id] = nil
        } else {
            savedCopiesByID[id] = copies
        }
    }

    func pruneSavedCopiesIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        guard savedCopiesPrunedAt.map({ now - $0 >= Self.savedCopiesPruneInterval }) ?? true else { return }
        savedCopiesPrunedAt = now
        if let history {
            savedCopiesByID = savedCopiesByID.filter { history.item(id: $0.key) != nil }
        } else {
            var trackedIDs = Set(items.map(\.id))
            trackedIDs.formUnion(recentlyClosed.map { $0.item.id })
            trackedIDs.formUnion(trashing.map(\.id))
            savedCopiesByID = savedCopiesByID.filter { trackedIDs.contains($0.key) }
        }
    }

    /// Whether two copies are one file: the same address, or the same file now however its folders are written, and in
    /// either letter case on a disk that ignores case.
    private static func sameFileURL(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs == rhs || AtomicFileCopy.isSameFile(lhs, rhs)
    }

    private func visibleOrRecentlyClosedItem(_ id: UUID) -> QuickAccessItem? {
        item(id) ?? recentlyClosed.first { $0.item.id == id }?.item
    }

    public var canRestoreRecentlyClosed: Bool {
        !trashing.isEmpty || recentlyClosed.reversed().contains { canRestore($0.item) } || newestHidden != nil
    }

    /// The newest capture in Capture History that neither has a card nor had one lately.
    private var newestHidden: HistoryItem? {
        let known = itemIDs.union(recentlyClosed.map(\.item.id)).union(actions.undo?.pendingIDs ?? [])
        return history?.items().first { !known.contains($0.id) }
    }

    /// Alias matching settings/menu queries for whether a live recently-closed card can be restored.
    public var hasRecentlyClosed: Bool { canRestoreRecentlyClosed }

    private func canRestore(_ item: QuickAccessItem) -> Bool {
        if let history {
            return history.item(forFileAt: item.fileURL)?.id == item.id
        }
        return FileManager.default.fileExists(atPath: item.fileURL.path(percentEncoded: false))
    }

    /// History may have finished loading before the file was replaced. Check its record before showing
    /// anything, and register a new card before decoding so a subsequent edit supersedes that decoding.
    public func restore(_ entry: HistoryItem, on displayID: CGDirectDisplayID) {
        restore(entry, on: displayID, revealing: false)
    }

    private func restore(_ entry: HistoryItem, on displayID: CGDirectDisplayID, revealing: Bool) {
        guard let history else { return }
        let url = history.fileURL(for: entry)
        guard let current = history.item(forFileAt: url), current.id == entry.id else { return }
        pruneSavedCopiesIfNeeded()
        if let card = visibleOrRecentlyClosedItem(entry.id) {
            place(card, revealing: revealing)
        } else {
            place(QuickAccessItem(current, fileURL: url, thumbnail: Self.hiddenThumbnail, displayID: displayID), revealing: revealing)
            pictureChanged(current, savedCopyIsStale: false) {
                await HistoryStore.cardThumbnail(of: url, maxPixels: QuickAccessItem.thumbnailPixels)
            }
        }
    }

    func restoreSavedCopies(for item: QuickAccessItem) -> QuickAccessItem {
        pruneSavedCopiesIfNeeded()
        var item = item
        if let copies = savedCopiesByID[item.id] {
            let cachedSavedIsExternal = copies.saved.map { saved in
                copies.owned.map { !Self.sameFileURL(saved.url, $0.url) } ?? true
            } ?? false
            if cachedSavedIsExternal || item.savedFile == nil { item.savedFile = copies.saved }
            item.ownedFile = item.ownedFile ?? copies.owned
            if cachedSavedIsExternal, let saved = copies.saved, let own = item.ownedFile,
               Self.sameFileURL(saved.url, own.url) {
                item.ownedFile = nil
            }
        }
        rememberSavedCopies(for: item)
        return item
    }

    /// Shows a capture's new picture (marked up, or put back as taken) on its card, where it is. When `keepsSaved` is
    /// false, its old export no longer counts as saved and the card offers Save again; ownership of that export remains.
    private func update(_ item: QuickAccessItem, keepsSaved: Bool = true) {
        var item = item
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            updateRecentlyClosed(item, keepsSaved: keepsSaved)
            return
        }
        if keepsSaved {
            item.savedFile = item.savedFile ?? items[index].savedFile
            item.ownedFile = item.ownedFile ?? items[index].ownedFile
        } else {
            item.savedURL = nil
            item.ownedFile = item.ownedFile ?? items[index].ownedFile
        }
        rememberSavedCopies(for: item)
        replaceVisibleCard(item, at: index)
    }

    private func updateRecentlyClosed(_ item: QuickAccessItem, keepsSaved: Bool) {
        guard let index = recentlyClosed.firstIndex(where: { $0.item.id == item.id }) else { return }
        var item = item
        item.savedFile = keepsSaved ? item.savedFile ?? recentlyClosed[index].item.savedFile : nil
        item.ownedFile = item.ownedFile ?? recentlyClosed[index].item.ownedFile
        recentlyClosed[index].item = item
        rememberSavedCopies(for: item)
    }

    /// The old pixels must not be restored while the edited thumbnail is decoding, even if decoding fails.
    @discardableResult
    public func pictureChanged(_ entry: HistoryItem, savedCopyIsStale: Bool, thumbnail: @escaping () async -> CGImage?) -> Task<Void, Never>? {
        pruneSavedCopiesIfNeeded()
        // A capture without a card forgets its saved copy too, so a card restored later offers Save again.
        if savedCopyIsStale {
            invalidateActions(for: entry.id)
            if var copies = savedCopiesByID[entry.id] {
                copies.saved = nil
                setSavedCopies(copies, for: entry.id)
            }
        }
        guard let card = visibleOrRecentlyClosedItem(entry.id) else { return nil }
        update(QuickAccessItem(entry, fileURL: card.fileURL, thumbnail: Self.hiddenThumbnail, displayID: card.displayID), keepsSaved: !savedCopyIsStale)
        thumbnailUpdates[entry.id]?.cancel()
        let task = Task { [weak self] in
            let image = await thumbnail()
            guard !Task.isCancelled, let self else { return }
            thumbnailUpdates[entry.id] = nil
            guard let image, let current = visibleOrRecentlyClosedItem(entry.id) else { return }
            update(QuickAccessItem(entry, fileURL: current.fileURL, thumbnail: image, displayID: current.displayID))
        }
        thumbnailUpdates[entry.id] = task
        return task
    }

    /// Marks a capture saved on its card: a copy of it is at `url`, so the card is not saved again when it closes by itself.
    /// `byCard`: the card saved it itself, and its Move to Trash takes it with the capture. A copy saved elsewhere (from the
    /// editor or Capture History) is not the card's to take: its Trash leaves it, and takes only a copy of its own, if any.
    /// An outdated copy cannot mark the capture saved or clear a failure. The card still owns an export it made itself.
    public func markSaved(_ id: UUID, at url: URL, byCard: Bool = false, isCurrent: Bool = true) {
        markSaved(id, file: QuickAccessItem.SavedFile(url), byCard: byCard, isCurrent: isCurrent)
    }

    /// Keep the identity observed when the write returned, including across receipt presentation.
    func markSaved(_ id: UUID, file: QuickAccessItem.SavedFile, byCard: Bool, isCurrent: Bool) {
        let url = file.url
        pruneSavedCopiesIfNeeded()
        let entry = history?.item(id: id)
        if history != nil, entry == nil {
            savedCopiesByID[id] = nil
            return
        }
        let currentItem = visibleOrRecentlyClosedItem(id)
        // An editor or pin can report a save without going through the card's Save action.
        // The working file itself cannot be the independent copy that releases recovery.
        if let primary = currentItem?.fileURL ?? entry.flatMap({ history?.fileURL(for: $0) }),
           Self.sameFileURL(url, primary) { return }
        var copies = SavedCopies(
            saved: currentItem?.savedFile ?? savedCopiesByID[id]?.saved,
            owned: currentItem?.ownedFile ?? savedCopiesByID[id]?.owned
        )
        let replacesOwned = copies.owned.map { Self.sameFileURL(url, $0.url) } ?? false
        if !isCurrent {
            let replacesSaved = copies.saved.map { Self.sameFileURL(url, $0.url) } ?? false
            if byCard {
                guard currentItem != nil || history != nil else { return }
                // A newer, still-valid export wins over a late result for an earlier picture.
                if replacesSaved, copies.saved?.validatedURL != nil { return }
                if copies.saved == nil || copies.owned == nil || replacesOwned {
                    copies.owned = file
                }
            } else {
                guard replacesSaved || replacesOwned else { return }
                if replacesOwned { copies.owned = nil }
            }
            if replacesSaved { copies.saved = nil }
            recordCopies(copies, for: id)
            return
        }
        copies.saved = file
        if byCard { copies.owned = copies.saved }
        else if replacesOwned { copies.owned = nil }
        recordCopies(copies, for: id)
        if copies.saved?.validatedURL != nil {
            clearFailure(for: id)
            resolveSavedCapture(id)
        }
    }

    /// A replaced primary is no longer the picture backed by a previous receipt.
    func invalidateSavedCopy(of item: QuickAccessItem) {
        if item.savedFile != nil { update(item, keepsSaved: false) }
    }

    private func recordCopies(_ copies: SavedCopies, for id: UUID) {
        setSavedCopies(copies, for: id)
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].savedFile = copies.saved
            items[index].ownedFile = copies.owned
            stack?.replace(items[index])
        } else if let index = recentlyClosed.firstIndex(where: { $0.item.id == id }) {
            recentlyClosed[index].item.savedFile = copies.saved
            recentlyClosed[index].item.ownedFile = copies.owned
        }
    }

    /// Brings back the card moved to the Trash last while it waits to go, or else the newest capture without a card
    /// (clearing a saved URL whose file was removed from disk): each call shows one more, further back.
    public func restoreRecentlyClosed() {
        if undoTrash() { return }
        let closed = recentlyClosed.filter { canRestore($0.item) }.map(\.item.createdAt).max()
        if let entry = newestHidden, closed.map({ entry.createdAt > $0 }) ?? true {
            restore(entry, on: Self.pointerDisplayID() ?? 0, revealing: true)
            return
        }
        guard var item = takeRecentlyClosed() else { return }
        if item.savedFile != nil, item.validatedSavedURL == nil {
            item.savedURL = nil
            if var copies = savedCopiesByID[item.id] {
                copies.saved = nil
                setSavedCopies(copies, for: item.id)
            }
        }
        place(item, revealing: true)
    }

    /// The newest capture among the closed cards whose captures still exist.
    func takeRecentlyClosed() -> QuickAccessItem? {
        let gone = recentlyClosed.filter { !canRestore($0.item) }
        let goneIDs = Set(gone.map(\.item.id))
        recentlyClosed.removeAll { goneIDs.contains($0.item.id) }
        for entry in gone where entry.evicted { actions.closed(entry.item) }
        guard let newest = recentlyClosed.indices.reversed().max(by: {
            recentlyClosed[$0].item.createdAt < recentlyClosed[$1].item.createdAt
        }) else { return nil }
        return recentlyClosed.remove(at: newest).item
    }
}
