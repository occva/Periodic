import Foundation

/// App-level cache for one immutable subscription snapshot. It coalesces
/// concurrent loads for the same key and can be released under memory pressure.
@MainActor
final class SubscriptionSnapshotCache {
    private struct Loading {
        let key: SubscriptionSnapshotKey
        let task: Task<SubscriptionDataSnapshot, Error>
    }

    private var snapshot: SubscriptionDataSnapshot?
    private var loading: Loading?
    private var generation = 0

    func cached(for key: SubscriptionSnapshotKey) -> SubscriptionDataSnapshot? {
        guard let snapshot, snapshot.key == key else { return nil }
        return snapshot
    }

    func snapshot(
        for key: SubscriptionSnapshotKey,
        forceRefresh: Bool = false,
        load: @escaping @Sendable () async throws -> SubscriptionDataSnapshot
    ) async throws -> SubscriptionDataSnapshot {
        if !forceRefresh, let cached = cached(for: key) {
            return cached
        }
        if let loading, loading.key == key {
            return try await loading.task.value
        }

        generation &+= 1
        let currentGeneration = generation
        loading?.task.cancel()
        let task: Task<SubscriptionDataSnapshot, Error> = Task { try await load() }
        loading = Loading(key: key, task: task)

        do {
            let value = try await task.value
            guard generation == currentGeneration else { return value }
            loading = nil
            snapshot = value
            return value
        } catch {
            if generation == currentGeneration {
                loading = nil
            }
            throw error
        }
    }

    func release() {
        generation &+= 1
        loading?.task.cancel()
        loading = nil
        snapshot = nil
    }
}
