import Foundation
import Observation

@MainActor
public protocol SchemePersisting {
    func load() -> [ScreenScheme]
    func save(_ schemes: [ScreenScheme]) -> Bool
}

@MainActor
@Observable
public final class SchemeStore {
    public private(set) var schemes: [ScreenScheme]
    @ObservationIgnored private let persistence: any SchemePersisting

    public init(persistence: any SchemePersisting) {
        self.persistence = persistence
        schemes = persistence.load()
    }

    @discardableResult
    public func add(
        name: String,
        configuration: ScreenConfiguration,
        overlay: MonitorOverlayConfiguration,
        sourceDisplayName: String? = nil
    ) -> ScreenScheme {
        let trimmedSource = sourceDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = ScreenScheme(
            name: trimmedName.isEmpty ? (trimmedSource ?? "") : trimmedName,
            configuration: configuration,
            overlay: overlay,
            sourceDisplayName: trimmedSource
        )
        schemes.append(scheme)
        persist()
        Logger.info("Scheme added: total \(schemes.count)", category: .ui)
        return scheme
    }

    @discardableResult
    public func replace(
        _ id: UUID,
        configuration: ScreenConfiguration,
        overlay: MonitorOverlayConfiguration,
        sourceDisplayName: String? = nil
    ) -> ScreenScheme? {
        guard let index = schemes.firstIndex(where: { $0.id == id }) else { return nil }
        let existing = schemes[index]
        // Rebuild through the memberwise init so `ScreenScheme.init`'s identity strip runs;
        // assigning fields one by one would archive the live display's screenID.
        let replacement = ScreenScheme(
            name: existing.name,
            configuration: configuration,
            overlay: overlay,
            id: existing.id,
            createdAt: existing.createdAt,
            updatedAt: Date(),
            sourceDisplayName: sourceDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? existing.sourceDisplayName,
            // Stays named until the recapture lands: an unnamed PNG is an orphan to the sweep.
            coverFileName: existing.coverFileName
        )
        schemes[index] = replacement
        persist()
        Logger.info("Scheme replaced in place", category: .ui)
        return replacement
    }

    /// Covers are named by id, so a recapture lands under the name the scheme already has;
    /// `updatedAt` moves anyway because tiles key their artwork on it.
    public func setCover(_ fileName: String?, for id: UUID) {
        guard let index = schemes.firstIndex(where: { $0.id == id }),
              fileName != nil || schemes[index].coverFileName != nil else { return }
        schemes[index].coverFileName = fileName
        schemes[index].updatedAt = Date()
        persist()
    }

    public func remove(_ id: UUID) {
        let countBefore = schemes.count
        schemes.removeAll { $0.id == id }
        guard schemes.count != countBefore else { return }
        persist()
        Logger.info("Scheme removed: total \(schemes.count)", category: .ui)
    }

    public func rename(_ id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = schemes.firstIndex(where: { $0.id == id }),
              schemes[index].name != trimmed else { return }
        schemes[index].name = trimmed
        schemes[index].updatedAt = Date()
        persist()
        Logger.info("Scheme renamed", category: .ui)
    }

    public func reload() {
        schemes = persistence.load()
    }

    public func resetAfterSettingsCleared() {
        schemes.removeAll()
    }

    /// A scheme is a third copy of a security-scoped grant: without this the archived
    /// copy keeps the dead one and the scheme silently stops resolving.
    @discardableResult
    public func replaceHTMLBookmark(matching original: Data, with refreshed: Data) -> Int {
        var changed = 0
        for index in schemes.indices {
            guard let updated = schemes[index].configuration.replacingHTMLBookmark(
                matching: original,
                with: refreshed
            ) else { continue }
            schemes[index].configuration = updated
            changed += 1
        }
        if changed > 0 {
            persist()
        }
        return changed
    }

    @discardableResult
    public func replaceWPEOriginBookmark(
        workshopID: String,
        matching original: Data,
        with refreshed: Data
    ) -> Int {
        var changed = 0
        for index in schemes.indices {
            guard let updated = schemes[index].configuration.replacingWPEOriginBookmark(
                workshopID: workshopID,
                matching: original,
                with: refreshed
            ) else { continue }
            schemes[index].configuration = updated
            changed += 1
        }
        if changed > 0 {
            persist()
        }
        return changed
    }

    @discardableResult
    public func repointWPEOrigin(
        where matches: (WPEOrigin) -> Bool,
        to origin: WPEOrigin,
        content replacement: WallpaperContent
    ) -> Int {
        var changed = 0
        for index in schemes.indices {
            guard let updated = schemes[index].configuration.repointingWPEOrigin(
                where: matches,
                to: origin,
                content: replacement
            ) else { continue }
            schemes[index].configuration = updated
            changed += 1
        }
        if changed > 0 {
            persist()
        }
        return changed
    }

    /// Matches a scheme whose active video is the refreshed grant, the same rewrite the screen's own refresh makes.
    @discardableResult
    public func replaceVideoBookmark(matching original: Data, with refreshed: Data) -> Int {
        var changed = 0
        for index in schemes.indices where schemes[index].configuration.activeWallpaper.activeVideoBookmarkData == original {
            schemes[index].configuration = schemes[index].configuration.withUpdatedActiveBookmark(refreshed)
            changed += 1
        }
        if changed > 0 {
            persist()
        }
        return changed
    }

    private func persist() {
        if !persistence.save(schemes) {
            schemes = persistence.load()
        }
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
