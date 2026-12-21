import Foundation

struct SubscriptionSnapshotKey: Hashable, Sendable {
    let datasetID: UUID
    let dataVersion: Int
    let referenceDate: LocalDate
}

/// Immutable subscription data shared by the menu bar and main-window sessions.
/// The key determines reuse: data-version, dataset, or date changes invalidate it.
struct SubscriptionDataSnapshot: Sendable {
    let key: SubscriptionSnapshotKey
    let storeRevision: Int64
    let subscriptions: [SubscriptionDTO]
    let items: [SubscriptionListItem]
    let analytics: SubscriptionAnalytics
    let invalidRecordCount: Int
    let menuBarSnapshot: MenuBarSubscriptionSnapshot

    static func make(
        key: SubscriptionSnapshotKey,
        storeRevision: Int64,
        subscriptions: [SubscriptionDTO],
        invalidRecordCount: Int
    ) async -> SubscriptionDataSnapshot {
        await Task.detached(priority: .userInitiated) {
            let items = subscriptions.map(SubscriptionListItem.init(dto:))
            let analytics = SubscriptionAnalytics(
                items: items,
                referenceDate: key.referenceDate
            )
            let menuBarSnapshot = MenuBarSnapshotBuilder.makeSnapshot(
                items: items,
                analytics: analytics,
                referenceDate: key.referenceDate
            )
            return SubscriptionDataSnapshot(
                key: key,
                storeRevision: storeRevision,
                subscriptions: subscriptions,
                items: items,
                analytics: analytics,
                invalidRecordCount: invalidRecordCount,
                menuBarSnapshot: menuBarSnapshot
            )
        }.value
    }
}
