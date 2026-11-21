import Foundation

@MainActor
final class SubscriptionMutationService {
    private unowned let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    @discardableResult
    func create(
        _ input: SubscriptionCreateInput,
        historyPolicy: SubscriptionCreationHistoryPolicy = .recordInitialPeriod,
        initialPayment: SubscriptionLinkedPaymentInput? = nil
    ) async throws -> UUID {
        try input.validateBusinessRules()
        let store = try subscriptionStore()
        let id = try await store.create(input, historyPolicy: historyPolicy, initialPayment: initialPayment)
        services.notifySubscriptionDataChanged()
        return id
    }

    func update(
        _ input: SubscriptionCreateInput,
        expectedRevision: Int64,
        historyPolicy: SubscriptionUpdateHistoryPolicy
    ) async throws {
        try input.validateBusinessRules()
        let store = try subscriptionStore()
        try await store.update(
            input,
            expectedRevision: expectedRevision,
            historyPolicy: historyPolicy
        )
        services.notifySubscriptionDataChanged()
    }

    func addPeriod(_ input: SubscriptionPeriodAddInput, payment: SubscriptionLinkedPaymentInput? = nil) async throws {
        try await subscriptionStore().addPeriod(input, payment: payment)
        services.notifySubscriptionDataChanged()
    }

    func updatePeriod(_ input: SubscriptionPeriodUpdateInput) async throws {
        try await subscriptionStore().updatePeriod(input)
        services.notifySubscriptionDataChanged()
    }

    func deletePeriod(_ input: SubscriptionPeriodDeleteInput) async throws {
        try await subscriptionStore().deletePeriod(input)
        services.notifySubscriptionDataChanged()
    }

    func addPayment(_ input: SubscriptionPaymentAddInput) async throws {
        try await services.addPayment(input)
    }

    func updatePayment(_ input: SubscriptionPaymentUpdateInput) async throws {
        try await services.updatePayment(input)
    }

    func deletePayment(_ input: SubscriptionPaymentDeleteInput) async throws {
        try await services.deletePayment(input)
    }

    func previewDeletion(
        _ targets: [SubscriptionMutationTarget]
    ) async throws -> SubscriptionDeletionPreview {
        try await services.previewSubscriptionDeletion(targets: targets)
    }

    func delete(
        _ preview: SubscriptionDeletionPreview
    ) async throws -> SubscriptionDeletionOutcome {
        try await services.deleteSubscriptions(preview)
    }

    func setManagementState(
        _ state: ManagementState,
        targets: [SubscriptionMutationTarget]
    ) async throws {
        try await services.setSubscriptionManagementState(state, targets: targets)
    }

    func renew(
        _ request: SubscriptionRenewalRequest,
        referenceDate: LocalDate = .today
    ) async throws -> SubscriptionRenewalPreview {
        try await services.confirmAutomaticRenewal(request, referenceDate: referenceDate)
    }

    func markNotRenewed(
        _ request: SubscriptionNonRenewalRequest,
        referenceDate: LocalDate = .today
    ) async throws {
        try await services.markAutomaticRenewalNotRenewed(
            request,
            referenceDate: referenceDate
        )
    }

    private func subscriptionStore() throws -> SubscriptionStore {
        guard let store = services.subscriptionStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return store
    }
}

@MainActor
final class TemplateMutationService {
    private unowned let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    func saveTemplate(_ input: ServiceTemplateInput) async throws {
        guard let store = services.templateStore else {
            throw AutomationServiceError.storeUnavailable
        }
        try await store.save(input)
        services.notifyTemplateDataChanged()
    }

    func deleteTemplate(id: UUID, expectedRevision: Int64) async throws {
        guard let store = services.templateStore else {
            throw AutomationServiceError.storeUnavailable
        }
        try await store.delete(id: id, expectedRevision: expectedRevision)
        services.notifyTemplateDataChanged()
    }

    func saveCategory(_ input: TemplateCategoryInput) async throws {
        guard let store = services.templateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        try await store.save(input)
        services.notifyTemplateDataChanged()
    }

    func categoryDeletionImpact(id: UUID) async throws -> TemplateCategoryDeletionImpact {
        guard let store = services.templateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        return try await store.deletionImpact(id: id)
    }

    func deleteCategory(
        id: UUID,
        expectedRevision: Int64,
        expectedImpact: TemplateCategoryDeletionImpact? = nil
    ) async throws {
        guard let store = services.templateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        try await store.delete(id: id, expectedRevision: expectedRevision, expectedImpact: expectedImpact)
        services.notifyTemplateDataChanged()
    }

    func assignBuiltinCategory(
        _ assignment: TemplateCategoryAssignment,
        templateKey: String
    ) async throws {
        guard let store = services.builtinTemplateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        try await store.assign(assignment, toBuiltinTemplate: templateKey)
        services.notifyTemplateDataChanged()
    }

    func assignBuiltinCategory(
        _ assignment: TemplateCategoryAssignment,
        templateKey: String,
        expectedRevision: Int64?
    ) async throws {
        guard let store = services.builtinTemplateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        try await store.assign(
            assignment,
            toBuiltinTemplate: templateKey,
            expectedRevision: expectedRevision
        )
        services.notifyTemplateDataChanged()
    }

    func resetBuiltinCategory(templateKey: String, expectedRevision: Int64) async throws {
        guard let store = services.builtinTemplateCategoryStore else {
            throw AutomationServiceError.storeUnavailable
        }
        try await store.resetBuiltinTemplate(key: templateKey, expectedRevision: expectedRevision)
        services.notifyTemplateDataChanged()
    }
}

enum AutomationServiceError: LocalizedError {
    case storeUnavailable

    var errorDescription: String? {
        "订阅数据库尚未就绪。"
    }
}
