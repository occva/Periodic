import Foundation
import SwiftData

actor SubscriptionStore: ModelActor {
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

    enum StoreError: LocalizedError, Equatable {
        case invalidStoredValue(String)
        case notFound
        case periodNotFound
        case paymentNotFound
        case incompletePeriodDates
        case invalidPaymentDate
        case invalidPaymentAmount
        case invalidPaymentPeriod
        case revisionConflict

        var errorDescription: String? {
            switch self {
            case .invalidStoredValue(let field): "订阅数据的 \(field) 字段无法识别。"
            case .notFound: "这条订阅已不存在。"
            case .periodNotFound: "这条周期记录已不存在。"
            case .paymentNotFound: "这条消费记录已不存在。"
            case .incompletePeriodDates: "开始日期和到期日期必须同时填写，才能添加周期记录。"
            case .invalidPaymentDate: "付款日期不能晚于今天。"
            case .invalidPaymentAmount: "付款金额不能为负数。"
            case .invalidPaymentPeriod: "消费记录关联的周期或覆盖日期无效。"
            case .revisionConflict: "这条订阅已在别处修改，请刷新后重试。"
            }
        }
    }

    private var sharingPersistence: SubscriptionSharingPersistence {
        SubscriptionSharingPersistence(context: modelContext)
    }

    private var associationPersistence: SubscriptionAssociationPersistence {
        SubscriptionAssociationPersistence(context: modelContext)
    }

    func fetchAll() throws -> [SubscriptionDTO] {
        let result = try loadSubscriptions()
        guard result.invalidRecordCount == 0 else {
            throw SubscriptionLoadError.invalidRecords(result.invalidRecordCount)
        }
        return result.subscriptions
    }

    #if DEBUG || TEST_SUPPORT
    private(set) var fullSubscriptionReadCount = 0
    #endif

    // Both reads run on the same serial store executor without a suspension point.
    func loadSnapshotSource() throws -> (result: SubscriptionLoadResult, revision: Int64) {
        try (loadSubscriptions(), DatasetRevisionPersistence.current(in: modelContext))
    }

    func loadSubscriptions(id: UUID? = nil) throws -> SubscriptionLoadResult {
        #if DEBUG || TEST_SUPPORT
        if id == nil { fullSubscriptionReadCount += 1 }
        #endif
        var descriptor = FetchDescriptor<SubscriptionRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        if let id { descriptor.predicate = #Predicate { $0.id == id } }
        let records = try modelContext.fetch(descriptor)
        let knownSubscriptionIDs = Set(records.map(\.id))
        let sharingResult = try sharingPersistence.loadCurrentPlans(for: id)
        let associationResult = try associationPersistence.loadCurrentPlans(for: id)
        var invalidAssociationIDs = associationResult.invalidSubscriptionIDs
        let orphanAssociationIDs = associationResult.recordSubscriptionIDs
            .subtracting(knownSubscriptionIDs)
        invalidAssociationIDs.formUnion(orphanAssociationIDs)
        // Only a complete set of subscriptions can establish graph-wide invariants.
        if id == nil {
            do {
                try SubscriptionAssociationGraph.validate(
                    plansByParentID: associationResult.plansBySubscriptionID,
                    knownSubscriptionIDs: knownSubscriptionIDs
                )
            } catch {
                invalidAssociationIDs.formUnion(associationResult.plansBySubscriptionID.keys)
                invalidAssociationIDs.formUnion(
                    associationResult.plansBySubscriptionID.values.flatMap(\.childSubscriptionIDs)
                )
            }
        }
        var subscriptions: [SubscriptionDTO] = []
        var invalidRecordCount = orphanAssociationIDs.count
        for record in records {
            guard !sharingResult.invalidSubscriptionIDs.contains(record.id),
                  !invalidAssociationIDs.contains(record.id) else {
                invalidRecordCount += 1
                continue
            }
            do {
                subscriptions.append(try makeDTO(
                    record,
                    sharingPlans: sharingResult.plansByOwnerKey,
                    associations: associationResult.plansBySubscriptionID,
                    accountLabels: associationResult.accountLabelsBySubscriptionID,
                    managementURLs: associationResult.managementURLsBySubscriptionID
                ))
            } catch {
                invalidRecordCount += 1
            }
        }
        if invalidRecordCount > 0 {
            AppLog.persistence.warning("Skipped invalid subscription records while loading")
        }
        return SubscriptionLoadResult(
            subscriptions: subscriptions,
            invalidRecordCount: invalidRecordCount
        )
    }

    func create(
        _ input: SubscriptionCreateInput,
        historyPolicy: SubscriptionCreationHistoryPolicy = .recordInitialPeriod,
        initialPayment: SubscriptionLinkedPaymentInput? = nil
    ) throws -> UUID {
        try commit {
            try validateAssociationGraph(
                updates: [(subscriptionID: input.id, plan: input.associations)],
                includingSubscriptionIDs: [input.id]
            )
            let period = historyPolicy == .recordInitialPeriod ? initialPeriod(for: input) : nil
            let payment = try initialPayment.map {
                try linkedPayment($0, subscriptionID: input.id, kind: .initial, period: period)
            }
            try sharingPersistence.set(input.sharing, subscriptionID: input.id, myMoney: input.money)
            try associationPersistence.setCurrent(
                input.associations,
                subscriptionID: input.id,
                accountLabel: input.accountLabel,
                managementURL: input.managementURL
            )
            modelContext.insert(SubscriptionRecord(input: input))
            if let period { try insertPeriod(period) }
            if let payment { modelContext.insert(SubscriptionPaymentRecord(input: payment)) }
            return input.id
        }
    }

    func create(
        _ inputs: [SubscriptionCreateInput],
        additionalPeriods: [SubscriptionPeriodCreateInput] = [],
        payments: [SubscriptionPaymentCreateInput] = [],
        recordsInitialPeriods: Bool = true
    ) throws {
        try commit {
            let subscriptionIDs = Set(inputs.map(\.id))
            try validateAssociationGraph(
                updates: inputs.map { (subscriptionID: $0.id, plan: $0.associations) },
                includingSubscriptionIDs: subscriptionIDs
            )
            var periodsByID: [UUID: SubscriptionPeriodCreateInput] = [:]
            periodsByID.reserveCapacity(additionalPeriods.count)
            for period in additionalPeriods {
                guard periodsByID.updateValue(period, forKey: period.id) == nil else {
                    throw StoreError.invalidPaymentPeriod
                }
            }
            for input in inputs {
                try sharingPersistence.set(
                    input.sharing,
                    subscriptionID: input.id,
                    myMoney: input.money
                )
                try associationPersistence.setCurrent(
                    input.associations,
                    subscriptionID: input.id,
                    accountLabel: input.accountLabel,
                    managementURL: input.managementURL
                )
                modelContext.insert(SubscriptionRecord(input: input))
                if recordsInitialPeriods, let period = initialPeriod(for: input) {
                    try insertPeriod(period)
                }
            }
            for period in additionalPeriods {
                guard subscriptionIDs.contains(period.subscriptionID) else {
                    throw StoreError.invalidPaymentPeriod
                }
                try insertPeriod(period)
            }
            for payment in payments {
                guard subscriptionIDs.contains(payment.subscriptionID) else {
                    throw StoreError.invalidPaymentPeriod
                }
                if let periodRecordID = payment.periodRecordID {
                    guard let period = periodsByID[periodRecordID],
                          period.subscriptionID == payment.subscriptionID else {
                        throw StoreError.invalidPaymentPeriod
                    }
                }
                try validate(payment)
                modelContext.insert(SubscriptionPaymentRecord(input: payment))
                try replacePaymentAttachments(
                    paymentID: payment.id,
                    references: payment.attachmentReferences
                )
            }
        }
    }


    func fetchPeriods(for subscriptionID: UUID) throws -> [SubscriptionPeriodDTO] {
        let loaded = try readPeriods(in: .subscription(subscriptionID))
        if loaded.result.items.isEmpty, let error = loaded.firstError { throw error }
        return loaded.result.items
    }

    func loadPeriods(for subscriptionID: UUID) throws -> SubscriptionHistoryLoadResult<SubscriptionPeriodDTO> {
        try readPeriods(in: .subscription(subscriptionID)).result
    }

    func loadPeriods(
        in scope: SubscriptionHistoryScope, hasPayment: Bool?
    ) throws -> SubscriptionHistoryLoadResult<SubscriptionPeriodDTO> {
        let result = try readPeriods(in: scope, sortBy: []).result
        guard let hasPayment, !result.items.isEmpty else { return result }

        // A payment's coverage snapshot can survive unlinking. Only the explicit link counts.
        struct Link: Hashable {
            let subscriptionID: UUID
            let periodID: UUID
        }
        var descriptor = FetchDescriptor<SubscriptionPaymentRecord>(predicate: #Predicate { $0.periodRecordID != nil })
        if case .subscription(let subscriptionID) = scope {
            descriptor.predicate = #Predicate { $0.subscriptionID == subscriptionID && $0.periodRecordID != nil }
        }
        descriptor.propertiesToFetch = [\.subscriptionID, \.periodRecordID]
        var links = Set<Link>()
        for payment in try modelContext.fetch(descriptor) {
            if let periodID = payment.periodRecordID {
                links.insert(Link(subscriptionID: payment.subscriptionID, periodID: periodID))
            }
        }
        return SubscriptionHistoryLoadResult(
            items: result.items.filter {
                links.contains(Link(subscriptionID: $0.subscriptionID, periodID: $0.id)) == hasPayment
            },
            invalidRecordIDs: result.invalidRecordIDs
        )
    }

    private func readPeriods(
        in scope: SubscriptionHistoryScope,
        sortBy: [SortDescriptor<SubscriptionPeriodRecord>] = [SortDescriptor(\.startDay), SortDescriptor(\.createdAt)]
    ) throws -> (result: SubscriptionHistoryLoadResult<SubscriptionPeriodDTO>, firstError: (any Error)?) {
        var descriptor = FetchDescriptor<SubscriptionPeriodRecord>(sortBy: sortBy)
        switch scope {
        case .all: break
        case .subscription(let id): descriptor.predicate = #Predicate { $0.subscriptionID == id }
        case .records(let ids): descriptor.predicate = #Predicate { ids.contains($0.id) }
        }
        let records = try modelContext.fetch(descriptor)
        let sharingResult = try sharingPersistence.loadPeriodPlans(for: records, scoped: descriptor.predicate != nil)
        return convertHistory(records) { record in
            try makePeriodDTO(record, sharing: sharingResult.plan(for: record))
        }
    }

    func fetchPayments(for subscriptionID: UUID) throws -> [SubscriptionPaymentDTO] {
        let loaded = try readPayments(in: .subscription(subscriptionID))
        if loaded.result.items.isEmpty, let error = loaded.firstError { throw error }
        return loaded.result.items
    }

    func loadPayments(for subscriptionID: UUID) throws -> SubscriptionHistoryLoadResult<SubscriptionPaymentDTO> {
        try readPayments(in: .subscription(subscriptionID)).result
    }

    func loadAllPayments() throws -> SubscriptionHistoryLoadResult<SubscriptionPaymentDTO> {
        try readPayments(in: .all).result
    }

    func loadPayments(in scope: SubscriptionHistoryScope) throws -> SubscriptionHistoryLoadResult<SubscriptionPaymentDTO> {
        try readPayments(in: scope, sortBy: []).result
    }

    func loadPaymentActivities() throws -> SubscriptionHistoryLoadResult<SubscriptionPaymentActivityDTO> {
        let descriptor = FetchDescriptor<SubscriptionPaymentRecord>(
            sortBy: [
                SortDescriptor(\.paymentDay, order: .reverse),
                SortDescriptor(\.createdAt, order: .reverse),
            ]
        )
        let records = try modelContext.fetch(descriptor)
        let currentAttachments = try modelContext.fetch(
            FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>()
        )
        let currentCounts = Dictionary(grouping: currentAttachments, by: \.paymentID)
            .mapValues(\.count)
        let legacyPaymentIDs = Set(try modelContext.fetch(
            FetchDescriptor<SubscriptionPaymentAttachmentRecord>()
        ).map(\.paymentID))
        return convertHistory(records) { record in
            SubscriptionPaymentActivityDTO(
                id: record.id,
                subscriptionID: record.subscriptionID,
                kind: try paymentKind(record),
                paymentDate: LocalDate(dayNumber: record.paymentDay),
                money: Money(minorUnits: record.amountMinor, currency: try paymentCurrency(record)),
                periodStart: record.periodStartDay.map(LocalDate.init(dayNumber:)),
                periodEnd: record.periodEndDay.map(LocalDate.init(dayNumber:)),
                note: record.note,
                attachmentCount: currentCounts[record.id] ?? (legacyPaymentIDs.contains(record.id) ? 1 : 0),
                createdAt: record.createdAt
            )
        }.result
    }

    private func readPayments(
        in scope: SubscriptionHistoryScope,
        sortBy: [SortDescriptor<SubscriptionPaymentRecord>] = [
            SortDescriptor(\.paymentDay, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)
        ]
    ) throws -> (result: SubscriptionHistoryLoadResult<SubscriptionPaymentDTO>, firstError: (any Error)?) {
        var descriptor = FetchDescriptor<SubscriptionPaymentRecord>(sortBy: sortBy)
        switch scope {
        case .all: break
        case .subscription(let id): descriptor.predicate = #Predicate { $0.subscriptionID == id }
        case .records(let ids): descriptor.predicate = #Predicate { ids.contains($0.id) }
        }
        let records = try modelContext.fetch(descriptor)
        let attachmentReferences = try paymentAttachmentReferencesByPaymentID(
            paymentIDs: descriptor.predicate == nil ? nil : records.map(\.id)
        )
        return convertHistory(records) { record in
            try makePaymentDTO(record, attachmentReferences: attachmentReferences[record.id] ?? [])
        }
    }

    // Lists report unreadable IDs. Detail views need the underlying error if no row survived.
    private func convertHistory<Record: Identifiable, Item: Sendable>(
        _ records: [Record], convert: (Record) throws -> Item
    ) -> (result: SubscriptionHistoryLoadResult<Item>, firstError: (any Error)?) where Record.ID == UUID {
        var items: [Item] = []
        items.reserveCapacity(records.count)
        var invalidIDs: Set<UUID> = []
        var firstError: (any Error)?
        for record in records {
            do {
                items.append(try convert(record))
            } catch {
                invalidIDs.insert(record.id)
                firstError = firstError ?? error
            }
        }
        if !invalidIDs.isEmpty {
            AppLog.persistence.warning("Skipped \(invalidIDs.count) invalid \(String(describing: Record.self), privacy: .public) records")
        }
        return (SubscriptionHistoryLoadResult(items: items, invalidRecordIDs: invalidIDs), firstError)
    }

    func fetchDetail(for subscriptionID: UUID) throws -> SubscriptionDetailSnapshot {
        var descriptor = FetchDescriptor<SubscriptionRecord>(
            predicate: #Predicate { $0.id == subscriptionID }
        )
        descriptor.fetchLimit = 1
        guard let record = try modelContext.fetch(descriptor).first else {
            throw StoreError.notFound
        }
        return try SubscriptionDetailSnapshot(
            subscription: makeDTO(record),
            periods: fetchPeriods(for: subscriptionID),
            payments: fetchPayments(for: subscriptionID)
        )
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

    func update(
        _ input: SubscriptionCreateInput,
        expectedRevision: Int64,
        historyPolicy: SubscriptionUpdateHistoryPolicy
    ) throws {
        try commit {
            let record = try fetchSubscription(id: input.id, expectedRevision: expectedRevision)
            try validateAssociationGraph(
                updates: [(subscriptionID: input.id, plan: input.associations)]
            )
            var coverage: SubscriptionCoverage?
            switch historyPolicy {
            case .currentOnly:
                if input.billingKind == .lifetime {
                    try insertLifetimePeriodIfNeeded(
                        for: input,
                        fallbackStart: LocalDate(record.createdAt)
                    )
                }
            case .appendPeriodRecord:
                guard let period = initialPeriod(for: input, source: .manual) else {
                    throw StoreError.incompletePeriodDates
                }
                coverage = try extendedCoverage(for: record, adding: period)
                try insertPeriod(period)
            }
            try sharingPersistence.set(input.sharing, subscriptionID: input.id, myMoney: input.money)
            try associationPersistence.setCurrent(
                input.associations,
                subscriptionID: input.id,
                accountLabel: input.accountLabel,
                managementURL: input.managementURL
            )
            record.apply(input)
            if let coverage { record.setCoverage(coverage) }
        }
    }

    func addPeriod(
        _ input: SubscriptionPeriodAddInput,
        payment: SubscriptionLinkedPaymentInput? = nil
    ) throws {
        try commit {
            let subscription = try fetchSubscription(
                id: input.period.subscriptionID,
                expectedRevision: input.expectedSubscriptionRevision
            )
            let payment = try payment.map {
                try linkedPayment(
                    $0,
                    subscriptionID: subscription.id,
                    kind: .manual,
                    period: input.period
                )
            }
            if let coverage = try extendedCoverage(for: subscription, adding: input.period) {
                subscription.setCoverage(coverage)
            }
            try insertPeriod(input.period)
            if let payment { modelContext.insert(SubscriptionPaymentRecord(input: payment)) }
            subscription.markHistoryChanged()
        }
    }

    func updatePeriod(_ input: SubscriptionPeriodUpdateInput) throws {
        try commit {
            let subscription = try fetchSubscription(
                id: input.original.subscriptionID,
                expectedRevision: input.expectedSubscriptionRevision
            )
            let period = try period(matching: input.original)
            let sharing: SubscriptionSharingPlan?
            switch input.sharingUpdate {
            case .preserve:
                sharing = input.original.sharing
            case .replace(let plan):
                sharing = plan
            }
            if let sharing {
                guard let money = input.money else {
                    throw StoreError.invalidStoredValue("period.money")
                }
                try sharing.validate(myMoney: money)
            }
            try sharingPersistence.set(
                sharing,
                subscriptionID: period.subscriptionID,
                periodID: period.id,
                myMoney: input.money
            )
            period.apply(input)
            subscription.markHistoryChanged()
        }
    }

    func deletePeriod(_ input: SubscriptionPeriodDeleteInput) throws {
        try commit {
            let subscription = try fetchSubscription(
                id: input.original.subscriptionID,
                expectedRevision: input.expectedSubscriptionRevision
            )
            let period = try period(matching: input.original)
            let periodID = period.id
            let linkedPayments = try modelContext.fetch(
                FetchDescriptor<SubscriptionPaymentRecord>(
                    predicate: #Predicate { $0.periodRecordID == periodID }
                )
            )
            for payment in linkedPayments {
                payment.periodRecordID = nil
                payment.revision += 1
                payment.updatedAt = .now
            }
            try sharingPersistence.set(nil, subscriptionID: period.subscriptionID, periodID: period.id, myMoney: input.original.money)
            modelContext.delete(period)
            subscription.markHistoryChanged()
        }
    }

    func addPayment(_ input: SubscriptionPaymentAddInput) throws {
        try commit {
            let subscription = try fetchSubscription(
                id: input.payment.subscriptionID,
                expectedRevision: input.expectedSubscriptionRevision
            )
            try validate(input.payment)
            try validatePeriodLink(
                input.payment.periodRecordID,
                subscriptionID: input.payment.subscriptionID
            )
            modelContext.insert(SubscriptionPaymentRecord(input: input.payment))
            try replacePaymentAttachments(
                paymentID: input.payment.id,
                references: input.payment.attachmentReferences
            )
            subscription.markHistoryChanged()
        }
    }

    func updatePayment(_ input: SubscriptionPaymentUpdateInput) throws {
        try commit {
            let subscription = try fetchSubscription(
                id: input.original.subscriptionID,
                expectedRevision: input.expectedSubscriptionRevision
            )
            try validate(
                kind: input.original.kind,
                paymentDate: input.paymentDate,
                money: input.money,
                periodStart: input.periodStart,
                periodEnd: input.periodEnd
            )
            try validatePeriodLink(
                input.periodRecordID,
                subscriptionID: input.original.subscriptionID
            )
            let payment = try payment(matching: input.original)
            payment.apply(input)
            try replacePaymentAttachments(
                paymentID: payment.id,
                references: input.attachmentReferences
            )
            subscription.markHistoryChanged()
        }
    }

    func deletePayment(_ input: SubscriptionPaymentDeleteInput) throws {
        try commit {
            let subscription = try fetchSubscription(
                id: input.original.subscriptionID,
                expectedRevision: input.expectedSubscriptionRevision
            )
            let payment = try payment(matching: input.original)
            try paymentAttachments(paymentID: payment.id).forEach(modelContext.delete)
            try legacyPaymentAttachments(paymentID: payment.id).forEach(modelContext.delete)
            modelContext.delete(payment)
            subscription.markHistoryChanged()
        }
    }

    func previewDeletion(_ targets: [SubscriptionMutationTarget]) throws -> SubscriptionDeletionPreview {
        let uniqueTargets = Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            .values
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard !uniqueTargets.isEmpty else {
            return SubscriptionDeletionPreview(
                targets: [],
                subscriptionCount: 0,
                periodCount: 0,
                paymentCount: 0
            )
        }
        let records = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
        let recordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for target in uniqueTargets {
            guard let record = recordsByID[target.id] else { throw StoreError.notFound }
            guard record.revision == target.expectedRevision else {
                throw StoreError.revisionConflict
            }
        }
        let targetIDs = Set(uniqueTargets.map(\.id))
        let periodCount = try modelContext.fetch(FetchDescriptor<SubscriptionPeriodRecord>())
            .count { targetIDs.contains($0.subscriptionID) }
        let paymentCount = try modelContext.fetch(FetchDescriptor<SubscriptionPaymentRecord>())
            .count { targetIDs.contains($0.subscriptionID) }
        return SubscriptionDeletionPreview(
            targets: uniqueTargets,
            subscriptionCount: uniqueTargets.count,
            periodCount: periodCount,
            paymentCount: paymentCount
        )
    }

    func delete(_ preview: SubscriptionDeletionPreview) throws -> SubscriptionDeletionResult {
        try commit {
            let records = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
            let recordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            let targetIDs = Set(preview.targets.map(\.id))
            var targets: [SubscriptionRecord] = []
            for target in preview.targets {
                guard let record = recordsByID[target.id] else { throw StoreError.notFound }
                guard record.revision == target.expectedRevision else {
                    throw StoreError.revisionConflict
                }
                targets.append(record)
            }
            let periods = try modelContext.fetch(FetchDescriptor<SubscriptionPeriodRecord>())
                .filter { targetIDs.contains($0.subscriptionID) }
            let payments = try modelContext.fetch(FetchDescriptor<SubscriptionPaymentRecord>())
                .filter { targetIDs.contains($0.subscriptionID) }
            let paymentIDs = Set(payments.map(\.id))
            let paymentAttachments = try modelContext.fetch(
                FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>()
            ).filter { paymentIDs.contains($0.paymentID) }
            let legacyPaymentAttachments = try modelContext.fetch(
                FetchDescriptor<SubscriptionPaymentAttachmentRecord>()
            ).filter { paymentIDs.contains($0.paymentID) }
            guard targets.count == preview.subscriptionCount,
                  periods.count == preview.periodCount,
                  payments.count == preview.paymentCount else {
                throw StoreError.revisionConflict
            }

            let candidateIconReferences = Set(targets.compactMap(\.iconURLString))
            let candidateAttachmentReferences = Set(
                paymentAttachments.map(\.reference)
            ).union(legacyPaymentAttachments.map(\.reference))
            for attachment in paymentAttachments { modelContext.delete(attachment) }
            for attachment in legacyPaymentAttachments { modelContext.delete(attachment) }
            for payment in payments { modelContext.delete(payment) }
            try sharingPersistence.delete(subscriptionIDs: targetIDs)
            try removeDeletedChildReferences(targetIDs)
            try associationPersistence.delete(subscriptionIDs: targetIDs)
            for period in periods { modelContext.delete(period) }
            for target in targets { modelContext.delete(target) }

            let remainingSubscriptionReferences = Set(
                records
                    .filter { !targetIDs.contains($0.id) }
                    .compactMap(\.iconURLString)
            )
            let templateReferences = Set(
                try modelContext.fetch(FetchDescriptor<ServiceTemplateRecord>())
                    .compactMap(\.iconURLString)
            )
            let remainingAttachmentReferences = Set(
                try modelContext.fetch(
                    FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>()
                )
                    .filter { !paymentIDs.contains($0.paymentID) }
                    .map(\.reference)
            ).union(
                try modelContext.fetch(
                    FetchDescriptor<SubscriptionPaymentAttachmentRecord>()
                )
                    .filter { !paymentIDs.contains($0.paymentID) }
                    .map(\.reference)
            )
            return SubscriptionDeletionResult(
                deletedSubscriptionCount: targets.count,
                deletedPeriodCount: periods.count,
                deletedPaymentCount: payments.count,
                unreferencedIconReferences: StoredIconReference.normalized(candidateIconReferences)
                    .subtracting(StoredIconReference.normalized(remainingSubscriptionReferences))
                    .subtracting(StoredIconReference.normalized(templateReferences)),
                unreferencedPaymentAttachmentReferences: candidateAttachmentReferences
                    .subtracting(remainingAttachmentReferences)
            )
        }
    }

    private func removeDeletedChildReferences(_ deletedIDs: Set<UUID>) throws {
        let recordsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<SubscriptionRecord>()).map { ($0.id, $0) }
        )
        let current = try associationPersistence.loadCurrentPlans()
        for (parentID, plan) in current.plansBySubscriptionID {
            let childIDs = plan.childSubscriptionIDs.filter { !deletedIDs.contains($0) }
            guard childIDs.count != plan.childSubscriptionIDs.count else { continue }
            let updated = childIDs.isEmpty
                ? nil
                : try SubscriptionAssociationPlan(childSubscriptionIDs: childIDs)
            try associationPersistence.setCurrent(
                updated,
                subscriptionID: parentID,
                accountLabel: current.accountLabelsBySubscriptionID[parentID],
                managementURL: current.managementURLsBySubscriptionID[parentID]
            )
            recordsByID[parentID]?.markHistoryChanged()
        }
    }

    func setManagementState(
        _ state: ManagementState,
        for targets: [SubscriptionMutationTarget]
    ) throws {
        try commit {
            let uniqueTargets = Dictionary(
                targets.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            ).values
            let records = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
            let recordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            for target in uniqueTargets {
                guard let record = recordsByID[target.id] else { throw StoreError.notFound }
                guard record.revision == target.expectedRevision else {
                    throw StoreError.revisionConflict
                }
                record.setManagementState(state)
            }
        }
    }

    func confirmAutomaticRenewal(
        _ request: SubscriptionRenewalRequest,
        referenceDate: LocalDate = .today
    ) throws -> SubscriptionRenewalPreview {
        try commit {
            let record = try fetchSubscription(
                id: request.subscriptionID,
                expectedRevision: request.expectedRevision
            )
            guard record.expiryDay == request.expectedExpiry.dayNumber else {
                throw StoreError.revisionConflict
            }

            let preview = try SubscriptionRenewalRule.preview(
                subscription: makeDTO(record),
                referenceDate: referenceDate,
                cycleMonths: request.cycleMonths,
                money: request.quotedMoney
            )
            if let expectedStart = request.expectedNextStart, expectedStart != preview.nextStart {
                throw StoreError.revisionConflict
            }
            guard request.quotedMoney.minorUnits >= 0 else {
                throw StoreError.invalidPaymentAmount
            }
            let period = SubscriptionPeriodCreateInput(
                id: UUID(),
                subscriptionID: record.id,
                billingKind: .recurring,
                cycleMonths: preview.cycleMonths,
                start: preview.nextStart,
                end: preview.nextExpiry,
                money: preview.money,
                sharing: preview.sharing,
                source: .renewal
            )
            guard let coverage = try extendedCoverage(for: record, adding: period)
                ?? SubscriptionCoverage(start: preview.nextStart, end: preview.nextExpiry) else {
                throw SubscriptionRenewalRule.RuleError.invalidDate
            }
            try insertPeriod(period)
            let payment = SubscriptionPaymentCreateInput(
                id: UUID(),
                subscriptionID: record.id,
                periodRecordID: period.id,
                kind: .renewal,
                paymentDate: request.paymentDate,
                money: request.paymentMoney,
                periodStart: preview.nextStart,
                periodEnd: preview.nextExpiry,
                note: request.paymentNote,
                attachmentReferences: []
            )
            try validate(payment)
            modelContext.insert(SubscriptionPaymentRecord(input: payment))
            record.setCoverage(coverage)
            record.markHistoryChanged()
            return preview
        }
    }

    func markAutomaticRenewalNotRenewed(
        _ request: SubscriptionNonRenewalRequest,
        referenceDate: LocalDate = .today
    ) throws {
        try commit {
            let record = try fetchSubscription(
                id: request.subscriptionID,
                expectedRevision: request.expectedRevision
            )
            guard record.expiryDay == request.expectedExpiry.dayNumber else {
                throw StoreError.revisionConflict
            }
            let subscription = try makeDTO(record)
            guard subscription.automaticallyRenews else { throw SubscriptionRenewalRule.RuleError.unavailable }
            _ = try SubscriptionRenewalRule.preview(
                subscription: subscription,
                referenceDate: referenceDate
            )

            record.applyNonRenewal()
        }
    }

    /// Completes the lifetime-history invariant for data created before the
    /// app began materializing a bounded lifetime period automatically.
    func backfillLifetimePeriods() throws -> Int {
        do {
            let subscriptions = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
            let periods = try modelContext.fetch(FetchDescriptor<SubscriptionPeriodRecord>())
            let lifetimePeriods = periods.filter {
                $0.billingKindRaw == BillingKind.lifetime.rawValue
            }
            var subscriptionIDsWithLifetimePeriod = Set(lifetimePeriods.map(\.subscriptionID))
            var changedCount = 0

            for period in lifetimePeriods where period.endDay == nil {
                period.endDay = LocalDate.defaultLifetimeHistoryEnd.dayNumber
                changedCount += 1
            }

            for subscription in subscriptions where
                subscription.billingKindRaw == BillingKind.lifetime.rawValue
                    && !subscriptionIDsWithLifetimePeriod.contains(subscription.id) {
                guard let currency = CurrencyCode(rawValue: subscription.currencyCode),
                      currency.scale == subscription.currencyScale else {
                    AppLog.persistence.warning(
                        "Skipped lifetime history backfill for a subscription with invalid currency metadata"
                    )
                    continue
                }
                let period = SubscriptionPeriodCreateInput(
                    id: UUID(),
                    subscriptionID: subscription.id,
                    billingKind: .lifetime,
                    cycleMonths: nil,
                    start: subscription.periodStartDay.map(LocalDate.init(dayNumber:))
                        ?? LocalDate(subscription.createdAt),
                    end: .defaultLifetimeHistoryEnd,
                    money: Money(
                        minorUnits: subscription.periodAmountMinor,
                        currency: currency
                    ),
                    source: .initial
                )
                try insertPeriod(period)
                subscriptionIDsWithLifetimePeriod.insert(subscription.id)
                changedCount += 1
            }

            if changedCount > 0 {
                try DatasetRevisionPersistence.increment(in: modelContext)
                try modelContext.save()
            }
            return changedCount
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func commit<Value>(_ changes: () throws -> Value) throws -> Value {
        do {
            let value = try changes()
            try DatasetRevisionPersistence.increment(in: modelContext)
            try modelContext.save()
            return value
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func fetchSubscription(
        id: UUID,
        expectedRevision: Int64
    ) throws -> SubscriptionRecord {
        let subscriptionID = id
        var descriptor = FetchDescriptor<SubscriptionRecord>(
            predicate: #Predicate { $0.id == subscriptionID }
        )
        descriptor.fetchLimit = 1
        guard let record = try modelContext.fetch(descriptor).first else {
            throw StoreError.notFound
        }
        guard record.revision == expectedRevision else {
            throw StoreError.revisionConflict
        }
        return record
    }

    private func period(
        matching original: SubscriptionPeriodDTO
    ) throws -> SubscriptionPeriodRecord {
        let periodID = original.id
        let subscriptionID = original.subscriptionID
        var descriptor = FetchDescriptor<SubscriptionPeriodRecord>(
            predicate: #Predicate {
                $0.id == periodID && $0.subscriptionID == subscriptionID
            }
        )
        descriptor.fetchLimit = 1
        guard let record = try modelContext.fetch(descriptor).first else {
            throw StoreError.periodNotFound
        }
        guard record.revision == original.revision else {
            throw StoreError.revisionConflict
        }
        return record
    }

    private func payment(
        matching original: SubscriptionPaymentDTO
    ) throws -> SubscriptionPaymentRecord {
        let paymentID = original.id
        let subscriptionID = original.subscriptionID
        var descriptor = FetchDescriptor<SubscriptionPaymentRecord>(
            predicate: #Predicate {
                $0.id == paymentID && $0.subscriptionID == subscriptionID
            }
        )
        descriptor.fetchLimit = 1
        guard let record = try modelContext.fetch(descriptor).first else {
            throw StoreError.paymentNotFound
        }
        let attachmentReferences = try paymentAttachmentReferencesByPaymentID(
            paymentIDs: [record.id]
        )[record.id] ?? []
        guard try makePaymentDTO(
            record,
            attachmentReferences: attachmentReferences
        ) == original else {
            throw StoreError.revisionConflict
        }
        return record
    }

    private func validatePeriodLink(
        _ periodRecordID: UUID?,
        subscriptionID: UUID
    ) throws {
        guard let periodRecordID else { return }
        var descriptor = FetchDescriptor<SubscriptionPeriodRecord>(
            predicate: #Predicate {
                $0.id == periodRecordID && $0.subscriptionID == subscriptionID
            }
        )
        descriptor.fetchLimit = 1
        guard try modelContext.fetch(descriptor).first != nil else {
            throw StoreError.invalidPaymentPeriod
        }
    }

    private func linkedPayment(
        _ input: SubscriptionLinkedPaymentInput,
        subscriptionID: UUID,
        kind: SubscriptionPaymentKind,
        period: SubscriptionPeriodCreateInput?
    ) throws -> SubscriptionPaymentCreateInput {
        let payment = SubscriptionPaymentCreateInput(
            id: UUID(),
            subscriptionID: subscriptionID,
            periodRecordID: period?.id,
            kind: kind,
            paymentDate: input.paymentDate,
            money: input.money,
            periodStart: period?.start,
            periodEnd: period?.end,
            note: input.note,
            attachmentReferences: []
        )
        try validate(payment)
        return payment
    }

    private func validate(_ input: SubscriptionPaymentCreateInput) throws {
        try validate(
            kind: input.kind,
            paymentDate: input.paymentDate,
            money: input.money,
            periodStart: input.periodStart,
            periodEnd: input.periodEnd
        )
    }

    private func validate(
        kind: SubscriptionPaymentKind,
        paymentDate: LocalDate,
        money: Money,
        periodStart: LocalDate?,
        periodEnd: LocalDate?
    ) throws {
        guard paymentDate <= .today else { throw StoreError.invalidPaymentDate }
        guard money.minorUnits >= 0 else { throw StoreError.invalidPaymentAmount }
        guard (periodStart == nil) == (periodEnd == nil) else {
            throw StoreError.invalidPaymentPeriod
        }
        if kind == .renewal, periodStart == nil {
            throw StoreError.invalidPaymentPeriod
        }
        if let periodStart, let periodEnd, periodStart > periodEnd {
            throw StoreError.invalidPaymentPeriod
        }
    }

    private func makeDTO(
        _ record: SubscriptionRecord,
        sharingPlans: [String: SubscriptionSharingPlan]? = nil,
        associations: [UUID: SubscriptionAssociationPlan]? = nil,
        accountLabels: [UUID: String]? = nil,
        managementURLs: [UUID: SubscriptionManagementURL]? = nil
    ) throws -> SubscriptionDTO {
        let sharing: SubscriptionSharingPlan?
        if let sharingPlans {
            sharing = sharingPlans[SubscriptionSharingRecord.key(subscriptionID: record.id)]
        } else {
            sharing = try sharingPersistence.plan(subscriptionID: record.id)
        }
        let currentAssociation: SubscriptionAssociationPlan?
        let accountLabel: String?
        let managementURL: SubscriptionManagementURL?
        if let associations, let accountLabels, let managementURLs {
            currentAssociation = associations[record.id]
            accountLabel = accountLabels[record.id]
            managementURL = managementURLs[record.id]
        } else {
            let loaded = try associationPersistence.loadCurrentPlans()
            guard !loaded.invalidSubscriptionIDs.contains(record.id) else {
                throw SubscriptionAssociationError.invalidAssociation
            }
            currentAssociation = loaded.plansBySubscriptionID[record.id]
            accountLabel = loaded.accountLabelsBySubscriptionID[record.id]
            managementURL = loaded.managementURLsBySubscriptionID[record.id]
        }

        guard let category = ServiceCategory(rawValue: record.categoryRaw) else {
            throw StoreError.invalidStoredValue("categoryRaw")
        }
        guard let managementState = ManagementState(rawValue: record.managementStateRaw) else {
            throw StoreError.invalidStoredValue("managementStateRaw")
        }
        guard let billingKind = BillingKind(rawValue: record.billingKindRaw) else {
            throw StoreError.invalidStoredValue("billingKindRaw")
        }
        guard let currency = CurrencyCode(rawValue: record.currencyCode),
              currency.scale == record.currencyScale else {
            throw StoreError.invalidStoredValue("currencyCode")
        }

        try sharing?.validate(myMoney: Money(minorUnits: record.periodAmountMinor, currency: currency))
        return SubscriptionDTO(
            id: record.id,
            name: record.name,
            symbolName: record.symbolName,
            iconResourceName: record.iconResourceName,
            iconURLString: record.iconURLString,
            category: category,
            managementState: managementState,
            billingKind: billingKind,
            periodStart: record.periodStartDay.map(LocalDate.init(dayNumber:)),
            expiry: record.expiryDay.map(LocalDate.init(dayNumber:)),
            cycleMonths: record.cycleMonths,
            money: Money(minorUnits: record.periodAmountMinor, currency: currency),
            accountLabel: accountLabel,
            managementURL: managementURL,
            associations: currentAssociation,
            sharing: sharing,
            note: record.note,
            reminderEnabled: record.reminderEnabled,
            reminderAdvanceDays: SubscriptionNotificationSchedule.advanceDays(
                from: record.reminderAdvanceDaysRaw
            ),
            reminderMinuteOfDay: record.reminderMinuteOfDay,
            automaticallyRenews: record.automaticallyRenews,
            revision: record.revision,
            createdAt: record.createdAt,
            updatedAt: record.updatedAt
        )
    }

    private func makePeriodDTO(
        _ record: SubscriptionPeriodRecord,
        sharing: SubscriptionSharingPlan?
    ) throws -> SubscriptionPeriodDTO {
        guard let billingKind = BillingKind(rawValue: record.billingKindRaw) else {
            throw StoreError.invalidStoredValue("period.billingKindRaw")
        }
        let money: Money?
        switch (record.amountMinor, record.currencyCode, record.currencyScale) {
        case (nil, nil, nil):
            money = nil
        case (.some(let amountMinor), .some(let currencyCode), .some(let currencyScale)):
            guard let currency = CurrencyCode(rawValue: currencyCode),
                  currency.scale == currencyScale else {
                throw StoreError.invalidStoredValue("period.currencyCode")
            }
            money = Money(minorUnits: amountMinor, currency: currency)
        default:
            throw StoreError.invalidStoredValue("period.money")
        }
        guard let source = SubscriptionPeriodSource(rawValue: record.sourceRaw) else {
            throw StoreError.invalidStoredValue("period.sourceRaw")
        }
        if let sharing {
            guard let money else { throw StoreError.invalidStoredValue("period.money") }
            try sharing.validate(myMoney: money)
        }
        return SubscriptionPeriodDTO(
            id: record.id,
            subscriptionID: record.subscriptionID,
            billingKind: billingKind,
            cycleMonths: record.cycleMonths,
            start: LocalDate(dayNumber: record.startDay),
            end: record.endDay.map(LocalDate.init(dayNumber:)),
            money: money,
            sharing: sharing,
            note: record.note,
            source: source,
            revision: record.revision,
            createdAt: record.createdAt,
            updatedAt: record.updatedAt == .distantPast ? record.createdAt : record.updatedAt
        )
    }

    private func paymentKind(
        _ record: SubscriptionPaymentRecord
    ) throws -> SubscriptionPaymentKind {
        guard let kind = SubscriptionPaymentKind(rawValue: record.kindRaw) else {
            throw StoreError.invalidStoredValue("payment.kindRaw")
        }
        return kind
    }

    private func paymentCurrency(
        _ record: SubscriptionPaymentRecord
    ) throws -> CurrencyCode {
        guard let currency = CurrencyCode(rawValue: record.currencyCode),
              currency.scale == record.currencyScale else {
            throw StoreError.invalidStoredValue("payment.currencyCode")
        }
        return currency
    }

    private func makePaymentDTO(
        _ record: SubscriptionPaymentRecord,
        attachmentReferences: [String]
    ) throws -> SubscriptionPaymentDTO {
        let kind = try paymentKind(record)
        let currency = try paymentCurrency(record)
        guard attachmentReferences.allSatisfy(PaymentAttachmentReference.isValid),
              PaymentAttachmentReference.removingDuplicates(attachmentReferences)
                == attachmentReferences else {
            throw StoreError.invalidStoredValue("payment.attachmentReferences")
        }
        return SubscriptionPaymentDTO(
            id: record.id,
            subscriptionID: record.subscriptionID,
            periodRecordID: record.periodRecordID,
            kind: kind,
            paymentDate: LocalDate(dayNumber: record.paymentDay),
            money: Money(minorUnits: record.amountMinor, currency: currency),
            periodStart: record.periodStartDay.map(LocalDate.init(dayNumber:)),
            periodEnd: record.periodEndDay.map(LocalDate.init(dayNumber:)),
            note: record.note,
            attachmentReferences: attachmentReferences,
            revision: record.revision,
            createdAt: record.createdAt,
            updatedAt: record.updatedAt
        )
    }

    private func paymentAttachmentReferencesByPaymentID(
        paymentIDs: [UUID]?
    ) throws -> [UUID: [String]] {
        var currentDescriptor = FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>()
        var legacyDescriptor = FetchDescriptor<SubscriptionPaymentAttachmentRecord>()
        if let paymentIDs {
            guard !paymentIDs.isEmpty else { return [:] }
            currentDescriptor.predicate = #Predicate { paymentIDs.contains($0.paymentID) }
            legacyDescriptor.predicate = #Predicate { paymentIDs.contains($0.paymentID) }
        }
        let current = Dictionary(grouping: try modelContext.fetch(currentDescriptor), by: \.paymentID).mapValues { records in
            records.sorted {
                ($0.sortOrder, $0.id.uuidString) < ($1.sortOrder, $1.id.uuidString)
            }.map(\.reference)
        }
        let legacy = try modelContext.fetch(legacyDescriptor)
        return legacy.reduce(into: current) { result, record in
            if result[record.paymentID] == nil {
                result[record.paymentID] = [record.reference]
            }
        }
    }

    private func paymentAttachments(
        paymentID: UUID
    ) throws -> [SubscriptionPaymentAttachmentItemRecord] {
        let descriptor = FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>(
            predicate: #Predicate { $0.paymentID == paymentID }
        )
        return try modelContext.fetch(descriptor)
    }

    private func legacyPaymentAttachments(
        paymentID: UUID
    ) throws -> [SubscriptionPaymentAttachmentRecord] {
        let descriptor = FetchDescriptor<SubscriptionPaymentAttachmentRecord>(
            predicate: #Predicate { $0.paymentID == paymentID }
        )
        return try modelContext.fetch(descriptor)
    }

    private func replacePaymentAttachments(
        paymentID: UUID,
        references: [String]
    ) throws {
        let references = PaymentAttachmentReference.removingDuplicates(references)
        guard references.allSatisfy(PaymentAttachmentReference.isValid) else {
            throw StoreError.invalidStoredValue("payment.attachmentReferences")
        }
        try paymentAttachments(paymentID: paymentID).forEach(modelContext.delete)
        try legacyPaymentAttachments(paymentID: paymentID).forEach(modelContext.delete)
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

    private func insertPeriod(_ input: SubscriptionPeriodCreateInput) throws {
        if let sharing = input.sharing {
            guard let money = input.money else {
                throw StoreError.invalidStoredValue("period.money")
            }
            try sharingPersistence.set(
                sharing,
                subscriptionID: input.subscriptionID,
                periodID: input.id,
                myMoney: money
            )
        } else if let money = input.money {
            try sharingPersistence.set(
                nil,
                subscriptionID: input.subscriptionID,
                periodID: input.id,
                myMoney: money
            )
        }
        modelContext.insert(SubscriptionPeriodRecord(input: input))
    }

    private func initialPeriod(
        for input: SubscriptionCreateInput,
        fallbackStart: LocalDate = .today,
        source: SubscriptionPeriodSource = .initial
    ) -> SubscriptionPeriodCreateInput? {
        switch input.billingKind {
        case .recurring:
            guard let start = input.periodStart, let expiry = input.expiry else { return nil }
            return SubscriptionPeriodCreateInput(
                id: UUID(),
                subscriptionID: input.id,
                billingKind: .recurring,
                cycleMonths: input.cycleMonths,
                start: start,
                end: expiry,
                money: input.money,
                sharing: input.sharing,
                source: source
            )
        case .lifetime:
            return SubscriptionPeriodCreateInput(
                id: UUID(),
                subscriptionID: input.id,
                billingKind: .lifetime,
                cycleMonths: nil,
                start: input.periodStart ?? fallbackStart,
                end: .defaultLifetimeHistoryEnd,
                money: input.money,
                sharing: input.sharing,
                source: source
            )
        }
    }

    private func insertLifetimePeriodIfNeeded(
        for input: SubscriptionCreateInput,
        fallbackStart: LocalDate
    ) throws {
        let subscriptionID = input.id
        let lifetimeRawValue = BillingKind.lifetime.rawValue
        var descriptor = FetchDescriptor<SubscriptionPeriodRecord>(
            predicate: #Predicate {
                $0.subscriptionID == subscriptionID
                    && $0.billingKindRaw == lifetimeRawValue
            }
        )
        descriptor.fetchLimit = 1
        guard try modelContext.fetch(descriptor).isEmpty else {
            return
        }
        guard let period = initialPeriod(
            for: input,
            fallbackStart: fallbackStart,
            source: .manual
        ) else { return }
        try insertPeriod(period)
    }

    private func validateAssociationGraph(
        updates: [(subscriptionID: UUID, plan: SubscriptionAssociationPlan?)],
        includingSubscriptionIDs: Set<UUID> = []
    ) throws {
        let updateIDs = updates.map(\.subscriptionID)
        guard Set(updateIDs).count == updateIDs.count else {
            throw SubscriptionAssociationError.invalidAssociation
        }
        let records = try modelContext.fetch(FetchDescriptor<SubscriptionRecord>())
        let current = try associationPersistence.loadCurrentPlans()
        let knownSubscriptionIDs = Set(records.map(\.id)).union(includingSubscriptionIDs)
        guard current.invalidSubscriptionIDs.isEmpty,
              current.recordSubscriptionIDs.isSubset(of: knownSubscriptionIDs) else {
            throw SubscriptionAssociationError.invalidAssociation
        }
        var plans = current.plansBySubscriptionID
        for update in updates {
            if let plan = update.plan {
                plans[update.subscriptionID] = plan
            } else {
                plans.removeValue(forKey: update.subscriptionID)
            }
        }
        try SubscriptionAssociationGraph.validate(
            plansByParentID: plans,
            knownSubscriptionIDs: knownSubscriptionIDs
        )
    }
}
