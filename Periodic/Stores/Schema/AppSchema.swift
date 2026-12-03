import Foundation
import SwiftData

enum AppSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            SubscriptionRecord.self,
            SubscriptionPeriodRecord.self,
            ServiceTemplateRecord.self,
            TemplateCategoryRecord.self,
            BuiltinTemplateCategoryAssignmentRecord.self,
        ]
    }

    @Model
    final class SubscriptionRecord {
        @Attribute(.unique) var id: UUID
        var name: String
        var symbolName: String
        var iconResourceName: String?
        var iconURLString: String?
        var categoryRaw: String
        var managementStateRaw: String
        var billingKindRaw: String
        var periodStartDay: Int?
        var expiryDay: Int?
        var cycleMonths: Int?
        var periodAmountMinor: Int64
        var currencyCode: String
        var currencyScale: Int
        var note: String
        var reminderEnabled: Bool
        var automaticallyRenews: Bool = false
        var revision: Int64
        var createdAt: Date
        var updatedAt: Date

        init(input: SubscriptionCreateInput, now: Date = Date()) {
            id = input.id
            name = input.name
            symbolName = input.symbolName
            iconResourceName = input.iconResourceName
            iconURLString = input.iconURLString
            categoryRaw = input.category.rawValue
            managementStateRaw = input.managementState.rawValue
            billingKindRaw = input.billingKind.rawValue
            periodStartDay = input.periodStart?.dayNumber
            expiryDay = input.expiry?.dayNumber
            cycleMonths = input.cycleMonths
            periodAmountMinor = input.money.minorUnits
            currencyCode = input.money.currency.rawValue
            currencyScale = input.money.currency.scale
            note = input.note
            reminderEnabled = input.reminderEnabled
            automaticallyRenews = input.automaticallyRenews
            revision = 1
            createdAt = now
            updatedAt = now
        }
    }

    @Model
    final class SubscriptionPeriodRecord {
        @Attribute(.unique) var id: UUID
        var subscriptionID: UUID
        var billingKindRaw: String
        var cycleMonths: Int?
        var startDay: Int
        var endDay: Int?
        var amountMinor: Int64
        var currencyCode: String
        var currencyScale: Int
        // SwiftData applies this default to rows created before source tracking existed.
        // Their exact origin cannot be reconstructed without risking false history.
        var sourceRaw: String = SubscriptionPeriodSource.legacy.rawValue
        var createdAt: Date

        init(input: SubscriptionPeriodCreateInput, now: Date = Date()) {
            id = input.id
            subscriptionID = input.subscriptionID
            billingKindRaw = input.billingKind.rawValue
            cycleMonths = input.cycleMonths
            startDay = input.start.dayNumber
            endDay = input.end?.dayNumber
            let money = input.money ?? Money(minorUnits: 0, currency: .cny)
            amountMinor = money.minorUnits
            currencyCode = money.currency.rawValue
            currencyScale = money.currency.scale
            sourceRaw = input.source.rawValue
            createdAt = now
        }

        func apply(_ input: SubscriptionPeriodUpdateInput) {
            billingKindRaw = input.billingKind.rawValue
            cycleMonths = input.cycleMonths
            startDay = input.start.dayNumber
            endDay = input.end?.dayNumber
            let money = input.money ?? Money(minorUnits: 0, currency: .cny)
            amountMinor = money.minorUnits
            currencyCode = money.currency.rawValue
            currencyScale = money.currency.scale
        }
    }

    @Model
    final class ServiceTemplateRecord {
        @Attribute(.unique) var id: UUID
        var name: String
        var aliasesData: Data
        var categoryRaw: String
        var customCategoryID: UUID?
        var symbolName: String
        var iconResourceName: String?
        var iconURLString: String?
        var suggestedBillingKindRaw: String
        var suggestedCycleMonths: Int?
        var suggestedAmountMinor: Int64?
        var currencyCode: String
        var currencyScale: Int
        var revision: Int64
        var createdAt: Date
        var updatedAt: Date

        init(input: ServiceTemplateInput, aliasesData: Data, now: Date = Date()) {
            id = input.id
            name = input.name
            self.aliasesData = aliasesData
            categoryRaw = input.category.rawValue
            customCategoryID = input.customCategoryID
            symbolName = input.symbolName
            iconResourceName = input.iconResourceName
            iconURLString = input.iconURLString
            suggestedBillingKindRaw = input.suggestedBillingKind.rawValue
            suggestedCycleMonths = input.suggestedCycleMonths
            suggestedAmountMinor = input.suggestedMoney?.minorUnits
            currencyCode = input.currency.rawValue
            currencyScale = input.currency.scale
            revision = 1
            createdAt = now
            updatedAt = now
        }

        func apply(_ input: ServiceTemplateInput, aliasesData: Data, now: Date = Date()) {
            name = input.name
            self.aliasesData = aliasesData
            categoryRaw = input.category.rawValue
            customCategoryID = input.customCategoryID
            symbolName = input.symbolName
            iconResourceName = input.iconResourceName
            iconURLString = input.iconURLString
            suggestedBillingKindRaw = input.suggestedBillingKind.rawValue
            suggestedCycleMonths = input.suggestedCycleMonths
            suggestedAmountMinor = input.suggestedMoney?.minorUnits
            currencyCode = input.currency.rawValue
            currencyScale = input.currency.scale
            revision += 1
            updatedAt = now
        }
    }

    @Model
    final class TemplateCategoryRecord {
        @Attribute(.unique) var id: UUID
        var name: String
        var revision: Int64
        var createdAt: Date
        var updatedAt: Date

        init(input: TemplateCategoryInput, now: Date = Date()) {
            id = input.id
            name = input.name
            revision = 1
            createdAt = now
            updatedAt = now
        }

        func apply(_ input: TemplateCategoryInput, now: Date = Date()) {
            name = input.name
            revision += 1
            updatedAt = now
        }
    }

    @Model
    final class BuiltinTemplateCategoryAssignmentRecord {
        @Attribute(.unique) var templateKey: String
        var categoryRaw: String
        var customCategoryID: UUID?
        var updatedAt: Date

        init(
            templateKey: String,
            assignment: TemplateCategoryAssignment,
            now: Date = Date()
        ) {
            self.templateKey = templateKey
            categoryRaw = assignment.category.rawValue
            customCategoryID = assignment.customCategoryID
            updatedAt = now
        }

        func apply(_ assignment: TemplateCategoryAssignment, now: Date = Date()) {
            categoryRaw = assignment.category.rawValue
            customCategoryID = assignment.customCategoryID
            updatedAt = now
        }
    }
}

enum AppSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            SubscriptionRecord.self,
            SubscriptionPeriodRecord.self,
            ServiceTemplateRecord.self,
            TemplateCategoryRecord.self,
            BuiltinTemplateCategoryAssignmentRecord.self,
        ]
    }

    /// Immutable snapshots used by the V2–V6 schema checksums. Do not add current fields here.
    @Model
    final class SubscriptionPeriodRecord {
        @Attribute(.unique) var id: UUID
        var subscriptionID: UUID
        var billingKindRaw: String
        var cycleMonths: Int?
        var startDay: Int
        var endDay: Int?
        var amountMinor: Int64
        var currencyCode: String
        var currencyScale: Int
        var sourceRaw: String = SubscriptionPeriodSource.legacy.rawValue
        var createdAt: Date

        init(
            id: UUID,
            subscriptionID: UUID,
            billingKindRaw: String,
            cycleMonths: Int?,
            startDay: Int,
            endDay: Int?,
            amountMinor: Int64,
            currencyCode: String,
            currencyScale: Int,
            sourceRaw: String,
            createdAt: Date
        ) {
            self.id = id
            self.subscriptionID = subscriptionID
            self.billingKindRaw = billingKindRaw
            self.cycleMonths = cycleMonths
            self.startDay = startDay
            self.endDay = endDay
            self.amountMinor = amountMinor
            self.currencyCode = currencyCode
            self.currencyScale = currencyScale
            self.sourceRaw = sourceRaw
            self.createdAt = createdAt
        }
    }

    @Model
    final class BuiltinTemplateCategoryAssignmentRecord {
        @Attribute(.unique) var templateKey: String
        var categoryRaw: String
        var customCategoryID: UUID?
        var updatedAt: Date

        init(
            templateKey: String,
            categoryRaw: String,
            customCategoryID: UUID?,
            updatedAt: Date
        ) {
            self.templateKey = templateKey
            self.categoryRaw = categoryRaw
            self.customCategoryID = customCategoryID
            self.updatedAt = updatedAt
        }
    }
}

enum AppSchemaV3: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            SubscriptionRecord.self,
            AppSchemaV2.SubscriptionPeriodRecord.self,
            SubscriptionPaymentRecord.self,
            ServiceTemplateRecord.self,
            TemplateCategoryRecord.self,
            AppSchemaV2.BuiltinTemplateCategoryAssignmentRecord.self,
        ]
    }
}

enum AppSchemaV4: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            SubscriptionRecord.self,
            AppSchemaV2.SubscriptionPeriodRecord.self,
            SubscriptionPaymentRecord.self,
            SubscriptionPaymentAttachmentRecord.self,
            ServiceTemplateRecord.self,
            TemplateCategoryRecord.self,
            AppSchemaV2.BuiltinTemplateCategoryAssignmentRecord.self,
        ]
    }
}

enum AppSchemaV5: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(5, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            SubscriptionRecord.self,
            AppSchemaV2.SubscriptionPeriodRecord.self,
            SubscriptionPaymentRecord.self,
            SubscriptionPaymentAttachmentRecord.self,
            SubscriptionPaymentAttachmentItemRecord.self,
            ServiceTemplateRecord.self,
            TemplateCategoryRecord.self,
            AppSchemaV2.BuiltinTemplateCategoryAssignmentRecord.self,
        ]
    }
}

enum AppSchemaV6: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(6, 0, 0) }

    static var models: [any PersistentModel.Type] {
        AppSchemaV5.models + [SubscriptionSharingRecord.self]
    }
}

enum AppSchemaV7: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(7, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            SubscriptionRecord.self,
            SubscriptionPeriodRecord.self,
            SubscriptionPaymentRecord.self,
            SubscriptionPaymentAttachmentRecord.self,
            SubscriptionPaymentAttachmentItemRecord.self,
            ServiceTemplateRecord.self,
            TemplateCategoryRecord.self,
            BuiltinTemplateCategoryAssignmentRecord.self,
            SubscriptionSharingRecord.self,
            DatasetMetadataRecord.self,
        ]
    }
}

enum AppSchemaV8: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(8, 0, 0) }

    static var models: [any PersistentModel.Type] {
        AppSchemaV7.models + [SubscriptionAssociationRecord.self]
    }
}

enum LegacyAppSchemaV8: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(8, 0, 0) }

    @Model
    final class SubscriptionAssociationRecord {
        @Attribute(.unique) var ownerKey: String
        var subscriptionID: UUID
        var periodID: UUID?
        var formatVersion: Int
        var planData: Data
        var accountLabel: String?
        var managementURLString: String?

        init(
            subscriptionID: UUID,
            periodID: UUID?,
            planData: Data,
            accountLabel: String? = nil,
            managementURLString: String? = nil
        ) {
            ownerKey = periodID.map { "period:" + $0.uuidString }
                ?? "subscription:" + subscriptionID.uuidString
            self.subscriptionID = subscriptionID
            self.periodID = periodID
            formatVersion = 1
            self.planData = planData
            self.accountLabel = accountLabel
            self.managementURLString = managementURLString
        }
    }

    static var models: [any PersistentModel.Type] {
        AppSchemaV7.models + [SubscriptionAssociationRecord.self]
    }
}

@Model
final class SchemaMarkerRecord {
    @Attribute(.unique) var id: String

    init(id: String = "v9") {
        self.id = id
    }
}

enum AppSchemaV9: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(9, 0, 0) }

    static var models: [any PersistentModel.Type] {
        AppSchemaV8.models + [SchemaMarkerRecord.self]
    }
}


@Model
final class DatasetMetadataRecord {
    static let singletonID = "primary"

    @Attribute(.unique) var id: String
    var revision: Int64

    init(id: String = singletonID, revision: Int64 = 0) {
        self.id = id
        self.revision = revision
    }
}

enum DatasetRevisionPersistence {
    enum WriteError: Error {
        case revisionConflict
    }

    // Scoped to one approved write and inherited across the shared Store executor hop.
    @TaskLocal static var expectedWriteRevision: Int64?

    static func current(in context: ModelContext) throws -> Int64 {
        try metadata(in: context).revision
    }

    @discardableResult
    static func increment(in context: ModelContext) throws -> Int64 {
        let metadata = try metadata(in: context)
        if let expectedWriteRevision, metadata.revision != expectedWriteRevision {
            throw WriteError.revisionConflict
        }
        metadata.revision += 1
        return metadata.revision
    }

    private static func metadata(in context: ModelContext) throws -> DatasetMetadataRecord {
        var descriptor = FetchDescriptor<DatasetMetadataRecord>()
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            return existing
        }
        let record = DatasetMetadataRecord()
        context.insert(record)
        return record
    }
}

enum AppSchemaMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [
            AppSchemaV1.self,
            AppSchemaV2.self,
            AppSchemaV3.self,
            AppSchemaV4.self,
            AppSchemaV5.self,
            AppSchemaV6.self,
            AppSchemaV7.self,
            AppSchemaV8.self,
            AppSchemaV9.self,
        ]
    }

    static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: AppSchemaV1.self, toVersion: AppSchemaV2.self),
            .lightweight(fromVersion: AppSchemaV2.self, toVersion: AppSchemaV3.self),
            .lightweight(fromVersion: AppSchemaV3.self, toVersion: AppSchemaV4.self),
            .custom(
                fromVersion: AppSchemaV4.self,
                toVersion: AppSchemaV5.self,
                willMigrate: nil,
                didMigrate: migratePaymentAttachmentsToOrderedItems
            ),
            .lightweight(fromVersion: AppSchemaV5.self, toVersion: AppSchemaV6.self),
            .lightweight(fromVersion: AppSchemaV6.self, toVersion: AppSchemaV7.self),
            .lightweight(fromVersion: AppSchemaV7.self, toVersion: AppSchemaV8.self),
            .lightweight(fromVersion: AppSchemaV8.self, toVersion: AppSchemaV9.self),
        ]
    }

    private static func migratePaymentAttachmentsToOrderedItems(
        context: ModelContext
    ) throws {
        let legacyAttachments = try context.fetch(
            FetchDescriptor<SubscriptionPaymentAttachmentRecord>()
        )
        for attachment in legacyAttachments {
            context.insert(
                SubscriptionPaymentAttachmentItemRecord(
                    paymentID: attachment.paymentID,
                    reference: attachment.reference,
                    sortOrder: 0
                )
            )
            context.delete(attachment)
        }
        try context.save()
    }
}

enum LegacyAppSchemaV8MigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [LegacyAppSchemaV8.self, AppSchemaV9.self]
    }

    static var stages: [MigrationStage] {
        [
            .custom(
                fromVersion: LegacyAppSchemaV8.self,
                toVersion: AppSchemaV9.self,
                willMigrate: { context in
                    let records = try context.fetch(
                        FetchDescriptor<LegacyAppSchemaV8.SubscriptionAssociationRecord>()
                    )
                    for record in records where record.periodID != nil {
                        context.delete(record)
                    }
                    try context.save()
                },
                didMigrate: nil
            )
        ]
    }
}
