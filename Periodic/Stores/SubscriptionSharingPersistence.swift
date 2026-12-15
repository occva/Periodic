import Foundation
import SwiftData

/// Used synchronously inside the owning Store actor's transaction and ModelContext.
struct SubscriptionSharingPersistence {
    enum Scope {
        case currentSubscriptions
        case currentSubscription(UUID)
        case all
    }

    struct CurrentPlanLoadResult {
        let plansByOwnerKey: [String: SubscriptionSharingPlan]
        let invalidSubscriptionIDs: Set<UUID>
    }

    struct PeriodPlanLoadResult {
        let plans: [UUID: (subscriptionID: UUID, plan: SubscriptionSharingPlan)]
        let invalidPeriodIDs: Set<UUID>

        func plan(for period: SubscriptionPeriodRecord) throws -> SubscriptionSharingPlan? {
            guard !invalidPeriodIDs.contains(period.id) else { throw SubscriptionSharingError.invalidStoredPlan }
            guard let snapshot = plans[period.id] else { return nil }
            guard snapshot.subscriptionID == period.subscriptionID else { throw SubscriptionSharingError.invalidStoredPlan }
            return snapshot.plan
        }
    }

    let context: ModelContext

    func plansByOwnerKey(in scope: Scope = .all) throws -> [String: SubscriptionSharingPlan] {
        let records = try records(in: scope)
        var plansByOwnerKey: [String: SubscriptionSharingPlan] = [:]
        for record in records {
            guard plansByOwnerKey[record.ownerKey] == nil else {
                throw SubscriptionSharingError.invalidStoredPlan
            }
            plansByOwnerKey[record.ownerKey] = try decode(record)
        }
        return plansByOwnerKey
    }

    func loadCurrentPlans(for subscriptionID: UUID? = nil) throws -> CurrentPlanLoadResult {
        let records = try records(in: subscriptionID.map(Scope.currentSubscription) ?? .currentSubscriptions)
        var plansByOwnerKey: [String: SubscriptionSharingPlan] = [:]
        var invalidSubscriptionIDs: Set<UUID> = []

        for record in records {
            do {
                guard plansByOwnerKey[record.ownerKey] == nil else { throw SubscriptionSharingError.invalidStoredPlan }
                plansByOwnerKey[record.ownerKey] = try decode(record)
            } catch {
                invalidSubscriptionIDs.formUnion(affectedSubscriptionIDs(for: record))
            }
        }

        return CurrentPlanLoadResult(
            plansByOwnerKey: plansByOwnerKey,
            invalidSubscriptionIDs: invalidSubscriptionIDs
        )
    }

    func loadPeriodPlans(for periods: [SubscriptionPeriodRecord], scoped: Bool) throws -> PeriodPlanLoadResult {
        guard !periods.isEmpty else { return PeriodPlanLoadResult(plans: [:], invalidPeriodIDs: []) }
        var descriptor = FetchDescriptor<SubscriptionSharingRecord>()
        if scoped {
            // Fetch by period identity even if a damaged snapshot names another subscription.
            let keys = periods.map { SubscriptionSharingRecord.key(subscriptionID: $0.subscriptionID, periodID: $0.id) }
            let ids = periods.map(\.id)
            descriptor.predicate = #Predicate { record in
                keys.contains(record.ownerKey) || record.periodID.flatMap { ids.contains($0) } == true
                    || (record.periodID == nil && record.ownerKey.starts(with: "period:"))
            }
        }
        var plans: [UUID: (subscriptionID: UUID, plan: SubscriptionSharingPlan)] = [:]
        var invalidPeriodIDs: Set<UUID> = []
        for record in try context.fetch(descriptor) where record.periodID != nil || record.ownerKey.hasPrefix("period:") {
            do {
                guard let periodID = record.periodID, plans[periodID] == nil else {
                    throw SubscriptionSharingError.invalidStoredPlan
                }
                plans[periodID] = (record.subscriptionID, try decode(record))
            } catch {
                if let periodID = record.periodID { invalidPeriodIDs.insert(periodID) }
                if record.ownerKey.hasPrefix("period:"),
                   let periodID = UUID(uuidString: String(record.ownerKey.dropFirst("period:".count))) {
                    invalidPeriodIDs.insert(periodID)
                }
            }
        }

        return PeriodPlanLoadResult(plans: plans, invalidPeriodIDs: invalidPeriodIDs)
    }

    private func records(in scope: Scope) throws -> [SubscriptionSharingRecord] {
        let descriptor: FetchDescriptor<SubscriptionSharingRecord>
        switch scope {
        case .currentSubscription(let subscriptionID):
            let key = SubscriptionSharingRecord.key(subscriptionID: subscriptionID)
            descriptor = FetchDescriptor(predicate: #Predicate {
                $0.periodID == nil && ($0.subscriptionID == subscriptionID || $0.ownerKey == key)
            })
        case .currentSubscriptions:
            descriptor = FetchDescriptor(predicate: #Predicate { $0.periodID == nil })
        case .all:
            descriptor = FetchDescriptor()
        }
        return try context.fetch(descriptor)
    }

    func plan(subscriptionID: UUID, periodID: UUID? = nil) throws -> SubscriptionSharingPlan? {
        let key = SubscriptionSharingRecord.key(subscriptionID: subscriptionID, periodID: periodID)
        guard let record = try record(key: key) else { return nil }
        guard record.subscriptionID == subscriptionID else {
            throw SubscriptionSharingError.invalidStoredPlan
        }
        return try decode(record)
    }

    func set(
        _ plan: SubscriptionSharingPlan?,
        subscriptionID: UUID,
        periodID: UUID? = nil,
        myMoney: Money?
    ) throws {
        let key = SubscriptionSharingRecord.key(subscriptionID: subscriptionID, periodID: periodID)
        let existing = try record(key: key)
        guard let plan else {
            if let existing { context.delete(existing) }
            return
        }
        guard let myMoney else { throw SubscriptionSharingError.invalidStoredPlan }
        try plan.validate(myMoney: myMoney)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(plan)
        if let existing {
            existing.subscriptionID = subscriptionID
            existing.periodID = periodID
            existing.planData = data
        } else {
            context.insert(SubscriptionSharingRecord(
                subscriptionID: subscriptionID,
                periodID: periodID,
                planData: data
            ))
        }
    }

    func delete(subscriptionIDs: Set<UUID>) throws {
        try context.fetch(FetchDescriptor<SubscriptionSharingRecord>())
            .filter { subscriptionIDs.contains($0.subscriptionID) }
            .forEach(context.delete)
    }

    private func record(key: String) throws -> SubscriptionSharingRecord? {
        var descriptor = FetchDescriptor<SubscriptionSharingRecord>(
            predicate: #Predicate { $0.ownerKey == key }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func decode(_ record: SubscriptionSharingRecord) throws -> SubscriptionSharingPlan {
        guard record.formatVersion == 1,
              record.ownerKey == SubscriptionSharingRecord.key(subscriptionID: record.subscriptionID, periodID: record.periodID) else {
            throw SubscriptionSharingError.invalidStoredPlan
        }
        return try JSONDecoder().decode(SubscriptionSharingPlan.self, from: record.planData)
    }

    private func affectedSubscriptionIDs(
        for record: SubscriptionSharingRecord
    ) -> Set<UUID> {
        var subscriptionIDs: Set<UUID> = [record.subscriptionID]
        if let ownerSubscriptionID = subscriptionID(fromCurrentOwnerKey: record.ownerKey) {
            subscriptionIDs.insert(ownerSubscriptionID)
        }
        return subscriptionIDs
    }

    private func subscriptionID(fromCurrentOwnerKey ownerKey: String) -> UUID? {
        let prefix = "subscription:"
        guard ownerKey.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(ownerKey.dropFirst(prefix.count)))
    }
}
