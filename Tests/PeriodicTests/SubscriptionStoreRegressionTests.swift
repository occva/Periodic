import Foundation
import SwiftData
import Testing
@testable import Periodic

@MainActor
struct SubscriptionStoreRegressionTests {
    @Test(arguments: [false, true])
    func periodLoadsReportCorruptionWithoutHidingValidSiblings(includesValidRecords: Bool) async throws {
        let fixture = try makeFixture()
        let subscriptionID = UUID()
        let context = fixture.container.mainContext
        let invalid = SubscriptionPeriodRecord(input: makePeriod(subscriptionID: subscriptionID))
        invalid.sourceRaw = "invalid-source"
        let invalidSharing = makePeriod(subscriptionID: subscriptionID, startDay: 20_030)
        context.insert(invalid)
        context.insert(SubscriptionPeriodRecord(input: invalidSharing))
        context.insert(SubscriptionSharingRecord(
            subscriptionID: subscriptionID, periodID: invalidSharing.id, planData: Data("invalid".utf8)
        ))
        // Neither an orphan nor an invalid current plan is a corrupt period row.
        context.insert(SubscriptionSharingRecord(
            subscriptionID: subscriptionID, periodID: UUID(), planData: Data("orphan".utf8)
        ))
        context.insert(SubscriptionSharingRecord(
            subscriptionID: subscriptionID, periodID: nil, planData: Data("invalid current".utf8)
        ))
        let earlier = makePeriod(subscriptionID: subscriptionID, startDay: 20_060)
        let later = makePeriod(subscriptionID: subscriptionID, startDay: 20_090)
        let plan = sharingPlan()
        if includesValidRecords {
            context.insert(SubscriptionPeriodRecord(input: later))
            context.insert(SubscriptionPeriodRecord(input: earlier))
            context.insert(SubscriptionSharingRecord(
                subscriptionID: subscriptionID, periodID: earlier.id,
                planData: try JSONEncoder().encode(plan)
            ))
        }
        let unrelated = SubscriptionPeriodRecord(input: makePeriod(subscriptionID: UUID()))
        unrelated.sourceRaw = "invalid-source"
        context.insert(unrelated)
        try context.save()
        let before = try persistedState(fixture.container)

        let loaded = try await fixture.store.loadPeriods(for: subscriptionID)

        #expect(loaded.invalidRecordIDs == [invalid.id, invalidSharing.id])
        #expect(loaded.invalidRecordCount == 2)
        #expect(loaded.items.map(\.id) == (includesValidRecords ? [earlier.id, later.id] : []))
        if includesValidRecords {
            #expect(loaded.items.first?.sharing == plan)
            #expect(try await fixture.store.fetchPeriods(for: subscriptionID) == loaded.items)
        } else {
            await #expect(throws: (any Error).self) {
                try await fixture.store.fetchPeriods(for: subscriptionID)
            }
        }
        #expect(try persistedState(fixture.container) == before)
    }

    @Test func periodSnapshotMustBelongToBothPeriodAndSubscription() async throws {
        let fixture = try makeFixture()
        let context = fixture.container.mainContext
        let owner = UUID()
        let other = UUID()
        let damaged = makePeriod(subscriptionID: owner)
        let missingID = makePeriod(subscriptionID: owner, startDay: 20_050)
        context.insert(SubscriptionPeriodRecord(input: missingID))
        let snapshot = SubscriptionSharingRecord(subscriptionID: owner, periodID: nil, planData: Data())
        snapshot.ownerKey = "period:" + missingID.id.uuidString.lowercased()
        context.insert(snapshot)
        let valid = makePeriod(subscriptionID: owner, startDay: 20_100)
        let plan = sharingPlan()
        for period in [damaged, valid] {
            context.insert(SubscriptionPeriodRecord(input: period))
            context.insert(SubscriptionSharingRecord(
                subscriptionID: period.id == damaged.id ? other : owner,
                periodID: period.id, planData: try JSONEncoder().encode(plan)
            ))
        }
        try context.save()
        for scope in [SubscriptionHistoryScope.all, .subscription(owner), .records([valid.id, damaged.id, missingID.id])] {
            let page = try await fixture.store.loadPeriods(in: scope, hasPayment: nil)
            #expect(page.invalidRecordIDs == [damaged.id, missingID.id])
            #expect(page.items.map(\.id) == [valid.id])
            #expect(page.items.first?.sharing == plan)
        }
        let unrelated = try await fixture.store.loadPeriods(for: other)
        #expect(unrelated.items.isEmpty && unrelated.invalidRecordCount == 0)
    }

    @Test(arguments: [false, true])
    func paymentLoadsReportCorruptionAndPreserveOrderingAndAttachments(includesValidRecords: Bool) async throws {
        let fixture = try makeFixture()
        let subscriptionID = UUID()
        let context = fixture.container.mainContext
        let invalid = SubscriptionPaymentRecord(input: makePayment(subscriptionID: subscriptionID))
        invalid.kindRaw = "invalid-kind"
        let invalidAttachment = makePayment(subscriptionID: subscriptionID)
        context.insert(invalid)
        context.insert(SubscriptionPaymentRecord(input: invalidAttachment))
        context.insert(SubscriptionPaymentAttachmentItemRecord(
            paymentID: invalidAttachment.id, reference: "invalid-reference", sortOrder: 0
        ))
        let earlier = makePayment(subscriptionID: subscriptionID, paymentDay: 20_001)
        let later = makePayment(subscriptionID: subscriptionID, paymentDay: 20_002)
        let reference = PaymentAttachmentReference.make(contentHash: String(repeating: "a", count: 64))
        if includesValidRecords {
            context.insert(SubscriptionPaymentRecord(input: earlier))
            context.insert(SubscriptionPaymentRecord(input: later))
            context.insert(SubscriptionPaymentAttachmentItemRecord(
                paymentID: later.id, reference: reference, sortOrder: 0
            ))
        }
        let unrelated = SubscriptionPaymentRecord(input: makePayment(subscriptionID: UUID()))
        unrelated.currencyCode = "INVALID"
        context.insert(unrelated)
        try context.save()
        let before = try persistedState(fixture.container)

        let loaded = try await fixture.store.loadPayments(for: subscriptionID)

        #expect(loaded.invalidRecordIDs == [invalid.id, invalidAttachment.id])
        #expect(loaded.invalidRecordCount == 2)
        #expect(loaded.items.map(\.id) == (includesValidRecords ? [later.id, earlier.id] : []))
        if includesValidRecords {
            #expect(loaded.items.first?.attachmentReferences == [reference])
            #expect(try await fixture.store.fetchPayments(for: subscriptionID) == loaded.items)
        } else {
            await #expect(throws: (any Error).self) {
                try await fixture.store.fetchPayments(for: subscriptionID)
            }
        }
        #expect(try persistedState(fixture.container) == before)
    }

    @Test func emptyHistoryIsNotCorruption() async throws {
        let fixture = try makeFixture()
        let subscriptionID = UUID()
        let periods = try await fixture.store.loadPeriods(for: subscriptionID)
        let payments = try await fixture.store.loadPayments(for: subscriptionID)
        #expect(periods.items.isEmpty)
        #expect(periods.invalidRecordIDs.isEmpty)
        #expect(periods.invalidRecordCount == 0)
        #expect(payments.items.isEmpty)
        #expect(payments.invalidRecordIDs.isEmpty)
        #expect(payments.invalidRecordCount == 0)
        #expect(try await fixture.store.fetchPeriods(for: subscriptionID).isEmpty)
        #expect(try await fixture.store.fetchPayments(for: subscriptionID).isEmpty)
    }

    @Test(arguments: [BillingKind.recurring, .lifetime])
    func creationCapturesStoreOwnedInitialPaymentAndCoverage(billingKind: BillingKind) async throws {
        let fixture = try makeFixture()
        let input = makeSubscription(billingKind: billingKind, sharing: sharingPlan())
        let before = try persistedState(fixture.container)
        let actualMoney = Money(minorUnits: 777, currency: .usd)

        let id = try await fixture.store.create(input, initialPayment: .init(
            paymentDate: .today, money: actualMoney, note: "Actual initial payment"
        ))

        let detail = try await fixture.store.fetchDetail(for: id)
        let period = try #require(detail.periods.first)
        let payment = try #require(detail.payments.first)
        #expect(id == input.id)
        #expect(detail.subscription.revision == 1)
        #expect(detail.subscription.money == input.money)
        #expect(detail.periods.count == 1)
        #expect(period.money == input.money)
        #expect(period.sharing == input.sharing)
        #expect(detail.payments.count == 1)
        #expect(payment.id != period.id)
        #expect(payment.subscriptionID == id)
        #expect(payment.kind == .initial)
        #expect(payment.periodRecordID == period.id)
        #expect(payment.periodStart == period.start)
        #expect(payment.periodEnd == period.end)
        #expect(payment.paymentDate == .today)
        #expect(payment.money == actualMoney)
        #expect(payment.note == "Actual initial payment")
        #expect(payment.attachmentReferences.isEmpty)
        #expect(try persistedState(fixture.container).datasetRevision == before.datasetRevision + 1)
    }

    @Test(arguments: [false, true])
    func initialPaymentHasNoCoverageWhenNoInitialPeriodIsCreated(skipsHistory: Bool) async throws {
        let fixture = try makeFixture()
        let input = makeSubscription(hasDates: skipsHistory)
        _ = try await fixture.store.create(
            input,
            historyPolicy: skipsHistory ? .skipInitialPeriod : .recordInitialPeriod,
            initialPayment: .init(paymentDate: .today, money: input.money, note: "Unlinked")
        )

        let detail = try await fixture.store.fetchDetail(for: input.id)
        let payment = try #require(detail.payments.first)
        #expect(detail.periods.isEmpty)
        #expect(detail.payments.count == 1)
        #expect(payment.kind == .initial)
        #expect(payment.periodRecordID == nil)
        #expect(payment.periodStart == nil)
        #expect(payment.periodEnd == nil)
        #expect(detail.subscription.revision == 1)
    }

    @Test func failedCreationRollsBackSubscriptionPeriodSharingAndPayment() async throws {
        let fixture = try makeFixture()
        let input = makeSubscription(sharing: sharingPlan())
        let before = try persistedState(fixture.container)
        let payment = SubscriptionLinkedPaymentInput(paymentDate: .today, money: input.money, note: "Initial")

        // The dataset guard runs at commit, after all composite rows have been staged.
        await #expect(throws: DatasetRevisionPersistence.WriteError.self) {
            try await DatasetRevisionPersistence.$expectedWriteRevision.withValue(before.datasetRevision + 1) {
                try await fixture.store.create(input, initialPayment: payment)
            }
        }

        #expect(try persistedState(fixture.container) == before)
        #expect(try await fixture.store.fetchAll().isEmpty)
        #expect(try await fixture.store.loadPeriods(for: input.id).items.isEmpty)
        #expect(try await fixture.store.loadPayments(for: input.id).items.isEmpty)
        _ = try await fixture.store.create(input, initialPayment: payment)
        let detail = try await fixture.store.fetchDetail(for: input.id)
        #expect(detail.periods.count == 1)
        #expect(detail.payments.count == 1)
        #expect(try persistedState(fixture.container).datasetRevision == before.datasetRevision + 1)
    }

    @Test func addingPeriodWithPaymentRollsBackThenCommitsExactlyOnce() async throws {
        let fixture = try makeFixture()
        let input = makeSubscription(sharing: sharingPlan())
        _ = try await fixture.store.create(input, initialPayment: .init(
            paymentDate: .today, money: input.money, note: "Existing"
        ))
        let original = try await fixture.store.fetchDetail(for: input.id)
        let period = makePeriod(subscriptionID: input.id, startDay: 20_090, sharing: sharingPlan())
        let add = SubscriptionPeriodAddInput(period: period, expectedSubscriptionRevision: original.subscription.revision)
        let payment = SubscriptionLinkedPaymentInput(
            paymentDate: .today, money: Money(minorUnits: 700, currency: .usd), note: "Actual manual payment"
        )
        let before = try persistedState(fixture.container)

        await #expect(throws: DatasetRevisionPersistence.WriteError.self) {
            try await DatasetRevisionPersistence.$expectedWriteRevision.withValue(before.datasetRevision + 1) {
                try await fixture.store.addPeriod(add, payment: payment)
            }
        }

        #expect(try persistedState(fixture.container) == before)
        let rolledBack = try await fixture.store.fetchDetail(for: input.id)
        #expect(rolledBack.subscription == original.subscription)
        #expect(rolledBack.periods == original.periods)
        #expect(rolledBack.payments == original.payments)

        try await fixture.store.addPeriod(add, payment: payment)

        let updated = try await fixture.store.fetchDetail(for: input.id)
        let linked = try #require(updated.payments.first { $0.periodRecordID == period.id })
        #expect(updated.periods.count == original.periods.count + 1)
        #expect(updated.payments.count == original.payments.count + 1)
        #expect(updated.periods.first { $0.id == period.id }?.sharing == period.sharing)
        #expect(updated.subscription.revision == original.subscription.revision + 1)
        #expect(updated.subscription.money == original.subscription.money)
        #expect(updated.subscription.periodStart == original.subscription.periodStart)
        #expect(updated.subscription.expiry == original.subscription.expiry)
        #expect(linked.id != period.id)
        #expect(linked.subscriptionID == input.id)
        #expect(linked.kind == .manual)
        #expect(linked.periodStart == period.start)
        #expect(linked.periodEnd == period.end)
        #expect(linked.paymentDate == payment.paymentDate)
        #expect(linked.money == payment.money)
        #expect(linked.note == payment.note)
        #expect(linked.attachmentReferences.isEmpty)
        let after = try persistedState(fixture.container)
        #expect(after.datasetRevision == before.datasetRevision + 1)
        #expect(after.sharingPlans.count == before.sharingPlans.count + 1)

        await #expect(throws: SubscriptionStore.StoreError.revisionConflict) {
            try await fixture.store.addPeriod(add, payment: payment)
        }
        #expect(try persistedState(fixture.container) == after)
    }

    @Test(arguments: [false, true])
    func invalidCompositePaymentsLeaveBothWriteEndpointsUnchanged(futureDated: Bool) async throws {
        let fixture = try makeFixture()
        let input = makeSubscription(sharing: sharingPlan())
        let invalidPayment = SubscriptionLinkedPaymentInput(
            paymentDate: futureDated ? LocalDate(dayNumber: LocalDate.today.dayNumber + 1) : .today,
            money: Money(minorUnits: futureDated ? 100 : -1, currency: .usd), note: "Invalid"
        )
        let expectedError: SubscriptionStore.StoreError = futureDated ? .invalidPaymentDate : .invalidPaymentAmount
        let beforeCreation = try persistedState(fixture.container)

        await #expect(throws: expectedError) {
            try await fixture.store.create(input, initialPayment: invalidPayment)
        }
        #expect(try persistedState(fixture.container) == beforeCreation)

        _ = try await fixture.store.create(input)
        let original = try await fixture.store.fetchDetail(for: input.id)
        let beforePeriod = try persistedState(fixture.container)
        let add = SubscriptionPeriodAddInput(
            period: makePeriod(subscriptionID: input.id, sharing: sharingPlan()),
            expectedSubscriptionRevision: original.subscription.revision
        )
        await #expect(throws: expectedError) {
            try await fixture.store.addPeriod(add, payment: invalidPayment)
        }
        #expect(try persistedState(fixture.container) == beforePeriod)
        #expect(try await fixture.store.fetchDetail(for: input.id).subscription == original.subscription)
    }

    @Test(arguments: [false, true])
    func compositePeriodPaymentRejectsIncompleteOrReversedCoverage(reversed: Bool) async throws {
        let fixture = try makeFixture()
        let input = makeSubscription()
        _ = try await fixture.store.create(input)
        let before = try persistedState(fixture.container)
        let period = SubscriptionPeriodCreateInput(
            id: UUID(), subscriptionID: input.id, billingKind: .recurring, cycleMonths: 1,
            start: LocalDate(dayNumber: 20_030),
            end: reversed ? LocalDate(dayNumber: 20_000) : nil,
            money: input.money
        )
        await #expect(throws: SubscriptionStore.StoreError.invalidPaymentPeriod) {
            try await fixture.store.addPeriod(
                .init(period: period, expectedSubscriptionRevision: 1),
                payment: .init(paymentDate: .today, money: input.money, note: "Invalid coverage")
            )
        }
        #expect(try persistedState(fixture.container) == before)
    }

    @Test func insertingMissingPeriodConnectsTwoChainsWithoutCrossingAGap() async throws {
        let fixture = try makeFixture()
        let input = makeSubscription()
        _ = try await fixture.store.create(input)
        let later = makePeriod(subscriptionID: input.id, startDay: 20_060)
        let separate = makePeriod(subscriptionID: input.id, startDay: 20_091)
        let bridge = makePeriod(subscriptionID: input.id, startDay: 20_030)
        try await fixture.store.addPeriod(.init(period: later, expectedSubscriptionRevision: 1))
        try await fixture.store.addPeriod(.init(period: separate, expectedSubscriptionRevision: 2))
        let before = try await fixture.store.fetchDetail(for: input.id)
        #expect(before.subscription.expiry == input.expiry)
        let draft = SubscriptionPeriodAddInput(period: bridge, expectedSubscriptionRevision: 3)
        await #expect(throws: DatasetRevisionPersistence.WriteError.self) {
            try await DatasetRevisionPersistence.$expectedWriteRevision.withValue(0) {
                try await fixture.store.addPeriod(draft)
            }
        }
        #expect(try await fixture.store.fetchDetail(for: input.id).subscription == before.subscription)
        try await fixture.store.addPeriod(draft)
        let detail = try await fixture.store.fetchDetail(for: input.id)
        #expect(detail.subscription.periodStart == input.periodStart)
        #expect(detail.subscription.expiry == later.end)
        #expect(detail.subscription.revision == 4)
        #expect(detail.payments.isEmpty)
        #expect(detail.periods.map(\.start) == [input.periodStart, bridge.start, later.start, separate.start].compactMap { $0 })
    }

    @Test func upgradeRestoresContinuousDatesOnceAndKeepsIndependentHistory() async throws {
        let fixture = try makeFixture()
        let input = makeSubscription()
        let unrelated = makeSubscription()
        let history = [19_909, 19_940, 19_970, 20_029, 20_060].map {
            makePeriod(subscriptionID: input.id, startDay: $0)
        }
        try await fixture.store.create([input, unrelated], additionalPeriods: history)
        let before = try await fixture.store.fetchDetail(for: input.id)
        let originalRevision = try persistedState(fixture.container).datasetRevision
        #expect(try await fixture.store.backfillSubscriptionCoverage() == 1)
        #expect(try await fixture.store.backfillSubscriptionCoverage() == 0)
        let after = try await fixture.store.fetchDetail(for: input.id)
        #expect(after.subscription.periodStart == LocalDate(dayNumber: 19_940))
        #expect(after.subscription.expiry == LocalDate(dayNumber: 20_058))
        #expect(after.subscription.revision == before.subscription.revision + 1)
        #expect(after.periods == before.periods)
        #expect(after.payments == before.payments)
        #expect(try await fixture.store.fetchDetail(for: unrelated.id).subscription.revision == 1)
        #expect(try persistedState(fixture.container).datasetRevision == originalRevision + 1)
    }

    @Test func renewalAfterInterruptionStartsANewSpanWithoutLosingHistory() async throws {
        let fixture = try makeFixture()
        let input = makeSubscription()
        _ = try await fixture.store.create(input)
        let restart = LocalDate(dayNumber: 20_090)
        let renewal = SubscriptionRenewalRequest(
            subscriptionID: input.id, expectedRevision: 1, expectedExpiry: try #require(input.expiry),
            cycleMonths: 1, quotedMoney: input.money, paymentDate: restart,
            paymentMoney: input.money, paymentNote: ""
        )
        let preview = try await fixture.store.confirmAutomaticRenewal(renewal, referenceDate: restart)
        let detail = try await fixture.store.fetchDetail(for: input.id)
        #expect(detail.subscription.periodStart == restart)
        #expect(detail.subscription.expiry == restart.addingMonths(1)?.addingDays(-1))
        #expect(detail.periods.first?.start == input.periodStart)
        #expect(detail.periods.last?.start == restart)
        #expect(detail.payments.first?.periodEnd == preview.nextExpiry)
        #expect(detail.payments.first?.periodRecordID == detail.periods.last?.id)
    }

    private struct Fixture {
        let container: ModelContainer
        let store: SubscriptionStore
    }

    private struct PersistedState: Equatable {
        let subscriptionRevisions: [UUID: Int64]
        let periodIDs: Set<UUID>
        let paymentIDs: Set<UUID>
        let sharingPlans: [String: Data]
        let attachmentIDs: Set<UUID>
        let datasetRevision: Int64
    }

    private func makeFixture() throws -> Fixture {
        let container = try PersistenceController().makeContainer(
            schema: Schema(versionedSchema: AppSchemaV9.self), inMemory: true
        )
        container.mainContext.insert(DatasetMetadataRecord(revision: 41))
        try container.mainContext.save()
        return Fixture(container: container, store: SubscriptionStore(database: DatabaseSession(modelContainer: container)))
    }

    private func persistedState(_ container: ModelContainer) throws -> PersistedState {
        // A fresh context observes persisted state rather than a cached pre-rollback object.
        let context = ModelContext(container)
        let subscriptions = try context.fetch(FetchDescriptor<SubscriptionRecord>())
        let periods = try context.fetch(FetchDescriptor<SubscriptionPeriodRecord>())
        let payments = try context.fetch(FetchDescriptor<SubscriptionPaymentRecord>())
        let sharing = try context.fetch(FetchDescriptor<SubscriptionSharingRecord>())
        let attachments = try context.fetch(FetchDescriptor<SubscriptionPaymentAttachmentItemRecord>())
        let metadata = try #require(context.fetch(FetchDescriptor<DatasetMetadataRecord>()).first)
        return PersistedState(
            subscriptionRevisions: Dictionary(uniqueKeysWithValues: subscriptions.map { ($0.id, $0.revision) }),
            periodIDs: Set(periods.map(\.id)), paymentIDs: Set(payments.map(\.id)),
            sharingPlans: Dictionary(uniqueKeysWithValues: sharing.map { ($0.ownerKey, $0.planData) }),
            attachmentIDs: Set(attachments.map(\.id)), datasetRevision: metadata.revision
        )
    }

    private func makeSubscription(
        billingKind: BillingKind = .recurring,
        hasDates: Bool = true,
        sharing: SubscriptionSharingPlan? = nil
    ) -> SubscriptionCreateInput {
        SubscriptionCreateInput(
            id: UUID(), name: "Store regression", symbolName: "calendar", iconResourceName: nil, iconURLString: nil,
            category: .tools, managementState: .active, billingKind: billingKind,
            periodStart: hasDates ? LocalDate(dayNumber: 20_000) : nil,
            expiry: hasDates ? LocalDate(dayNumber: 20_029) : nil,
            cycleMonths: 1, money: Money(minorUnits: 1_000, currency: .usd), sharing: sharing,
            note: "", reminderEnabled: false
        )
    }

    private func makePeriod(
        subscriptionID: UUID,
        startDay: Int = 20_000,
        sharing: SubscriptionSharingPlan? = nil
    ) -> SubscriptionPeriodCreateInput {
        SubscriptionPeriodCreateInput(
            id: UUID(), subscriptionID: subscriptionID, billingKind: .recurring, cycleMonths: 1,
            start: LocalDate(dayNumber: startDay), end: LocalDate(dayNumber: startDay + 29),
            money: Money(minorUnits: 1_000, currency: .usd), sharing: sharing
        )
    }

    private func makePayment(subscriptionID: UUID, paymentDay: Int = 20_000) -> SubscriptionPaymentCreateInput {
        SubscriptionPaymentCreateInput(
            id: UUID(), subscriptionID: subscriptionID, periodRecordID: nil, kind: .manual,
            paymentDate: LocalDate(dayNumber: paymentDay), money: Money(minorUnits: 700, currency: .usd),
            periodStart: nil, periodEnd: nil, note: "", attachmentReferences: []
        )
    }

    private func sharingPlan() -> SubscriptionSharingPlan {
        SubscriptionSharingPlan(role: .participant, purchaseMoney: nil, members: [
            SubscriptionSharingMember(id: UUID(), name: "Member", money: nil),
        ])
    }
}
