import Foundation
import Observation

/// The Wallpaper Library entries the user marked, by `LibraryItem.id`, in the order they were marked.
/// A mark never adds or removes a library entry.
@MainActor
@Observable
public final class LibraryBookmarkStore {
    public static let preferencesKey = "loomscreen.library.bookmarks.v1"
    private var archive: DefaultsJSONArchive<[String]>
    /// `bookmark:<UUID>`, `workshop:<Workshop ID>` or `aerial:<file path>`, each once.
    public var ids: [String] { archive.value }
    public var hasStorageError: Bool { archive.hasStorageError }
    /// The stored archive exists but can't be decoded; saving stays refused until `resetUnreadableArchive()`.
    public var isArchiveUnreadable: Bool { archive.isArchiveUnreadable }

    public init(defaults: UserDefaults) {
        archive = DefaultsJSONArchive(defaults: defaults, key: Self.preferencesKey, empty: [], logName: "library bookmarks")
    }

    public func contains(_ id: String) -> Bool {
        ids.contains(id)
    }

    public func toggle(_ id: String) {
        if contains(id) {
            remove(id)
        } else {
            add(id)
        }
    }

    public func add(_ id: String) {
        guard !contains(id) else { return }
        archive.save(ids + [id])
    }

    public func remove(_ id: String) {
        guard contains(id) else { return }
        archive.save(ids.filter { $0 != id })
    }

    public func remove(_ removed: [String]) {
        let removed = Set(removed)
        guard ids.contains(where: removed.contains) else { return }
        archive.save(ids.filter { !removed.contains($0) })
    }

    /// Import: the marks already here keep their places; each imported one not among them is appended once.
    public func merge(_ imported: [String]) {
        var merged = ids
        var seen = Set(ids)
        for id in imported where seen.insert(id).inserted {
            merged.append(id)
        }
        guard merged != ids else { return }
        archive.save(merged)
    }

    public func dismissStorageError() {
        archive.dismissStorageError()
    }

    /// Discards the unreadable archive under this store's key alone.
    public func resetUnreadableArchive() {
        archive.resetUnreadableArchive()
    }

    public func resetAfterSettingsCleared() {
        archive.resetAfterSettingsCleared()
    }
}

struct DefaultsJSONArchive<Value: Codable> {
    private(set) var value: Value
    private(set) var hasStorageError = false
    private(set) var isArchiveUnreadable = false
    private let defaults: UserDefaults
    private let key: String
    private let empty: Value
    private let logName: String

    init(defaults: UserDefaults, key: String, empty: Value, logName: String) {
        self.defaults = defaults
        self.key = key
        self.empty = empty
        self.logName = logName
        value = empty
        guard let stored = defaults.object(forKey: key) else { return }
        do {
            guard let data = stored as? Data else { throw CocoaError(.coderReadCorrupt) }
            value = try JSONDecoder().decode(Value.self, from: data)
        } catch {
            isArchiveUnreadable = true
            hasStorageError = true
            Logger.error("Could not read \(logName)", category: .ui)
        }
    }

    mutating func save(_ updated: Value) {
        do {
            try write(updated)
        } catch {
            hasStorageError = true
            Logger.error("Could not save \(logName)", category: .ui)
        }
    }

    mutating func write(_ updated: Value) throws {
        guard !isArchiveUnreadable else {
            hasStorageError = true
            return
        }
        let data = try JSONEncoder().encode(updated)
        defaults.set(data, forKey: key)
        value = updated
        hasStorageError = false
    }

    mutating func dismissStorageError() {
        hasStorageError = false
    }

    mutating func resetUnreadableArchive() {
        defaults.removeObject(forKey: key)
        resetAfterSettingsCleared()
    }

    mutating func resetAfterSettingsCleared() {
        value = empty
        isArchiveUnreadable = false
        hasStorageError = false
    }
}
