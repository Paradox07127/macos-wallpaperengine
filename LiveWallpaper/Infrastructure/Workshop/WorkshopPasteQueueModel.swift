#if !LITE_BUILD
import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class WorkshopPasteQueueModel {

    struct QueueRow: Identifiable, Sendable {
        let id: UUID
        let publishedFileID: UInt64?
        let originalInput: String
        var state: RowState
        var metadata: SteamWorkshopMetadata?
        var error: SteamWorkshopMetadataError?

        /// URL to open in Steam, regardless of fetch outcome — constructed
        /// from the validated id alone.
        var steamURL: URL? {
            publishedFileID.map { WorkshopCommunityURL.item(itemID: $0) }
        }

        var downloadableItemID: UInt64? {
            guard state == .ready || state == .failed,
                  !(metadata.map { WorkshopQueryItem.isApplication(tags: $0.tags) } ?? false) else { return nil }
            return publishedFileID
        }
    }

    enum RowState: Equatable, Sendable {
        case invalidInput
        case fetchingMetadata
        case ready
        case failed
    }

    private(set) var rawInput: String = ""
    private(set) var rows: [QueueRow] = []
    private(set) var lastIngestionSummary: IngestionSummary?

    struct IngestionSummary: Equatable, Sendable {
        let added: Int
        let duplicates: Int
        let invalid: Int
    }

    private let fetchMetadata: @MainActor ([UInt64]) async -> [UInt64: Result<SteamWorkshopMetadata, SteamWorkshopMetadataError>]
    private var inflightFetches: [UUID: Task<Void, Never>] = [:]
    private var metadataRequestTokens: [UUID: UUID] = [:]
    private var batchFetchTasks: [UUID: Task<Void, Never>] = [:]

    /// GetPublishedFileDetails takes arbitrary `itemcount`; 50 per POST keeps
    /// request bodies and responses small without one-request-per-row fan-out.
    private static let metadataFetchBatchSize = 50

    init(metadataService: SteamWorkshopMetadataService = SteamWorkshopMetadataService()) {
        fetchMetadata = { await metadataService.fetch(publishedFileIDs: $0) }
    }

    init(fetchMetadata: @escaping @MainActor ([UInt64]) async -> [UInt64: Result<SteamWorkshopMetadata, SteamWorkshopMetadataError>]) {
        self.fetchMetadata = fetchMetadata
    }

    // No deinit cancellation: fetch tasks capture [weak self] and no-op once released; a nonisolated deinit cannot touch main-actor state.

    // MARK: - Public API

    /// Whether closing would lose typed text or rows the download queue never took; invalid rows have nothing to download.
    func hasUnsavedWork(isHandedOff: (UInt64) -> Bool) -> Bool {
        !rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || rows.contains { row in row.publishedFileID.map { !isHandedOff($0) } ?? false }
    }

    func updateRawInput(_ value: String) {
        rawInput = value
    }

    /// Dedupes against the existing queue; existing rows are not disturbed.
    func ingestFromRawInput() {
        let parsed = WorkshopURLParser.parseAll(rawInput)
        var added = 0
        var duplicates = 0
        var invalid = 0

        let existingIDs = Set(rows.compactMap(\.publishedFileID))
        var pendingFetches: [(rowID: UUID, publishedFileID: UInt64)] = []

        for item in parsed {
            switch item {
            case .ok(let id, let original):
                if existingIDs.contains(id) {
                    duplicates += 1
                    continue
                }
                let row = QueueRow(
                    id: UUID(),
                    publishedFileID: id,
                    originalInput: original,
                    state: .fetchingMetadata,
                    metadata: nil,
                    error: nil
                )
                rows.append(row)
                added += 1
                pendingFetches.append((rowID: row.id, publishedFileID: id))
            case .invalid(let reason, let original):
                let row = QueueRow(
                    id: UUID(),
                    publishedFileID: nil,
                    originalInput: original,
                    state: .invalidInput,
                    metadata: nil,
                    error: .invalidInput(reason)
                )
                rows.append(row)
                invalid += 1
            }
        }
        rawInput = ""
        lastIngestionSummary = IngestionSummary(added: added, duplicates: duplicates, invalid: invalid)
        if !pendingFetches.isEmpty {
            scheduleBatchMetadataFetch(pendingFetches)
        }
    }

    func retry(rowID: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }),
              let id = rows[index].publishedFileID else { return }
        rows[index].state = .fetchingMetadata
        rows[index].error = nil
        scheduleMetadataFetch(rowID: rowID, publishedFileID: id)
    }

    func remove(rowID: UUID) {
        inflightFetches.removeValue(forKey: rowID)?.cancel()
        metadataRequestTokens[rowID] = nil
        rows.removeAll { $0.id == rowID }
    }

    func removeAll() {
        for task in inflightFetches.values { task.cancel() }
        inflightFetches.removeAll()
        for task in batchFetchTasks.values { task.cancel() }
        batchFetchTasks.removeAll()
        metadataRequestTokens.removeAll()
        rows.removeAll()
    }

    func openAllInSteam() {
        for row in rows {
            guard let url = row.steamURL else { continue }
            NSWorkspace.shared.open(url)
        }
    }

    func diagnosticPayload(for rowID: UUID) -> WorkshopDiagnosticPayload? {
        guard let row = rows.first(where: { $0.id == rowID }) else { return nil }
        let regexMatch: String?
        let tail: String
        switch row.error {
        case .invalidInput(let reason):
            regexMatch = "parser:\(reason.rawValue)"
            tail = "Input: \(row.originalInput)"
        case .unauthorized:
            regexMatch = "http:401_403"
            tail = "GetPublishedFileDetails returned 401/403 (unauthorized) for id \(row.publishedFileID.map(String.init) ?? "?")"
        case .http(let status):
            regexMatch = "http:\(status)"
            tail = "GetPublishedFileDetails HTTP \(status) for id \(row.publishedFileID.map(String.init) ?? "?")"
        case .rateLimited(let retry):
            regexMatch = "http:429"
            tail = "GetPublishedFileDetails rate limited; retry-after=\(retry.map(String.init(describing:)) ?? "nil")"
        case .transport(.timeout):
            regexMatch = "network:timeout"
            tail = "GetPublishedFileDetails timed out"
        case .transport(.networkUnreachable):
            regexMatch = "network:unreachable"
            tail = "Network unreachable"
        case .transport(.cancelled):
            regexMatch = "user:cancelled"
            tail = "Fetch cancelled by user"
        case let .transport(error):
            regexMatch = nil
            tail = "\(error)"
        case .responseParseFailure, .schemaMismatch:
            regexMatch = "decode:failure"
            tail = "GetPublishedFileDetails response did not match the expected schema"
        case .itemPrivate:
            regexMatch = "visibility:private"
            tail = "Workshop item is private or friends-only"
        case .itemBanned:
            regexMatch = "visibility:banned"
            tail = "Workshop item is flagged as banned by Steam"
        case .itemNotFound:
            regexMatch = "result:not_found"
            tail = "Workshop item not found (Steam result code 9 or empty payload)"
        case .unknown(let detail):
            regexMatch = nil
            tail = detail
        case .none:
            regexMatch = nil
            tail = "Row state: \(row.state)"
        }
        return WorkshopDiagnosticPayload(phase: .metadata, regexMatch: regexMatch, tail: tail)
    }

    // MARK: - Private

    /// One task per ingestion: chunks of metadataFetchBatchSize ids run sequentially (200-link paste → 4 POSTs, not 200).
    private func scheduleBatchMetadataFetch(_ entries: [(rowID: UUID, publishedFileID: UInt64)]) {
        let ownedEntries = entries.map { entry in
            let token = UUID()
            metadataRequestTokens[entry.rowID] = token
            return (rowID: entry.rowID, publishedFileID: entry.publishedFileID, token: token)
        }
        let batchTaskID = UUID()
        let task = Task { @MainActor [weak self] in
            var start = 0
            while start < ownedEntries.count, !Task.isCancelled {
                guard let self else { return }
                let end = min(start + Self.metadataFetchBatchSize, ownedEntries.count)
                let chunk = Array(ownedEntries[start ..< end])
                start = end
                let results = await fetchMetadata(chunk.map(\.publishedFileID))
                if Task.isCancelled {
                    break
                }
                for entry in chunk {
                    // A completed retry still owns the row after its task leaves inflightFetches.
                    guard metadataRequestTokens[entry.rowID] == entry.token else { continue }
                    applyFetchResult(
                        rowID: entry.rowID,
                        result: results[entry.publishedFileID] ?? .failure(.responseParseFailure)
                    )
                }
            }
            self?.batchFetchTasks.removeValue(forKey: batchTaskID)
        }
        batchFetchTasks[batchTaskID] = task
    }

    private func scheduleMetadataFetch(rowID: UUID, publishedFileID id: UInt64) {
        inflightFetches.removeValue(forKey: rowID)?.cancel()
        let token = UUID()
        metadataRequestTokens[rowID] = token
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let results = await fetchMetadata([id])
            let result = results[id] ?? .failure(.responseParseFailure)
            guard !Task.isCancelled, metadataRequestTokens[rowID] == token else { return }
            applyFetchResult(rowID: rowID, result: result)
            inflightFetches.removeValue(forKey: rowID)
        }
        inflightFetches[rowID] = task
    }

    private func applyFetchResult(
        rowID: UUID,
        result: Result<SteamWorkshopMetadata, SteamWorkshopMetadataError>
    ) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        switch result {
        case .success(let metadata):
            rows[index].metadata = metadata
            rows[index].state = .ready
            rows[index].error = nil
        case .failure(let error):
            rows[index].metadata = nil
            rows[index].state = .failed
            rows[index].error = error
        }
    }
}
#endif
