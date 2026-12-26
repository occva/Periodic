import Foundation
import SwiftData

extension SubscriptionRecord {
    var recurringCoverage: SubscriptionCoverage? {
        guard billingKindRaw == BillingKind.recurring.rawValue else { return nil }
        return SubscriptionCoverage(
            start: periodStartDay.map(LocalDate.init(dayNumber:)),
            end: expiryDay.map(LocalDate.init(dayNumber:))
        )
    }

    func setCoverage(_ coverage: SubscriptionCoverage) {
        periodStartDay = coverage.start.dayNumber
        expiryDay = coverage.end.dayNumber
    }
}

extension SubscriptionStore {
    /// A period can fill a gap between the subscription and an already recorded future period.
    func extendedCoverage(
        for record: SubscriptionRecord,
        adding period: SubscriptionPeriodCreateInput
    ) throws -> SubscriptionCoverage? {
        guard let current = record.recurringCoverage,
              period.billingKind == .recurring,
              let added = SubscriptionCoverage(start: period.start, end: period.end),
              let joined = current.extending(with: added) else { return nil }
        let records = try recurringPeriods(subscriptionID: record.id)
        return joined.includingConnectedPeriods(records.lazy.compactMap(\.coverage))
    }

    /// Older renewals replaced the start with the last cycle's start. Only reconcile a
    /// subscription whose stored dates still exactly identify a recorded period.
    func backfillSubscriptionCoverage() throws -> Int {
        let recurring = BillingKind.recurring.rawValue
        let subscriptions = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>(
            predicate: #Predicate { $0.billingKindRaw == recurring }
        ))
        guard !subscriptions.isEmpty else { return 0 }
        let bySubscription = Dictionary(grouping: try recurringPeriods(), by: \.subscriptionID)
        var changed = 0
        do {
            for record in subscriptions {
                guard let current = record.recurringCoverage,
                      let records = bySubscription[record.id], records.count > 1,
                      records.contains(where: { $0.coverage == current }) else { continue }
                let coverage = current.includingConnectedPeriods(records.lazy.compactMap(\.coverage))
                guard coverage != current else { continue }
                record.setCoverage(coverage)
                record.markHistoryChanged()
                changed += 1
            }
            if changed > 0 {
                try DatasetRevisionPersistence.increment(in: modelContext)
                try modelContext.save()
            }
            return changed
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func recurringPeriods(subscriptionID: UUID? = nil) throws -> [SubscriptionPeriodRecord] {
        let recurring = BillingKind.recurring.rawValue
        var descriptor = FetchDescriptor<SubscriptionPeriodRecord>(
            predicate: #Predicate { $0.billingKindRaw == recurring },
            sortBy: [SortDescriptor(\.startDay)]
        )
        if let subscriptionID {
            descriptor.predicate = #Predicate { $0.subscriptionID == subscriptionID && $0.billingKindRaw == recurring }
        }
        descriptor.propertiesToFetch = [\.subscriptionID, \.startDay, \.endDay, \.sourceRaw]
        return try modelContext.fetch(descriptor)
    }
}

private extension SubscriptionPeriodRecord {
    var coverage: SubscriptionCoverage? {
        guard SubscriptionPeriodSource(rawValue: sourceRaw) != nil else { return nil }
        return SubscriptionCoverage(
            start: LocalDate(dayNumber: startDay),
            end: endDay.map(LocalDate.init(dayNumber:))
        )
    }
}
