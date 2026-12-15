import Foundation
import SwiftData

struct SubscriptionAssociationPersistence {
    struct CurrentLoadResult {
        let plansBySubscriptionID: [UUID: SubscriptionAssociationPlan]
        let accountLabelsBySubscriptionID: [UUID: String]
        let managementURLsBySubscriptionID: [UUID: SubscriptionManagementURL]
        let recordSubscriptionIDs: Set<UUID>
        let invalidSubscriptionIDs: Set<UUID>
    }

    let context: ModelContext

    func loadCurrentPlans(for subscriptionID: UUID? = nil) throws -> CurrentLoadResult {
        var descriptor = FetchDescriptor<SubscriptionAssociationRecord>()
        if let subscriptionID {
            descriptor.predicate = #Predicate { $0.subscriptionID == subscriptionID }
        }
        let records = try context.fetch(descriptor)
        var plans: [UUID: SubscriptionAssociationPlan] = [:]
        var labels: [UUID: String] = [:]
        var urls: [UUID: SubscriptionManagementURL] = [:]
        var recordSubscriptionIDs = Set<UUID>()
        var invalid = Set<UUID>()
        for record in records {
            recordSubscriptionIDs.insert(record.subscriptionID)
            do {
                try validate(record)
                if let label = normalizedLabel(record.accountLabel) {
                    labels[record.subscriptionID] = label
                }
                if let rawURL = record.managementURLString {
                    guard let url = SubscriptionManagementURL(rawValue: rawURL) else {
                        throw SubscriptionAssociationError.invalidManagementURL
                    }
                    urls[record.subscriptionID] = url
                }
                if !record.planData.isEmpty {
                    let plan = try JSONDecoder().decode(
                        SubscriptionAssociationPlan.self,
                        from: record.planData
                    )
                    try plan.validate(parentID: record.subscriptionID)
                    plans[record.subscriptionID] = plan
                }
            } catch {
                invalid.insert(record.subscriptionID)
            }
        }
        return CurrentLoadResult(
            plansBySubscriptionID: plans,
            accountLabelsBySubscriptionID: labels,
            managementURLsBySubscriptionID: urls,
            recordSubscriptionIDs: recordSubscriptionIDs,
            invalidSubscriptionIDs: invalid
        )
    }

    func setCurrent(
        _ plan: SubscriptionAssociationPlan?,
        subscriptionID: UUID,
        accountLabel: String?,
        managementURL: SubscriptionManagementURL?
    ) throws {
        let planData: Data
        if let plan {
            try plan.validate(parentID: subscriptionID)
            planData = try JSONEncoder().encode(plan)
        } else {
            planData = Data()
        }
        let label = normalizedLabel(accountLabel)
        let shouldPersist = plan != nil || label != nil || managementURL != nil
        let key = SubscriptionAssociationRecord.key(subscriptionID: subscriptionID)
        var descriptor = FetchDescriptor<SubscriptionAssociationRecord>(
            predicate: #Predicate { $0.ownerKey == key }
        )
        descriptor.fetchLimit = 1
        let existing = try context.fetch(descriptor).first
        guard shouldPersist else {
            if let existing { context.delete(existing) }
            return
        }
        if let existing {
            existing.planData = planData
            existing.accountLabel = label
            existing.managementURLString = managementURL?.rawValue
        } else {
            context.insert(SubscriptionAssociationRecord(
                subscriptionID: subscriptionID,
                planData: planData,
                accountLabel: label,
                managementURLString: managementURL?.rawValue
            ))
        }
    }

    func delete(subscriptionIDs: Set<UUID>) throws {
        try context.fetch(FetchDescriptor<SubscriptionAssociationRecord>())
            .filter { subscriptionIDs.contains($0.subscriptionID) }
            .forEach(context.delete)
    }

    private func validate(_ record: SubscriptionAssociationRecord) throws {
        guard record.formatVersion == 1,
              record.ownerKey == SubscriptionAssociationRecord.key(
                subscriptionID: record.subscriptionID
              ) else {
            throw SubscriptionAssociationError.invalidAssociation
        }
    }

    private func normalizedLabel(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }
}

