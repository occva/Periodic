import Foundation
import SwiftData

actor DatasetMetadataStore: ModelActor {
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

    func revision() throws -> Int64 {
        try DatasetRevisionPersistence.current(in: modelContext)
    }
}
struct AutomationDatasetMetadata: Sendable {
    let id: UUID
    let revision: Int64
}


struct AutomationSubscriptionLoadResult: Sendable {
    let subscriptions: [SubscriptionDTO]
    let invalidRecordCount: Int
}

struct AutomationTemplateSnapshot: Sendable {
    let catalogVersion: String
    let templates: [ServiceTemplateDTO]
}

struct AutomationOverviewSnapshot: Sendable {
    let totalCount: Int
    let effectiveRecurringCount: Int
    let effectiveLifetimeCount: Int
    let expiredCount: Int
    let inactiveCount: Int
    let unknownDateCount: Int
    let pendingRenewalCount: Int
    let currencyForecasts: [CurrencyForecast]
    let categoryForecasts: [CategoryForecast]
}

@MainActor
final class PeriodicAutomationQueryService {
    private unowned let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    func datasetMetadata() async throws -> AutomationDatasetMetadata {
        AutomationDatasetMetadata(
            id: services.datasetID,
            revision: try await datasetRevision()
        )
    }

    func datasetRevision() async throws -> Int64 {
        guard let store = services.datasetMetadataStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.revision()
    }

    func subscriptions(id: UUID? = nil) async throws -> AutomationSubscriptionLoadResult {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        let result = try await store.loadSubscriptions(id: id)
        return AutomationSubscriptionLoadResult(
            subscriptions: result.subscriptions,
            invalidRecordCount: result.invalidRecordCount
        )
    }
    func upcoming(within days: Int, referenceDate: LocalDate) async throws -> [SubscriptionDTO] {
        try await upcomingResult(within: days, referenceDate: referenceDate).subscriptions
    }

    func upcomingResult(within days: Int, referenceDate: LocalDate) async throws -> AutomationSubscriptionLoadResult {
        let result = try await subscriptions()
        let analytics = SubscriptionAnalytics(
            items: result.subscriptions.map(SubscriptionListItem.init(dto:)),
            referenceDate: referenceDate
        )
        let ids = Set(analytics.upcomingItems(within: days).map(\.id))
        return AutomationSubscriptionLoadResult(
            subscriptions: result.subscriptions.filter { ids.contains($0.id) },
            invalidRecordCount: result.invalidRecordCount
        )
    }


    func subscription(id: UUID) async throws -> SubscriptionDetailSnapshot {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.fetchDetail(for: id)
    }

    func periods(subscriptionID: UUID) async throws -> [SubscriptionPeriodDTO] {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.fetchPeriods(for: subscriptionID)
    }

    func loadPeriods(
        in scope: SubscriptionHistoryScope, hasPayment: Bool? = nil
    ) async throws -> SubscriptionHistoryLoadResult<SubscriptionPeriodDTO> {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.loadPeriods(in: scope, hasPayment: hasPayment)
    }

    func payments(subscriptionID: UUID) async throws -> [SubscriptionPaymentDTO] {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.fetchPayments(for: subscriptionID)
    }

    func loadPayments(in scope: SubscriptionHistoryScope) async throws -> SubscriptionHistoryLoadResult<SubscriptionPaymentDTO> {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.loadPayments(in: scope)
    }

    func paymentActivities() async throws -> SubscriptionHistoryLoadResult<SubscriptionPaymentActivityDTO> {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.loadPaymentActivities()
    }

    func templates() async throws -> AutomationTemplateSnapshot {
        guard let userStore = services.templateStore,
              let assignmentStore = services.builtinTemplateCategoryStore,
              let catalog = services.builtinTemplates else {
            throw AutomationServiceError.storeUnavailable
        }
        let userTemplates = try await userStore.fetchAll()
        let assignments = try await assignmentStore.fetchAssignments()
        let builtinTemplates = catalog.templates.map { template in
            guard case .builtin(let key) = template.key,
                  let assignment = assignments[key] else {
                return template
            }
            return template.assigningCategory(assignment)
        }
        return AutomationTemplateSnapshot(
            catalogVersion: catalog.version,
            templates: builtinTemplates + userTemplates
        )
    }

    func categories() async throws -> [TemplateCategoryDTO] {
        guard let store = services.templateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.fetchAll()
    }

    func builtinAssignments() async throws -> [BuiltinTemplateCategoryAssignmentDTO] {
        guard let store = services.builtinTemplateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.fetchAssignmentRecords()
    }

    func overview(referenceDate: LocalDate) async throws -> AutomationOverviewSnapshot {
        let result = try await subscriptions()
        let analytics = SubscriptionAnalytics(
            items: result.subscriptions.map(SubscriptionListItem.init(dto:)),
            referenceDate: referenceDate
        )
        return AutomationOverviewSnapshot(
            totalCount: analytics.items.count,
            effectiveRecurringCount: analytics.effectiveRecurringCount,
            effectiveLifetimeCount: analytics.effectiveLifetimeCount,
            expiredCount: analytics.expiredCount,
            inactiveCount: analytics.inactiveCount,
            unknownDateCount: analytics.unknownDateCount,
            pendingRenewalCount: analytics.automaticRenewalDueItems.count,
            currencyForecasts: analytics.currencyForecasts,
            categoryForecasts: analytics.categoryForecasts
        )
    }
}
