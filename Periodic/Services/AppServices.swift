import Foundation
import Observation
import SwiftData

/// App-wide dependencies. Window selection and presentation state stay in views.
@MainActor
@Observable
final class AppServices {
    let terminationGuard = ApplicationTerminationGuard()
    let persistence: PersistenceController
    let subscriptionStore: SubscriptionStore?
    let templateStore: TemplateStore?
    let templateCategoryStore: TemplateCategoryStore?
    let appleIconSearch: AppleIconSearchClient
    let appleIconCache: AppleIconCache
    let paymentAttachmentStore: PaymentAttachmentStore
    let exchangeRates: FrankfurterExchangeRateClient
    let subscriptionNotifications: SubscriptionNotificationService
    let dataExchange: DataExchangeService?
    let builtinTemplateCategoryStore: BuiltinTemplateCategoryStore?
    let datasetMetadataStore: DatasetMetadataStore?
    let mcpProposals: MCPProposalRegistry
    let builtinTemplates: BuiltinTemplateCatalog?
    let templateLibrary = TemplateLibraryFeature()
    let modelContainer: ModelContainer?
    @ObservationIgnored lazy var subscriptionMutations = SubscriptionMutationService(
        services: self
    )
    @ObservationIgnored lazy var templateMutations = TemplateMutationService(services: self)
    @ObservationIgnored lazy var automationQueries = PeriodicAutomationQueryService(
        services: self
    )
    let mcpAuthorization: MCPAuthorizationService
    @ObservationIgnored lazy var mcpQueries = MCPQueryService(services: self)
    @ObservationIgnored lazy var mcpMutations = MCPMutationCoordinator(services: self)
    @ObservationIgnored lazy var mcpServer = MCPServerController(
        services: self,
        defaults: defaults
    )
    private(set) var initializationError: PresentedError?
    private(set) var builtinTemplateError: PresentedError?
    private(set) var subscriptionDataVersion = 0
    private(set) var dateContextRevision = 0
    private(set) var templateDataVersion = 0
    private var didPrepareDevelopmentData = false
    private let defaults: UserDefaults
    @ObservationIgnored private let subscriptionSnapshotCache = SubscriptionSnapshotCache()
    @ObservationIgnored private var preparedDatasetID: UUID?
    @ObservationIgnored private var preparationTask: PreparationTask?
    @ObservationIgnored private var preparationGeneration = 0
    @ObservationIgnored private var requestedNotificationReconciliation = 0
    @ObservationIgnored private var completedNotificationReconciliation = 0
    @ObservationIgnored private var notificationReconciliationTask: Task<Void, Never>?
    @ObservationIgnored private var notificationReconciliationReferenceDate = LocalDate.today
    @ObservationIgnored private var notificationReconciliationTail: Task<Void, Never>?
    @ObservationIgnored private var notificationReconciliationSequence = 0
    @ObservationIgnored private let notificationReconciliationHandler:
        (@MainActor ([SubscriptionDTO], LocalDate) async -> Void)?
    private let usesPersistentStore: Bool

    private struct PreparationTask {
        let datasetID: UUID
        let generation: Int
        let task: Task<Void, Error>
    }
    var datasetID: UUID { AppPreferenceValues.datasetID(in: defaults) }
    var exchangeRateBaseCurrency: CurrencyCode {
        defaults.string(forKey: PreferenceKey.exchangeRateBaseCurrency)
            .flatMap(CurrencyCode.init(rawValue:)) ?? .cny
    }


    init(
        persistence: PersistenceController = PersistenceController(),
        inMemory: Bool? = nil,
        appleIconCache: AppleIconCache? = nil,
        paymentAttachmentStore: PaymentAttachmentStore? = nil,
        defaults: UserDefaults = .standard,
        notificationReconciliationHandler: (@MainActor ([SubscriptionDTO], LocalDate) async -> Void)? = nil
    ) {
        let processArguments = ProcessInfo.processInfo.arguments
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            && (NSClassFromString("XCTestCase") != nil
                || NSClassFromString("XCTest.XCTestCase") != nil)
        let useMemoryStore = inMemory
            ?? (isTestHost || processArguments.contains("-store-in-memory"))
        let enablesSampleNotifications = useMemoryStore
            && processArguments.contains("-enable-test-notifications")
        let resolvedAppleIconCache = appleIconCache ?? AppleIconCache(
            storageRoot: Self.defaultIconStorageRoot(
                useMemoryStore: useMemoryStore,
                storeURL: persistence.storeURL
            )
        )
        let resolvedPaymentAttachmentStore = paymentAttachmentStore ?? PaymentAttachmentStore(
            storageRoot: Self.defaultPaymentAttachmentStorageRoot(
                useMemoryStore: useMemoryStore,
                storeURL: persistence.storeURL
            )
        )
        let mcpProposals = MCPProposalRegistry()
        let mcpCredentialURL = isTestHost
            ? FileManager.default.temporaryDirectory
                .appending(path: "PeriodicTests-\(UUID().uuidString)", directoryHint: .isDirectory)
                .appending(path: "credential.json")
            : AppConfiguration.mcpCredentialURL
        let mcpAuthorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            proposals: mcpProposals,
            credentialStore: MCPSharedCredentialStore(url: mcpCredentialURL)
        )
        self.mcpProposals = mcpProposals
        self.mcpAuthorization = mcpAuthorization
        self.persistence = persistence
        self.defaults = defaults
        self.notificationReconciliationHandler = notificationReconciliationHandler
        usesPersistentStore = !useMemoryStore
        appleIconSearch = AppleIconSearchClient()
        self.appleIconCache = resolvedAppleIconCache
        self.paymentAttachmentStore = resolvedPaymentAttachmentStore
        exchangeRates = FrankfurterExchangeRateClient()
        subscriptionNotifications = SubscriptionNotificationService(
            isSystemIntegrationEnabled: !useMemoryStore || enablesSampleNotifications,
            defaults: defaults,
            submissionHistoryKey: useMemoryStore
                ? PreferenceKey.submittedSampleNotificationRequests
                : PreferenceKey.submittedNotificationRequests,
            namespace: useMemoryStore ? .sample : .production,
            obsoleteNamespaces: useMemoryStore ? [] : [.sample]
        )
        do {
            builtinTemplates = try BuiltinTemplateCatalog.load()
        } catch {
            builtinTemplates = nil
            builtinTemplateError = PresentedError(error, title: "无法读取内置模板")
        }
        do {
            let schema = Schema(versionedSchema: AppSchemaV9.self)
            let container: ModelContainer
            do {
                container = try persistence.makeContainer(
                    schema: schema,
                    migrationPlan: AppSchemaMigrationPlan.self,
                    inMemory: useMemoryStore
                )
            } catch {
                let primaryError = error
                guard !useMemoryStore,
                      (try? persistence.storeMetadataChecksumMatches(LegacyAppSchemaV8.self)) == true else {
                    throw primaryError
                }
                container = try persistence.makeContainer(
                    schema: schema,
                    migrationPlan: LegacyAppSchemaV8MigrationPlan.self
                )
            }
            modelContainer = container
            let database = DatabaseSession(modelContainer: container)
            subscriptionStore = SubscriptionStore(database: database)
            templateStore = TemplateStore(database: database)
            templateCategoryStore = TemplateCategoryStore(database: database)
            builtinTemplateCategoryStore = BuiltinTemplateCategoryStore(database: database)
            datasetMetadataStore = DatasetMetadataStore(database: database)
            dataExchange = DataExchangeService(
                store: DataExchangeStore(database: database),
                iconCache: resolvedAppleIconCache,
                paymentAttachmentStore: resolvedPaymentAttachmentStore
            )
        } catch {
            modelContainer = nil
            subscriptionStore = nil
            templateStore = nil
            templateCategoryStore = nil
            builtinTemplateCategoryStore = nil
            datasetMetadataStore = nil
            dataExchange = nil
            initializationError = PresentedError(error, title: "无法打开订阅数据")
        }
    }


    func prepareDevelopmentDataIfRequested(referenceDate: LocalDate = .today) async throws {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-store-in-memory"),
              arguments.contains("-seed-test-data"),
              !didPrepareDevelopmentData,
              let subscriptionStore else {
            return
        }
        didPrepareDevelopmentData = true
        let existingItems = try await subscriptionStore.fetchAll()
        guard existingItems.isEmpty else { return }
        let subscriptions = DevelopmentSubscriptionDataset.make(
            referenceDate: referenceDate,
            templates: builtinTemplates?.templates ?? []
        )
        let history = DevelopmentSubscriptionDataset.makeHistory(
            for: subscriptions,
            referenceDate: referenceDate
        )
        try await subscriptionStore.create(
            subscriptions,
            additionalPeriods: history.periods,
            payments: history.payments,
            recordsInitialPeriods: false
        )
        _ = try await subscriptionStore.backfillSubscriptionCoverage()
        notifySubscriptionDataChanged()
        #endif
    }

    /// Runs one-time launch maintenance once per process and dataset. Failed
    /// preparation is not marked complete so the next window open can retry it.
    func prepareApplicationDataIfNeeded() async throws {
        let requestedDatasetID = datasetID
        if preparedDatasetID == requestedDatasetID { return }
        if let preparationTask, preparationTask.datasetID == requestedDatasetID {
            try await preparationTask.task.value
            return
        }

        preparationGeneration &+= 1
        let currentGeneration = preparationGeneration
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            try await self.prepareStoredSubscriptionData(datasetID: requestedDatasetID)
            try await self.prepareDevelopmentDataIfRequested()
        }
        preparationTask = PreparationTask(
            datasetID: requestedDatasetID,
            generation: currentGeneration,
            task: task
        )
        defer {
            if preparationTask?.generation == currentGeneration {
                preparationTask = nil
            }
        }
        try await task.value
        if datasetID == requestedDatasetID, preparationGeneration == currentGeneration {
            preparedDatasetID = requestedDatasetID
        }
    }

    func prepareStoredSubscriptionData() async throws {
        try await prepareStoredSubscriptionData(datasetID: datasetID)
    }

    private func prepareStoredSubscriptionData(datasetID: UUID) async throws {
        guard usesPersistentStore, let subscriptionStore else { return }
        if let dataExchange, try await dataExchange.migrateLegacyIconReferences() {
            notifySubscriptionDataChanged()
            notifyTemplateDataChanged()
        }
        let backfillKey = PreferenceKey.lifetimePeriodBackfillCompleted(
            datasetID: datasetID
        )
        if !defaults.bool(forKey: backfillKey) {
            _ = try await subscriptionStore.backfillLifetimePeriods()
            defaults.set(true, forKey: backfillKey)
        }
        let coverageKey = PreferenceKey.subscriptionCoverageBackfillCompleted(datasetID: datasetID)
        if !defaults.bool(forKey: coverageKey) {
            if try await subscriptionStore.backfillSubscriptionCoverage() > 0 {
                notifySubscriptionDataChanged()
            }
            defaults.set(true, forKey: coverageKey)
        }
        await retryPendingIconCleanup()
        await removeOrphanedIcons()
        await retryPendingPaymentAttachmentCleanup()
        await removeOrphanedPaymentAttachments()
    }

    func dateContextDidChange() {
        dateContextRevision &+= 1
        enqueueSubscriptionNotificationReconciliation()
    }

    func notifySubscriptionDataChanged() {
        subscriptionDataVersion &+= 1
        enqueueSubscriptionNotificationReconciliation()
    }

    func cachedSubscriptionSnapshot(
        referenceDate: LocalDate = .today
    ) -> SubscriptionDataSnapshot? {
        subscriptionSnapshotCache.cached(
            for: subscriptionSnapshotKey(referenceDate: referenceDate)
        )
    }

    func loadSubscriptionSnapshot(
        referenceDate: LocalDate = .today,
        forceRefresh: Bool = false
    ) async throws -> SubscriptionDataSnapshot {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        let key = subscriptionSnapshotKey(referenceDate: referenceDate)
        return try await subscriptionSnapshotCache.snapshot(for: key, forceRefresh: forceRefresh) {
            let (result, revision) = try await subscriptionStore.loadSnapshotSource()
            return await SubscriptionDataSnapshot.make(
                key: key,
                storeRevision: revision,
                subscriptions: result.subscriptions,
                invalidRecordCount: result.invalidRecordCount
            )
        }
    }

    func releaseForegroundCaches() {
        templateLibrary.releaseCachedContent()
    }

    func handleMemoryPressure() {
        // The template library is live presentation state until the last window closes.
        subscriptionSnapshotCache.release()
        AppLog.lifecycle.info("Released cached subscription data after memory pressure")
    }

    private func subscriptionSnapshotKey(
        referenceDate: LocalDate
    ) -> SubscriptionSnapshotKey {
        SubscriptionSnapshotKey(
            datasetID: datasetID,
            dataVersion: subscriptionDataVersion,
            referenceDate: referenceDate
        )
    }

    func enqueueSubscriptionNotificationReconciliation(
        referenceDate: LocalDate = .today
    ) {
        requestedNotificationReconciliation &+= 1
        notificationReconciliationReferenceDate = referenceDate
        guard notificationReconciliationTask == nil else { return }
        notificationReconciliationTask = Task { @MainActor [weak self] in
            await self?.reconcileQueuedSubscriptionNotifications()
        }
    }

    private func reconcileQueuedSubscriptionNotifications() async {
        while completedNotificationReconciliation < requestedNotificationReconciliation {
            let request = requestedNotificationReconciliation
            let referenceDate = notificationReconciliationReferenceDate
            do {
                try await reconcileSubscriptionNotifications(referenceDate: referenceDate)
            } catch {
                AppLog.lifecycle.error(
                    "Failed to reconcile subscription notifications after subscription data changed"
                )
            }
            completedNotificationReconciliation = request
        }
        notificationReconciliationTask = nil
    }

    func notifyTemplateDataChanged() {
        templateDataVersion &+= 1
    }

    func previewSubscriptionDeletion(
        targets: [SubscriptionMutationTarget]
    ) async throws -> SubscriptionDeletionPreview {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        return try await subscriptionStore.previewDeletion(targets)
    }

    func deleteSubscriptions(
        _ preview: SubscriptionDeletionPreview
    ) async throws -> SubscriptionDeletionOutcome {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        let result = try await subscriptionStore.delete(preview)
        let pendingIconCleanupCount: Int
        let pendingPaymentAttachmentCleanupCount: Int
        if usesPersistentStore {
            let queuedReferences = pendingIconCleanupReferences.union(
                result.unreferencedIconReferences
            )
            storePendingIconCleanupReferences(queuedReferences)
            await retryPendingIconCleanup()
            pendingIconCleanupCount = pendingIconCleanupReferences.count
            let queuedAttachmentReferences = pendingPaymentAttachmentCleanupReferences.union(
                result.unreferencedPaymentAttachmentReferences
            )
            storePendingPaymentAttachmentCleanupReferences(queuedAttachmentReferences)
            await retryPendingPaymentAttachmentCleanup()
            pendingPaymentAttachmentCleanupCount =
                pendingPaymentAttachmentCleanupReferences.count
        } else {
            pendingIconCleanupCount = await appleIconCache.removeStoredImages(
                references: result.unreferencedIconReferences
            ).count
            pendingPaymentAttachmentCleanupCount = await paymentAttachmentStore
                .removeStoredImages(
                    references: result.unreferencedPaymentAttachmentReferences
                ).count
        }
        notifySubscriptionDataChanged()
        return SubscriptionDeletionOutcome(
            pendingIconCleanupCount: pendingIconCleanupCount,
            pendingPaymentAttachmentCleanupCount: pendingPaymentAttachmentCleanupCount
        )
    }

    func addPayment(_ input: SubscriptionPaymentAddInput) async throws {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        try await subscriptionStore.addPayment(input)
        notifySubscriptionDataChanged()
    }

    func updatePayment(_ input: SubscriptionPaymentUpdateInput) async throws {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        try await subscriptionStore.updatePayment(input)
        await cleanPaymentAttachments(
            candidates: Set(input.original.attachmentReferences)
        )
        notifySubscriptionDataChanged()
    }

    func deletePayment(_ input: SubscriptionPaymentDeleteInput) async throws {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        try await subscriptionStore.deletePayment(input)
        await cleanPaymentAttachments(
            candidates: Set(input.original.attachmentReferences)
        )
        notifySubscriptionDataChanged()
    }

    func discardUncommittedPaymentAttachments(
        _ writes: [PaymentAttachmentStore.ImportedImageWrite],
        keeping additionalReferences: Set<String> = []
    ) async {
        guard let subscriptionStore else {
            await paymentAttachmentStore.releaseImportedImages(writes)
            return
        }
        do {
            let referenced = try await subscriptionStore
                .referencedPaymentAttachmentReferences()
            await paymentAttachmentStore.discardImportedImages(
                writes,
                keeping: referenced.union(additionalReferences)
            )
        } catch {
            // Retain the file if current database references cannot be read.
            await paymentAttachmentStore.releaseImportedImages(writes)
            AppLog.persistence.error("Failed to verify an uncommitted payment attachment")
        }
    }

    func finalizeCommittedPaymentAttachments(
        _ writes: [PaymentAttachmentStore.ImportedImageWrite],
        retainedReferences: Set<String>
    ) async {
        let retainedWrites = writes.filter { retainedReferences.contains($0.reference) }
        let discardedWrites = writes.filter { !retainedReferences.contains($0.reference) }
        await paymentAttachmentStore.releaseImportedImages(retainedWrites)
        await discardUncommittedPaymentAttachments(
            discardedWrites,
            keeping: retainedReferences
        )
    }

    func discardUncommittedIcons(_ writes: [AppleIconCache.ImportedImageWrite]) async {
        guard !writes.isEmpty else { return }
        guard let dataExchange else {
            await appleIconCache.releaseImportedImages(writes)
            return
        }
        do {
            let referenced = try await dataExchange.referencedIconReferences()
            await appleIconCache.discardImportedImages(writes, keeping: referenced)
        } catch {
            await appleIconCache.releaseImportedImages(writes)
            AppLog.persistence.error("Failed to verify uncommitted subscription icons")
        }
    }

    func finalizeCommittedIcons(
        _ writes: [AppleIconCache.ImportedImageWrite],
        retainedReferences: Set<String>
    ) async {
        await appleIconCache.releaseImportedImages(
            writes.filter { retainedReferences.contains($0.reference) }
        )
        await discardUncommittedIcons(
            writes.filter { !retainedReferences.contains($0.reference) }
        )
    }

    private func removeOrphanedIcons() async {
        guard let dataExchange else { return }
        do {
            let checkpoint = await appleIconCache.cleanupCheckpoint()
            let referenced = try await dataExchange.referencedIconReferences()
            let failures = await appleIconCache.removeUnreferencedImages(
                keeping: referenced,
                modifiedBefore: Date().addingTimeInterval(-24 * 60 * 60),
                protectedSince: checkpoint
            )
            storePendingIconCleanupReferences(pendingIconCleanupReferences.union(failures))
        } catch {
            AppLog.persistence.error("Failed to clean unreferenced subscription icons")
        }
    }

    func setSubscriptionManagementState(
        _ state: ManagementState,
        targets: [SubscriptionMutationTarget]
    ) async throws {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        try await subscriptionStore.setManagementState(state, for: targets)
        notifySubscriptionDataChanged()
    }

    func confirmAutomaticRenewal(
        _ request: SubscriptionRenewalRequest,
        referenceDate: LocalDate = .today
    ) async throws -> SubscriptionRenewalPreview {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        let preview = try await subscriptionStore.confirmAutomaticRenewal(
            request,
            referenceDate: referenceDate
        )
        notifySubscriptionDataChanged()
        return preview
    }

    func markAutomaticRenewalNotRenewed(
        _ request: SubscriptionNonRenewalRequest,
        referenceDate: LocalDate = .today
    ) async throws {
        guard let subscriptionStore else { throw AppServicesError.storeUnavailable }
        try await subscriptionStore.markAutomaticRenewalNotRenewed(
            request,
            referenceDate: referenceDate
        )
        subscriptionNotifications.recordHandledPeriod(
            subscriptionID: request.subscriptionID,
            expiry: request.expectedExpiry
        )
        notifySubscriptionDataChanged()
    }

    func requestSubscriptionNotificationAuthorization(
        referenceDate: LocalDate = .today
    ) async throws {
        await subscriptionNotifications.requestAuthorization()
        try await reconcileSubscriptionNotifications(referenceDate: referenceDate)
    }

    func reconcileSubscriptionNotifications(referenceDate: LocalDate = .today) async throws {
        let previousTask = notificationReconciliationTail
        notificationReconciliationSequence &+= 1
        let sequence = notificationReconciliationSequence
        let reconciliationTask = Task { @MainActor in
            await previousTask?.value
            let snapshot = try await loadSubscriptionSnapshot(referenceDate: referenceDate)
            // A newer commit queues its own pass. Never unschedule from an old or partial set.
            guard snapshot.key == subscriptionSnapshotKey(referenceDate: referenceDate) else { return }
            guard snapshot.invalidRecordCount == 0 else {
                throw SubscriptionLoadError.invalidRecords(snapshot.invalidRecordCount)
            }
            let subscriptions = snapshot.subscriptions
            if let notificationReconciliationHandler {
                await notificationReconciliationHandler(subscriptions, referenceDate)
            } else {
                await subscriptionNotifications.reconcile(
                    subscriptions: subscriptions,
                    referenceDate: referenceDate
                )
            }
        }
        notificationReconciliationTail = Task { @MainActor in
            do {
                try await reconciliationTask.value
            } catch {
                // The caller that requested this pass handles fetch failures.
            }
            if sequence == notificationReconciliationSequence {
                notificationReconciliationTail = nil
            }
        }
        try await reconciliationTask.value
    }

    static func defaultIconStorageRoot(
        useMemoryStore: Bool,
        storeURL: URL = AppConfiguration.storeURL,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> URL? {
        guard useMemoryStore else { return persistentAssetStorageRoot(for: storeURL) }
        return temporaryDirectory
            .appending(path: "Periodic", directoryHint: .isDirectory)
            .appending(path: "InMemoryIconCache", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    static func defaultPaymentAttachmentStorageRoot(
        useMemoryStore: Bool,
        storeURL: URL = AppConfiguration.storeURL,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> URL? {
        guard useMemoryStore else { return persistentAssetStorageRoot(for: storeURL) }
        return temporaryDirectory
            .appending(path: "Periodic", directoryHint: .isDirectory)
            .appending(path: "InMemoryPaymentAttachments", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private static func persistentAssetStorageRoot(for storeURL: URL) -> URL? {
        guard storeURL.standardizedFileURL != AppConfiguration.storeURL.standardizedFileURL else {
            return nil
        }
        return storeURL.deletingLastPathComponent()
            .appending(path: storeURL.lastPathComponent + ".assets", directoryHint: .isDirectory)
    }

    private var pendingIconCleanupReferences: Set<String> {
        Set(defaults.stringArray(forKey: PreferenceKey.pendingIconCleanupReferences) ?? [])
    }

    private func storePendingIconCleanupReferences(_ references: Set<String>) {
        if references.isEmpty {
            defaults.removeObject(forKey: PreferenceKey.pendingIconCleanupReferences)
        } else {
            defaults.set(
                references.sorted(),
                forKey: PreferenceKey.pendingIconCleanupReferences
            )
        }
    }

    private func retryPendingIconCleanup() async {
        let pendingReferences = pendingIconCleanupReferences
        guard !pendingReferences.isEmpty, let dataExchange else { return }
        do {
            let checkpoint = await appleIconCache.cleanupCheckpoint()
            let referencedImages = try await dataExchange.referencedIconReferences()
            let orphanedReferences = StoredIconReference.normalized(pendingReferences)
                .subtracting(StoredIconReference.normalized(referencedImages))
            let failures = await appleIconCache.removeStoredImages(
                references: orphanedReferences,
                protectedSince: checkpoint
            )
            storePendingIconCleanupReferences(failures)
        } catch {
            AppLog.persistence.error("Failed to retry subscription icon cleanup")
        }
    }

    private var pendingPaymentAttachmentCleanupReferences: Set<String> {
        Set(
            defaults.stringArray(
                forKey: PreferenceKey.pendingPaymentAttachmentCleanupReferences
            ) ?? []
        )
    }

    private func storePendingPaymentAttachmentCleanupReferences(
        _ references: Set<String>
    ) {
        if references.isEmpty {
            defaults.removeObject(
                forKey: PreferenceKey.pendingPaymentAttachmentCleanupReferences
            )
        } else {
            defaults.set(
                references.sorted(),
                forKey: PreferenceKey.pendingPaymentAttachmentCleanupReferences
            )
        }
    }

    private func cleanPaymentAttachments(candidates: Set<String>) async {
        guard !candidates.isEmpty, let subscriptionStore else { return }
        if usesPersistentStore {
            storePendingPaymentAttachmentCleanupReferences(
                pendingPaymentAttachmentCleanupReferences.union(candidates)
            )
            await retryPendingPaymentAttachmentCleanup()
            return
        }
        do {
            let referenced = try await subscriptionStore
                .referencedPaymentAttachmentReferences()
            _ = await paymentAttachmentStore.removeStoredImages(
                references: candidates.subtracting(referenced)
            )
        } catch {
            AppLog.persistence.error("Failed to clean payment attachments")
        }
    }

    private func retryPendingPaymentAttachmentCleanup() async {
        let pendingReferences = pendingPaymentAttachmentCleanupReferences
        guard !pendingReferences.isEmpty, let subscriptionStore else { return }
        do {
            let referenced = try await subscriptionStore
                .referencedPaymentAttachmentReferences()
            let failures = await paymentAttachmentStore.removeStoredImages(
                references: pendingReferences.subtracting(referenced)
            )
            storePendingPaymentAttachmentCleanupReferences(failures)
        } catch {
            AppLog.persistence.error("Failed to retry payment attachment cleanup")
        }
    }

    private func removeOrphanedPaymentAttachments() async {
        guard let subscriptionStore else { return }
        do {
            let referenced = try await subscriptionStore
                .referencedPaymentAttachmentReferences()
            let failures = await paymentAttachmentStore.removeUnreferencedImages(
                keeping: referenced,
                modifiedBefore: Date().addingTimeInterval(-24 * 60 * 60)
            )
            guard !failures.isEmpty else { return }
            storePendingPaymentAttachmentCleanupReferences(
                pendingPaymentAttachmentCleanupReferences.union(failures)
            )
        } catch {
            AppLog.persistence.error("Failed to reconcile stored payment attachments")
        }
    }
}

private enum AppServicesError: LocalizedError {
    case storeUnavailable

    var errorDescription: String? { "订阅数据库尚未就绪。" }
}
