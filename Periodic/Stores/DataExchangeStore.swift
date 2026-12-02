import CryptoKit
import Foundation
import SwiftData

actor DataExchangeStore: ModelActor {
    nonisolated let modelContainer: ModelContainer
    private nonisolated let database: DatabaseSession

    nonisolated var modelExecutor: any ModelExecutor { database.modelExecutor }

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        database.serialExecutor.asUnownedSerialExecutor()
    }

    init(database: DatabaseSession) {
        modelContainer = database.modelContainer
        self.database = database
    }

    private var sharingPersistence: SubscriptionSharingPersistence {
        SubscriptionSharingPersistence(context: modelContext)
    }

    private var associationPersistence: SubscriptionAssociationPersistence {
        SubscriptionAssociationPersistence(context: modelContext)
    }

    func snapshot() throws -> DataPackageSnapshot {
        let sharingPlans = try sharingPersistence.plansByOwnerKey()
        let associationResult = try associationPersistence.loadCurrentPlans()
        let subscriptionRecords = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
        let knownSubscriptionIDs = Set(subscriptionRecords.map(\.id))
        guard associationResult.invalidSubscriptionIDs.isEmpty,
              associationResult.recordSubscriptionIDs.isSubset(of: knownSubscriptionIDs) else {
            throw DataExchangeError.invalidRecord("父子订阅或访问元数据损坏")
        }
        do {
            try SubscriptionAssociationGraph.validate(
                plansByParentID: associationResult.plansBySubscriptionID,
                knownSubscriptionIDs: knownSubscriptionIDs
            )
        } catch {
            throw DataExchangeError.invalidRecord("父子订阅关系图损坏")
        }
        let paymentAttachmentReferences = try paymentAttachmentReferencesByPaymentID()
        let periodRecords = try modelContext.fetch(FetchDescriptor<SubscriptionPeriodRecord>())
        let subscriptions = try subscriptionRecords
            .map { record in
                DataPackageSubscription(
                    recordVersion: 1,
                    id: record.id,
                    name: record.name,
                    symbolName: record.symbolName,
                    iconResourceName: record.iconResourceName,
                    iconAssetID: record.iconURLString,
                    category: try value(ServiceCategory.self, raw: record.categoryRaw, field: "subscription.category"),
                    managementState: try value(ManagementState.self, raw: record.managementStateRaw, field: "subscription.managementState"),
                    billingKind: try value(BillingKind.self, raw: record.billingKindRaw, field: "subscription.billingKind"),
                    periodStart: record.periodStartDay.map(LocalDate.init(dayNumber:)),
                    expiry: record.expiryDay.map(LocalDate.init(dayNumber:)),
                    cycleMonths: record.cycleMonths,
                    amountMinor: record.periodAmountMinor,
                    currency: try currency(record.currencyCode, scale: record.currencyScale),
                    currencyScale: record.currencyScale,
                    note: record.note,
                    reminderEnabled: record.reminderEnabled,
                    reminderAdvanceDays: SubscriptionNotificationSchedule.advanceDays(
                        from: record.reminderAdvanceDaysRaw
                    ),
                    reminderMinuteOfDay: record.reminderMinuteOfDay,
                    automaticallyRenews: record.automaticallyRenews,
                    revision: record.revision,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt,
                    accountLabel: associationResult.accountLabelsBySubscriptionID[record.id],
                    managementURL: associationResult.managementURLsBySubscriptionID[record.id],
                    associations: associationResult.plansBySubscriptionID[record.id],
                    sharing: sharingPlans[SubscriptionSharingRecord.key(subscriptionID: record.id)]
                )
            }
            .sorted { $0.id.uuidString < $1.id.uuidString }

        let periods = try periodRecords
            .map { record in
                DataPackagePeriod(
                    recordVersion: 1,
                    id: record.id,
                    subscriptionID: record.subscriptionID,
                    billingKind: try value(BillingKind.self, raw: record.billingKindRaw, field: "period.billingKind"),
                    cycleMonths: record.cycleMonths,
                    start: LocalDate(dayNumber: record.startDay),
                    end: record.endDay.map(LocalDate.init(dayNumber:)),
                    amountMinor: record.amountMinor,
                    currency: try optionalCurrency(record.currencyCode, scale: record.currencyScale),
                    currencyScale: record.currencyScale,
                    source: try value(SubscriptionPeriodSource.self, raw: record.sourceRaw, field: "period.source"),
                    createdAt: record.createdAt,
                    sharing: sharingPlans[SubscriptionSharingRecord.key(subscriptionID: record.subscriptionID, periodID: record.id)],
                    note: record.note,
                    revision: record.revision,
                    updatedAt: record.updatedAt == .distantPast ? record.createdAt : record.updatedAt
                )
            }
            .sorted {
                ($0.subscriptionID.uuidString, $0.start.dayNumber, $0.id.uuidString)
                    < ($1.subscriptionID.uuidString, $1.start.dayNumber, $1.id.uuidString)
            }

        let payments = try modelContext.fetch(FetchDescriptor<SubscriptionPaymentRecord>())
            .map { record in
                DataPackagePayment(
                    recordVersion: 1,
                    id: record.id,
                    subscriptionID: record.subscriptionID,
                    periodRecordID: record.periodRecordID,
                    kind: try value(
                        SubscriptionPaymentKind.self,
                        raw: record.kindRaw,
                        field: "payment.kind"
                    ),
                    paymentDate: LocalDate(dayNumber: record.paymentDay),
                    amountMinor: record.amountMinor,
                    currency: try currency(record.currencyCode, scale: record.currencyScale),
                    currencyScale: record.currencyScale,
                    periodStart: record.periodStartDay.map(LocalDate.init(dayNumber:)),
                    periodEnd: record.periodEndDay.map(LocalDate.init(dayNumber:)),
                    note: record.note,
                    attachmentAssetIDs: paymentAttachmentReferences[record.id] ?? [],
                    revision: record.revision,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt
                )
            }
            .sorted {
                ($0.subscriptionID.uuidString, $0.paymentDate.dayNumber, $0.id.uuidString)
                    < ($1.subscriptionID.uuidString, $1.paymentDate.dayNumber, $1.id.uuidString)
            }

        let templates = try modelContext.fetch(FetchDescriptor<ServiceTemplateRecord>())
            .map { record in
                DataPackageTemplate(
                    recordVersion: 1,
                    id: record.id,
                    name: record.name,
                    aliases: try JSONDecoder().decode([String].self, from: record.aliasesData),
                    category: try value(ServiceCategory.self, raw: record.categoryRaw, field: "template.category"),
                    customCategoryID: record.customCategoryID,
                    symbolName: record.symbolName,
                    iconResourceName: record.iconResourceName,
                    iconAssetID: record.iconURLString,
                    suggestedBillingKind: try value(BillingKind.self, raw: record.suggestedBillingKindRaw, field: "template.billingKind"),
                    suggestedCycleMonths: record.suggestedCycleMonths,
                    suggestedAmountMinor: record.suggestedAmountMinor,
                    currency: try currency(record.currencyCode, scale: record.currencyScale),
                    currencyScale: record.currencyScale,
                    revision: record.revision,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt
                )
            }
            .sorted { $0.id.uuidString < $1.id.uuidString }

        let categories = try modelContext.fetch(FetchDescriptor<TemplateCategoryRecord>())
            .map {
                DataPackageCategory(
                    recordVersion: 1,
                    id: $0.id,
                    name: $0.name,
                    revision: $0.revision,
                    createdAt: $0.createdAt,
                    updatedAt: $0.updatedAt
                )
            }
            .sorted { $0.id.uuidString < $1.id.uuidString }

        let assignments = try modelContext.fetch(
            FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>()
        )
            .map {
                DataPackageBuiltinCategoryAssignment(
                    recordVersion: 1,
                    templateKey: $0.templateKey,
                    category: try value(ServiceCategory.self, raw: $0.categoryRaw, field: "assignment.category"),
                    customCategoryID: $0.customCategoryID,
                    updatedAt: $0.updatedAt,
                    revision: $0.revision
                )
            }
            .sorted { $0.templateKey < $1.templateKey }

        return DataPackageSnapshot(
            subscriptions: subscriptions,
            periods: periods,
            payments: payments,
            templates: templates,
            categories: categories,
            builtinCategoryAssignments: assignments,
            settings: nil
        )
    }

    func digest() throws -> String {
        let data = try DataPackageCodec.canonicalSnapshotData(snapshot())
        return DataPackageCodec.sha256(data)
    }

    func referencedIconReferences() throws -> Set<String> {
        let subscriptionReferences = try modelContext
            .fetch(FetchDescriptor<SubscriptionRecord>())
            .compactMap(\.iconURLString)
        let templateReferences = try modelContext
            .fetch(FetchDescriptor<ServiceTemplateRecord>())
            .compactMap(\.iconURLString)
        return Set(subscriptionReferences).union(templateReferences)
    }

    func normalizeIconReferences(_ preparedReferences: Set<String>) throws -> Bool {
        guard !preparedReferences.isEmpty else { return false }
        do {
            let subscriptions = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
            let templates = try modelContext.fetch(FetchDescriptor<ServiceTemplateRecord>())
            var didChange = false
            for record in subscriptions {
                guard let reference = record.iconURLString,
                      preparedReferences.contains(reference) else { continue }
                let normalized = StoredIconReference.normalized(reference)
                guard normalized != reference else { continue }
                record.iconURLString = normalized
                didChange = true
            }
            for record in templates {
                guard let reference = record.iconURLString,
                      preparedReferences.contains(reference) else { continue }
                let normalized = StoredIconReference.normalized(reference)
                guard normalized != reference else { continue }
                record.iconURLString = normalized
                didChange = true
            }
            if didChange {
                try DatasetRevisionPersistence.increment(in: modelContext)
                try modelContext.save()
            }
            return didChange
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    func referencedPaymentAttachmentReferences() throws -> Set<String> {
        let current = try modelContext.fetch(
            FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>()
        ).map(\.reference)
        let legacy = try modelContext.fetch(
            FetchDescriptor<SubscriptionPaymentAttachmentRecord>()
        ).map(\.reference)
        return Set(current).union(legacy)
    }

    func preview(imported: DataPackageSnapshot) throws -> DataImportPreview {
        let local = try snapshot()
        return DataImportPreview(
            subscriptions: changes(local.subscriptions, imported.subscriptions),
            periods: changes(local.periods, imported.periods),
            payments: changes(local.payments, imported.payments),
            templates: changes(local.templates, imported.templates),
            categories: changes(local.categories, imported.categories),
            assignments: changes(local.builtinCategoryAssignments, imported.builtinCategoryAssignments),
            assetCount: 0
        )
    }

    func execute(
        imported: DataPackageSnapshot,
        expectedDigest: String,
        conflictResolution: DataImportConflictResolution,
        categoryNameOverrides: [UUID: String] = [:]
    ) throws -> DataImportReceipt {
        for value in imported.subscriptions {
            try value.sharing?.validate(myMoney: Money(minorUnits: value.amountMinor, currency: value.currency))
        }
        try SubscriptionAssociationGraph.validate(
            plansByParentID: Dictionary(uniqueKeysWithValues: imported.subscriptions.compactMap { subscription in
                subscription.associations.map { (subscription.id, $0) }
            }),
            knownSubscriptionIDs: Set(imported.subscriptions.map(\.id))
        )
        for value in imported.periods {
            let money = try periodMoney(value)
            if let sharing = value.sharing {
                guard let money else { throw DataExchangeError.invalidRecord("拼车周期缺少金额") }
                try sharing.validate(myMoney: money)
            }
        }
        guard try digest() == expectedDigest else { throw DataExchangeError.stalePlan }
        do {
            let local = try snapshot()
            let resolvedCategories = try DataImportCategoryNames(
                local: local.categories, imported: imported.categories,
                conflictResolution: conflictResolution, overrides: categoryNameOverrides
            ).validatedCategories()
            let localCategoriesByID = Dictionary(uniqueKeysWithValues: local.categories.map { ($0.id, $0) })
            let localSubscriptionsByID = Dictionary(uniqueKeysWithValues: local.subscriptions.map { ($0.id, $0) })
            var mergedSubscriptionsByID = localSubscriptionsByID
            for incoming in imported.subscriptions {
                if mergedSubscriptionsByID[incoming.id] == nil
                    || conflictResolution == .useImported {
                    mergedSubscriptionsByID[incoming.id] = incoming
                }
            }
            try SubscriptionAssociationGraph.validate(
                plansByParentID: Dictionary(uniqueKeysWithValues: mergedSubscriptionsByID.values.compactMap { subscription in
                    subscription.associations.map { (subscription.id, $0) }
                }),
                knownSubscriptionIDs: Set(mergedSubscriptionsByID.keys)
            )
            let localPeriodsByID = Dictionary(uniqueKeysWithValues: local.periods.map { ($0.id, $0) })
            let localPaymentsByID = Dictionary(uniqueKeysWithValues: local.payments.map { ($0.id, $0) })
            let localTemplatesByID = Dictionary(uniqueKeysWithValues: local.templates.map { ($0.id, $0) })
            let localAssignmentsByKey = Dictionary(
                uniqueKeysWithValues: local.builtinCategoryAssignments.map { ($0.templateKey, $0) }
            )
            var added = 0
            var updated = 0
            var skipped = 0
            var updatedSubscriptionIDs = Set<UUID>()
            var changedHistorySubscriptionIDs = Set<UUID>()

            let categories = try modelContext.fetch(FetchDescriptor<TemplateCategoryRecord>())
            let categoriesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
            let importedCategoryIDs = Set(imported.categories.map(\.id))
            for incoming in resolvedCategories {
                if let record = categoriesByID[incoming.id] {
                    if localCategoriesByID[incoming.id] == incoming {
                        if importedCategoryIDs.contains(incoming.id) { skipped += 1 }
                    } else {
                        apply(incoming, to: record)
                        updated += 1
                    }
                } else {
                    modelContext.insert(makeCategory(incoming))
                    added += 1
                }
            }

            let subscriptions = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
            let subscriptionsByID = Dictionary(uniqueKeysWithValues: subscriptions.map { ($0.id, $0) })
            for incoming in imported.subscriptions {
                if let record = subscriptionsByID[incoming.id] {
                    if localSubscriptionsByID[incoming.id] == incoming {
                        skipped += 1
                    } else if conflictResolution == .useImported {
                        try apply(incoming, to: record)
                        updatedSubscriptionIDs.insert(record.id)
                        updated += 1
                    } else {
                        skipped += 1
                    }
                } else {
                    modelContext.insert(try makeSubscription(incoming))
                    added += 1
                }
            }

            let validSubscriptionIDs = Set(local.subscriptions.map(\.id))
                .union(imported.subscriptions.map(\.id))
            let periods = try modelContext.fetch(FetchDescriptor<SubscriptionPeriodRecord>())
            let periodsByID = Dictionary(uniqueKeysWithValues: periods.map { ($0.id, $0) })
            for incoming in imported.periods {
                guard validSubscriptionIDs.contains(incoming.subscriptionID) else {
                    throw DataExchangeError.invalidRecord("周期缺少对应订阅")
                }
                if let record = periodsByID[incoming.id] {
                    if localPeriodsByID[incoming.id] == incoming {
                        skipped += 1
                    } else if conflictResolution == .useImported {
                        changedHistorySubscriptionIDs.insert(record.subscriptionID)
                        try apply(incoming, to: record)
                        changedHistorySubscriptionIDs.insert(incoming.subscriptionID)
                        updated += 1
                    } else {
                        skipped += 1
                    }
                } else {
                    modelContext.insert(try makePeriod(incoming))
                    changedHistorySubscriptionIDs.insert(incoming.subscriptionID)
                    added += 1
                }
            }

            let payments = try modelContext.fetch(FetchDescriptor<SubscriptionPaymentRecord>())
            let paymentsByID = Dictionary(uniqueKeysWithValues: payments.map { ($0.id, $0) })
            let paymentAttachments = try modelContext.fetch(
                FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>()
            )
            let paymentAttachmentsByPaymentID = Dictionary(
                grouping: paymentAttachments,
                by: \.paymentID
            )
            let importedPeriodsByID = Dictionary(
                uniqueKeysWithValues: imported.periods.map { ($0.id, $0) }
            )
            for incoming in imported.payments {
                guard validSubscriptionIDs.contains(incoming.subscriptionID) else {
                    throw DataExchangeError.invalidRecord("消费记录缺少对应订阅")
                }
                if let periodID = incoming.periodRecordID {
                    let linkedSubscriptionID = periodsByID[periodID]?.subscriptionID
                        ?? importedPeriodsByID[periodID]?.subscriptionID
                    guard linkedSubscriptionID == incoming.subscriptionID else {
                        throw DataExchangeError.invalidRecord("消费记录缺少对应周期")
                    }
                }
                if let record = paymentsByID[incoming.id] {
                    if localPaymentsByID[incoming.id] == incoming {
                        skipped += 1
                    } else if conflictResolution == .useImported {
                        changedHistorySubscriptionIDs.insert(record.subscriptionID)
                        apply(incoming, to: record)
                        try replacePaymentAttachments(
                            incoming.attachmentAssetIDs,
                            paymentID: incoming.id,
                            existing: paymentAttachmentsByPaymentID[incoming.id] ?? []
                        )
                        changedHistorySubscriptionIDs.insert(incoming.subscriptionID)
                        updated += 1
                    } else {
                        skipped += 1
                    }
                } else {
                    modelContext.insert(makePayment(incoming))
                    try replacePaymentAttachments(
                        incoming.attachmentAssetIDs,
                        paymentID: incoming.id,
                        existing: []
                    )
                    changedHistorySubscriptionIDs.insert(incoming.subscriptionID)
                    added += 1
                }
            }

            let validCategoryIDs = Set(local.categories.map(\.id)).union(imported.categories.map(\.id))
            let templates = try modelContext.fetch(FetchDescriptor<ServiceTemplateRecord>())
            let templatesByID = Dictionary(uniqueKeysWithValues: templates.map { ($0.id, $0) })
            for incoming in imported.templates {
                if let categoryID = incoming.customCategoryID,
                   !validCategoryIDs.contains(categoryID) {
                    throw DataExchangeError.invalidRecord("模板缺少对应自定义分类")
                }
                if let record = templatesByID[incoming.id] {
                    if localTemplatesByID[incoming.id] == incoming {
                        skipped += 1
                    } else if conflictResolution == .useImported {
                        try apply(incoming, to: record)
                        updated += 1
                    } else {
                        skipped += 1
                    }
                } else {
                    modelContext.insert(try makeTemplate(incoming))
                    added += 1
                }
            }

            let assignments = try modelContext.fetch(
                FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>()
            )
            let assignmentsByKey = Dictionary(uniqueKeysWithValues: assignments.map { ($0.templateKey, $0) })
            for incoming in imported.builtinCategoryAssignments {
                if let categoryID = incoming.customCategoryID,
                   !validCategoryIDs.contains(categoryID) {
                    throw DataExchangeError.invalidRecord("内置模板覆盖缺少对应自定义分类")
                }
                if let record = assignmentsByKey[incoming.templateKey] {
                    if localAssignmentsByKey[incoming.templateKey] == incoming {
                        skipped += 1
                    } else if conflictResolution == .useImported {
                        apply(incoming, to: record)
                        updated += 1
                    } else {
                        skipped += 1
                    }
                } else {
                    modelContext.insert(try makeAssignment(incoming))
                    added += 1
                }
            }

            for subscription in subscriptions where
                changedHistorySubscriptionIDs.contains(subscription.id)
                    && !updatedSubscriptionIDs.contains(subscription.id) {
                subscription.markHistoryChanged()
            }
            if added > 0 || updated > 0 {
                try DatasetRevisionPersistence.increment(in: modelContext)
            }
            try modelContext.save()
            return DataImportReceipt(added: added, updated: updated, skipped: skipped)
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func changes<T: Identifiable & Equatable>(
        _ local: [T],
        _ imported: [T]
    ) -> DataImportPreview.EntityChanges where T.ID: Hashable {
        let localByID = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
        var additions = 0
        var conflicts = 0
        var unchanged = 0
        for record in imported {
            guard let existing = localByID[record.id] else {
                additions += 1
                continue
            }
            if existing == record { unchanged += 1 } else { conflicts += 1 }
        }
        return .init(additions: additions, conflicts: conflicts, unchanged: unchanged)
    }

    private func makeSubscription(_ value: DataPackageSubscription) throws -> SubscriptionRecord {
        let record = SubscriptionRecord(input: subscriptionInput(value), now: value.createdAt)
        try apply(value, to: record)
        record.revision = 1
        record.createdAt = value.createdAt
        record.updatedAt = value.updatedAt
        return record
    }

    private func apply(_ value: DataPackageSubscription, to record: SubscriptionRecord) throws {
        try sharingPersistence.set(
            value.sharing,
            subscriptionID: value.id,
            myMoney: Money(minorUnits: value.amountMinor, currency: value.currency)
        )
        try associationPersistence.setCurrent(
            value.associations,
            subscriptionID: value.id,
            accountLabel: value.accountLabel,
            managementURL: value.managementURL
        )
        record.name = value.name
        record.symbolName = value.symbolName
        record.iconResourceName = value.iconResourceName
        record.iconURLString = value.iconAssetID.map(StoredIconReference.normalized)
        record.categoryRaw = value.category.rawValue
        record.managementStateRaw = value.managementState.rawValue
        record.billingKindRaw = value.billingKind.rawValue
        record.periodStartDay = value.periodStart?.dayNumber
        record.expiryDay = value.expiry?.dayNumber
        record.cycleMonths = value.cycleMonths
        record.periodAmountMinor = value.amountMinor
        record.currencyCode = value.currency.rawValue
        record.currencyScale = value.currencyScale
        record.note = value.note
        record.reminderEnabled = value.reminderEnabled
        record.reminderAdvanceDaysRaw = SubscriptionNotificationSchedule.storedAdvanceDays(
            value.reminderAdvanceDays
                ?? SubscriptionNotificationSchedule.defaultAdvanceDays
        )
        record.reminderMinuteOfDay = SubscriptionNotificationSchedule.normalizedMinuteOfDay(
            value.reminderMinuteOfDay
                ?? SubscriptionNotificationSchedule.defaultMinuteOfDay
        )
        record.automaticallyRenews = value.automaticallyRenews
        record.revision = max(record.revision + 1, 1)
        record.updatedAt = .now
    }

    private func subscriptionInput(_ value: DataPackageSubscription) -> SubscriptionCreateInput {
        SubscriptionCreateInput(
            id: value.id,
            name: value.name,
            symbolName: value.symbolName,
            iconResourceName: value.iconResourceName,
            iconURLString: value.iconAssetID,
            category: value.category,
            managementState: value.managementState,
            billingKind: value.billingKind,
            periodStart: value.periodStart,
            expiry: value.expiry,
            cycleMonths: value.cycleMonths,
            money: Money(minorUnits: value.amountMinor, currency: value.currency),
            sharing: value.sharing,
            note: value.note,
            reminderEnabled: value.reminderEnabled,
            reminderAdvanceDays: value.reminderAdvanceDays
                ?? SubscriptionNotificationSchedule.defaultAdvanceDays,
            reminderMinuteOfDay: value.reminderMinuteOfDay
                ?? SubscriptionNotificationSchedule.defaultMinuteOfDay,
            automaticallyRenews: value.automaticallyRenews
        )
    }

    private func makePeriod(_ value: DataPackagePeriod) throws -> SubscriptionPeriodRecord {
        let money = try periodMoney(value)
        try sharingPersistence.set(
            value.sharing,
            subscriptionID: value.subscriptionID,
            periodID: value.id,
            myMoney: money
        )
        let record = SubscriptionPeriodRecord(
            input: SubscriptionPeriodCreateInput(
                id: value.id,
                subscriptionID: value.subscriptionID,
                billingKind: value.billingKind,
                cycleMonths: value.cycleMonths,
                start: value.start,
                end: value.end,
                money: money,
                note: value.note ?? "",
                source: value.source
            ),
            now: value.createdAt
        )
        record.updatedAt = value.updatedAt ?? value.createdAt
        return record
    }

    private func apply(_ value: DataPackagePeriod, to record: SubscriptionPeriodRecord) throws {
        let money = try periodMoney(value)
        try sharingPersistence.set(
            value.sharing,
            subscriptionID: value.subscriptionID,
            periodID: value.id,
            myMoney: money
        )
        record.subscriptionID = value.subscriptionID
        record.billingKindRaw = value.billingKind.rawValue
        record.cycleMonths = value.cycleMonths
        record.startDay = value.start.dayNumber
        record.endDay = value.end?.dayNumber
        record.amountMinor = money?.minorUnits
        record.currencyCode = money?.currency.rawValue
        record.currencyScale = money?.currency.scale
        record.sourceRaw = value.source.rawValue
        record.note = value.note ?? ""
        record.revision = max(record.revision + 1, 1)
        record.createdAt = value.createdAt
        record.updatedAt = .now
    }

    private func makePayment(_ value: DataPackagePayment) -> SubscriptionPaymentRecord {
        let record = SubscriptionPaymentRecord(
            input: SubscriptionPaymentCreateInput(
                id: value.id,
                subscriptionID: value.subscriptionID,
                periodRecordID: value.periodRecordID,
                kind: value.kind,
                paymentDate: value.paymentDate,
                money: Money(minorUnits: value.amountMinor, currency: value.currency),
                periodStart: value.periodStart,
                periodEnd: value.periodEnd,
                note: value.note,
                attachmentReferences: []
            ),
            now: value.createdAt
        )
        apply(value, to: record)
        record.revision = max(value.revision, 1)
        record.createdAt = value.createdAt
        record.updatedAt = value.updatedAt
        return record
    }

    private func apply(_ value: DataPackagePayment, to record: SubscriptionPaymentRecord) {
        record.subscriptionID = value.subscriptionID
        record.periodRecordID = value.periodRecordID
        record.kindRaw = value.kind.rawValue
        record.paymentDay = value.paymentDate.dayNumber
        record.amountMinor = value.amountMinor
        record.currencyCode = value.currency.rawValue
        record.currencyScale = value.currencyScale
        record.periodStartDay = value.periodStart?.dayNumber
        record.periodEndDay = value.periodEnd?.dayNumber
        record.note = value.note
        record.revision = max(record.revision + 1, 1)
        record.updatedAt = .now
    }

    private func replacePaymentAttachments(
        _ references: [String],
        paymentID: UUID,
        existing: [SubscriptionPaymentAttachmentItemRecord]
    ) throws {
        let references = PaymentAttachmentReference.removingDuplicates(references)
        guard references.allSatisfy(PaymentAttachmentReference.isValid) else {
            throw DataExchangeError.invalidRecord("消费截图引用无效")
        }
        existing.forEach(modelContext.delete)
        let targetPaymentID = paymentID
        let legacyDescriptor = FetchDescriptor<SubscriptionPaymentAttachmentRecord>(
            predicate: #Predicate { $0.paymentID == targetPaymentID }
        )
        try modelContext.fetch(legacyDescriptor).forEach(modelContext.delete)
        for (sortOrder, reference) in references.enumerated() {
            modelContext.insert(
                SubscriptionPaymentAttachmentItemRecord(
                    paymentID: paymentID,
                    reference: reference,
                    sortOrder: sortOrder
                )
            )
        }
    }

    private func paymentAttachmentReferencesByPaymentID() throws -> [UUID: [String]] {
        let current = Dictionary(
            grouping: try modelContext.fetch(
                FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>()
            ),
            by: \.paymentID
        ).mapValues { records in
            records.sorted {
                ($0.sortOrder, $0.id.uuidString) < ($1.sortOrder, $1.id.uuidString)
            }.map(\.reference)
        }
        let legacy = try modelContext.fetch(
            FetchDescriptor<SubscriptionPaymentAttachmentRecord>()
        )
        return legacy.reduce(into: current) { result, record in
            if result[record.paymentID] == nil {
                result[record.paymentID] = [record.reference]
            }
        }
    }

    private func makeTemplate(_ value: DataPackageTemplate) throws -> ServiceTemplateRecord {
        let record = ServiceTemplateRecord(
            input: templateInput(value),
            aliasesData: try JSONEncoder().encode(value.aliases),
            now: value.createdAt
        )
        try apply(value, to: record)
        record.revision = 1
        record.createdAt = value.createdAt
        record.updatedAt = value.updatedAt
        return record
    }

    private func apply(_ value: DataPackageTemplate, to record: ServiceTemplateRecord) throws {
        record.name = value.name
        record.aliasesData = try JSONEncoder().encode(value.aliases)
        record.categoryRaw = value.category.rawValue
        record.customCategoryID = value.customCategoryID
        record.symbolName = value.symbolName
        record.iconResourceName = value.iconResourceName
        record.iconURLString = value.iconAssetID.map(StoredIconReference.normalized)
        record.suggestedBillingKindRaw = value.suggestedBillingKind.rawValue
        record.suggestedCycleMonths = value.suggestedCycleMonths
        record.suggestedAmountMinor = value.suggestedAmountMinor
        record.currencyCode = value.currency.rawValue
        record.currencyScale = value.currencyScale
        record.revision = max(record.revision + 1, 1)
        record.updatedAt = .now
    }

    private func templateInput(_ value: DataPackageTemplate) -> ServiceTemplateInput {
        ServiceTemplateInput(
            id: value.id,
            expectedRevision: nil,
            name: value.name,
            aliases: value.aliases,
            category: value.category,
            customCategoryID: value.customCategoryID,
            symbolName: value.symbolName,
            iconResourceName: value.iconResourceName,
            iconURLString: value.iconAssetID,
            suggestedBillingKind: value.suggestedBillingKind,
            suggestedCycleMonths: value.suggestedCycleMonths,
            suggestedMoney: value.suggestedAmountMinor.map {
                Money(minorUnits: $0, currency: value.currency)
            },
            currency: value.currency
        )
    }

    private func makeCategory(_ value: DataPackageCategory) -> TemplateCategoryRecord {
        let record = TemplateCategoryRecord(
            input: TemplateCategoryInput(id: value.id, expectedRevision: nil, name: value.name),
            now: value.createdAt
        )
        apply(value, to: record)
        record.revision = 1
        record.createdAt = value.createdAt
        record.updatedAt = value.updatedAt
        return record
    }

    private func apply(_ value: DataPackageCategory, to record: TemplateCategoryRecord) {
        record.name = value.name
        record.revision = max(record.revision + 1, 1)
        record.updatedAt = .now
    }

    private func makeAssignment(
        _ value: DataPackageBuiltinCategoryAssignment
    ) throws -> BuiltinTemplateCategoryAssignmentRecord {
        let record = BuiltinTemplateCategoryAssignmentRecord(
            templateKey: value.templateKey,
            assignment: assignment(value),
            now: value.updatedAt
        )
        record.revision = try DatasetRevisionPersistence.current(in: modelContext) + 1
        return record
    }

    private func apply(
        _ value: DataPackageBuiltinCategoryAssignment,
        to record: BuiltinTemplateCategoryAssignmentRecord
    ) {
        record.categoryRaw = value.category.rawValue
        record.customCategoryID = value.customCategoryID
        record.revision = max(record.revision + 1, 1)
        record.updatedAt = .now
    }

    private func assignment(
        _ value: DataPackageBuiltinCategoryAssignment
    ) -> TemplateCategoryAssignment {
        value.customCategoryID.map(TemplateCategoryAssignment.custom)
            ?? .builtin(value.category)
    }

    private func periodMoney(_ value: DataPackagePeriod) throws -> Money? {
        switch (value.amountMinor, value.currency, value.currencyScale) {
        case (nil, nil, nil):
            return nil
        case (.some(let amountMinor), .some(let currency), .some(let scale))
            where currency.scale == scale && amountMinor >= 0:
            return Money(minorUnits: amountMinor, currency: currency)
        default:
            throw DataExchangeError.invalidRecord("周期历史金额元数据无效")
        }
    }

    private func optionalCurrency(_ raw: String?, scale: Int?) throws -> CurrencyCode? {
        switch (raw, scale) {
        case (nil, nil): return nil
        case (.some(let raw), .some(let scale)): return try currency(raw, scale: scale)
        default: throw DataExchangeError.invalidRecord("货币元数据不一致")
        }
    }

    private func currency(_ raw: String, scale: Int) throws -> CurrencyCode {
        guard let value = CurrencyCode(rawValue: raw), value.scale == scale else {
            throw DataExchangeError.invalidRecord("货币元数据不一致")
        }
        return value
    }

    private func value<T: RawRepresentable>(
        _ type: T.Type,
        raw: String,
        field: String
    ) throws -> T where T.RawValue == String {
        guard let value = T(rawValue: raw) else {
            throw DataExchangeError.invalidRecord(String(
                format: AppLocalization.string("%@ 无法识别"),
                field
            ))
        }
        return value
    }
}
