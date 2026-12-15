import Foundation

/// Only ordered identities and the scope-wide error count survive between requests.
/// A signed cursor remains usable after eviction by rebuilding its index from the same revision.
@MainActor
final class MCPHistoryPageIndex {
    struct Key: Equatable, Sendable {
        let datasetID: UUID
        let revision: Int64
        let credentialID: UUID
        let tool: MCPToolName
        let signature: String
    }

    private struct Entry {
        let key: Key
        let ids: [UUID]
        let invalidCount: Int
        var expiresAt: Date
    }

    private var entries: [Entry] = []
    private let capacity = 4  // One active traversal per concurrent MCP request.

    func page<Record: Identifiable & Sendable, Output: Codable & Sendable>(
        key: Key, offset: Int, pageSize: Int,
        prepare: () async throws -> (records: [Record], invalidCount: Int),
        fetch: ([UUID]) async throws -> [Record],
        transform: (Record) -> Output
    ) async throws -> MCPPage<Output> where Record.ID == UUID {
        let now = Date.now
        entries.removeAll {
            $0.expiresAt <= now || $0.key.datasetID != key.datasetID || $0.key.revision != key.revision
                || $0.key.credentialID != key.credentialID
        }
        let items: [Output]
        let invalidCount: Int
        let next: Int?
        if offset > 0, let index = entries.firstIndex(where: { $0.key == key }) {
            var entry = entries.remove(at: index)
            entry.expiresAt = now.addingTimeInterval(MCPPageCursor.lifetime)
            entries.append(entry)
            let ids = Array(entry.ids.dropFirst(offset).prefix(pageSize))
            let records = try await fetch(ids)
            let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            items = try ids.map { id in
                guard let record = byID[id] else {
                    throw MCPBusinessError(.cursorStale, message: "历史记录已变化，请重新发起查询。")
                }
                return transform(record)
            }
            invalidCount = entry.invalidCount
            next = offset + ids.count < entry.ids.count ? offset + ids.count : nil
        } else {
            let result = try await prepare()
            invalidCount = result.invalidCount
            items = result.records.dropFirst(offset).prefix(pageSize).map(transform)
            next = offset + items.count < result.records.count ? offset + items.count : nil
            if next != nil {
                let ids = await Self.identities(result.records)
                entries.removeAll { $0.key == key }
                if entries.count == capacity { entries.removeFirst() }
                entries.append(Entry(
                    key: key, ids: ids, invalidCount: invalidCount,
                    expiresAt: Date.now.addingTimeInterval(MCPPageCursor.lifetime)
                ))
            }
        }
        let cursor = try next.map { nextOffset in
            try MCPPageCursor(
                datasetID: key.datasetID, datasetRevision: key.revision,
                credentialID: key.credentialID, toolName: key.tool,
                querySignature: key.signature, nextOffset: nextOffset
            ).encoded()
        }
        return MCPPage(items: items, nextCursor: cursor, incomplete: invalidCount > 0, invalidRecordCount: invalidCount)
    }

    @concurrent private static func identities<Record: Identifiable & Sendable>(
        _ records: [Record]
    ) async -> [UUID] where Record.ID == UUID {
        records.map(\.id)
    }
}
