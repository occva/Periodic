import Foundation
import SwiftData
import Testing
@testable import Periodic

struct SubscriptionPeriodEditingTests {
    @Test func ordinaryEditsPreserveNotesWhileExplicitEmptyClearsThem() throws {
        let start = try LocalDate(iso8601Text: "2026-01-01")
        let end = try LocalDate(iso8601Text: "2026-01-31")
        let original = SubscriptionPeriodDTO(
            id: UUID(), subscriptionID: UUID(), billingKind: .recurring,
            cycleMonths: 1, start: start, end: end,
            money: Money(minorUnits: 1_000, currency: .cny),
            note: "历史备注\n必须保留", source: .renewal, createdAt: Date()
        )
        var draft = SubscriptionPeriodDraft(period: original)
        draft.amountText = "12"
        let draftUpdate = try draft.updateInput(expectedSubscriptionRevision: 1)
        #expect(draftUpdate.note == original.note)
        let omittedNote = SubscriptionPeriodUpdateInput(
            original: original, expectedSubscriptionRevision: 1, billingKind: .recurring,
            cycleMonths: 1, start: start, end: end, money: original.money
        )
        #expect(omittedNote.note == original.note)
        let clearedNote = SubscriptionPeriodUpdateInput(
            original: original, expectedSubscriptionRevision: 1, billingKind: .recurring,
            cycleMonths: 1, start: start, end: end, money: original.money, note: ""
        )
        #expect(clearedNote.note.isEmpty)

        let record = SubscriptionPeriodRecord(input: .init(
            id: original.id, subscriptionID: original.subscriptionID, billingKind: .recurring,
            cycleMonths: 1, start: start, end: end, money: original.money,
            note: original.note, source: original.source
        ))
        record.apply(draftUpdate)
        #expect(record.note == original.note)
        #expect(record.sourceRaw == SubscriptionPeriodSource.renewal.rawValue)
        record.apply(clearedNote)
        #expect(record.note.isEmpty)
    }

    @Test func missingLifetimeHistoryEndIsNormalizedForCreateUpdateAndLegacyDrafts() throws {
        let start = try LocalDate(iso8601Text: "2026-01-01")
        let original = SubscriptionPeriodDTO(
            id: UUID(), subscriptionID: UUID(), billingKind: .lifetime,
            cycleMonths: nil, start: start, end: nil, money: nil, createdAt: Date()
        )
        let created = SubscriptionPeriodCreateInput(
            id: original.id, subscriptionID: original.subscriptionID, billingKind: .lifetime,
            cycleMonths: nil, start: start, end: nil, money: nil
        )
        #expect(created.end == .defaultLifetimeHistoryEnd)
        let update = SubscriptionPeriodUpdateInput(
            original: original, expectedSubscriptionRevision: 1, billingKind: .lifetime,
            cycleMonths: nil, start: start, end: nil, money: nil
        )
        #expect(update.end == .defaultLifetimeHistoryEnd)
        let draft = SubscriptionPeriodDraft(period: original)
        #expect(LocalDate(draft.endDate) == .defaultLifetimeHistoryEnd)
        #expect(try draft.updateInput(expectedSubscriptionRevision: 1).end == .defaultLifetimeHistoryEnd)
    }

    @Test func lifetimeDraftUsesBoundedHistoryEndDate() throws {
        let subscription = SubscriptionDTO(
            id: UUID(),
            name: "Lifetime",
            symbolName: "infinity",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .lifetime,
            periodStart: nil,
            expiry: nil,
            cycleMonths: nil,
            money: Money(minorUnits: 9_900, currency: .cny),
            note: "",
            reminderEnabled: false,
            revision: 1,
            createdAt: Date(),
            updatedAt: Date()
        )

        let input = try SubscriptionPeriodDraft(subscription: subscription).addInput(
            subscriptionID: subscription.id,
            expectedSubscriptionRevision: subscription.revision
        )

        #expect(input.period.billingKind == .lifetime)
        #expect(input.period.end == .defaultLifetimeHistoryEnd)
    }

    @MainActor
    @Test func manuallyAddingHistoryKeepsCurrentSubscriptionValuesUnchanged() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([
                DatasetMetadataRecord.self,
                SubscriptionSharingRecord.self,
                SubscriptionRecord.self,
                SubscriptionPeriodRecord.self,
                SubscriptionPaymentRecord.self,
                SubscriptionPaymentAttachmentRecord.self,
                SubscriptionPaymentAttachmentItemRecord.self,
            ]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let subscription = SubscriptionCreateInput(
            id: UUID(),
            name: "可补录周期",
            symbolName: "calendar.badge.plus",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: nil,
            expiry: nil,
            cycleMonths: 1,
            money: Money(minorUnits: 8_100, currency: .cny),
            note: "",
            reminderEnabled: true
        )
        _ = try await store.create(subscription)
        #expect(try await store.fetchPeriods(for: subscription.id).isEmpty)

        let start = LocalDate(dayNumber: 21_000)
        let end = LocalDate(dayNumber: start.dayNumber + 89)
        let period = SubscriptionPeriodCreateInput(
            id: UUID(),
            subscriptionID: subscription.id,
            billingKind: .recurring,
            cycleMonths: 3,
            start: start,
            end: end,
            money: Money(minorUnits: 5_400, currency: .usd)
        )

        try await store.addPeriod(
            SubscriptionPeriodAddInput(
                period: period,
                expectedSubscriptionRevision: 1
            )
        )

        let storedPeriod = try #require(try await store.fetchPeriods(for: subscription.id).first)
        #expect(storedPeriod.id == period.id)
        #expect(storedPeriod.start == start)
        #expect(storedPeriod.end == end)
        #expect(storedPeriod.cycleMonths == 3)
        #expect(storedPeriod.money == Money(minorUnits: 5_400, currency: .usd))

        let currentSubscription = try #require(try await store.fetchAll().first)
        #expect(currentSubscription.periodStart == nil)
        #expect(currentSubscription.expiry == nil)
        #expect(currentSubscription.cycleMonths == 1)
        #expect(currentSubscription.money == Money(minorUnits: 8_100, currency: .cny))
        #expect(currentSubscription.revision == 2)

        let unknownQuotePeriod = SubscriptionPeriodCreateInput(
            id: UUID(),
            subscriptionID: subscription.id,
            billingKind: .recurring,
            cycleMonths: 1,
            start: LocalDate(dayNumber: end.dayNumber + 1),
            end: LocalDate(dayNumber: end.dayNumber + 30),
            money: nil,
            note: "quote unknown"
        )
        try await store.addPeriod(
            SubscriptionPeriodAddInput(
                period: unknownQuotePeriod,
                expectedSubscriptionRevision: 2
            )
        )
        let storedUnknownQuote = try #require(
            try await store.fetchPeriods(for: subscription.id).first {
                $0.id == unknownQuotePeriod.id
            }
        )
        #expect(storedUnknownQuote.money == nil)
        #expect(storedUnknownQuote.note == "quote unknown")
        #expect(storedUnknownQuote.revision == 1)

        let stalePeriod = SubscriptionPeriodCreateInput(
            id: UUID(),
            subscriptionID: subscription.id,
            billingKind: .recurring,
            cycleMonths: 1,
            start: end,
            end: LocalDate(dayNumber: end.dayNumber + 29),
            money: subscription.money
        )
        do {
            try await store.addPeriod(
                SubscriptionPeriodAddInput(
                    period: stalePeriod,
                    expectedSubscriptionRevision: 2
                )
            )
            Issue.record("使用旧版本新增周期记录应失败。")
        } catch SubscriptionStore.StoreError.revisionConflict {
            // Expected: both successful additions incremented the parent subscription revision.
        }
        #expect(try await store.fetchPeriods(for: subscription.id).count == 2)
    }

    @MainActor
    @Test func editingHistoryKeepsCurrentSubscriptionValuesUnchanged() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([
                DatasetMetadataRecord.self,
                SubscriptionSharingRecord.self,
                SubscriptionRecord.self,
                SubscriptionPeriodRecord.self,
                SubscriptionPaymentRecord.self,
                SubscriptionPaymentAttachmentRecord.self,
                SubscriptionPaymentAttachmentItemRecord.self,
            ]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let start = LocalDate(dayNumber: 21_000)
        let expiry = LocalDate(dayNumber: start.dayNumber + 29)
        let subscription = SubscriptionCreateInput(
            id: UUID(),
            name: "可编辑周期",
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: start,
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 8_100, currency: .cny),
            note: "",
            reminderEnabled: true
        )
        _ = try await store.create(subscription)

        let originalPeriods = try await store.fetchPeriods(for: subscription.id)
        let originalPeriod = try #require(originalPeriods.first)
        let editedStart = LocalDate(dayNumber: start.dayNumber - 1)
        let editedEnd = LocalDate(dayNumber: expiry.dayNumber + 1)
        let update = SubscriptionPeriodUpdateInput(
            original: originalPeriod,
            expectedSubscriptionRevision: 1,
            billingKind: .recurring,
            cycleMonths: 3,
            start: editedStart,
            end: editedEnd,
            money: Money(minorUnits: 12_300, currency: .usd)
        )

        try await store.updatePeriod(update)

        let editedPeriods = try await store.fetchPeriods(for: subscription.id)
        let editedPeriod = try #require(editedPeriods.first)
        #expect(editedPeriod.start == editedStart)
        #expect(editedPeriod.end == editedEnd)
        #expect(editedPeriod.cycleMonths == 3)
        #expect(editedPeriod.money == Money(minorUnits: 12_300, currency: .usd))

        let currentSubscription = try #require(try await store.fetchAll().first)
        #expect(currentSubscription.periodStart == start)
        #expect(currentSubscription.expiry == expiry)
        #expect(currentSubscription.cycleMonths == 1)
        #expect(currentSubscription.money == Money(minorUnits: 8_100, currency: .cny))
        #expect(currentSubscription.revision == 2)

        do {
            try await store.updatePeriod(update)
            Issue.record("使用旧版本再次保存周期记录应失败。")
        } catch SubscriptionStore.StoreError.revisionConflict {
            // Expected: the first edit incremented the parent subscription revision.
        }
    }

    @MainActor
    @Test func deletingHistoryKeepsCurrentSubscriptionValuesUnchanged() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([
                DatasetMetadataRecord.self,
                SubscriptionSharingRecord.self,
                SubscriptionRecord.self,
                SubscriptionPeriodRecord.self,
                SubscriptionPaymentRecord.self,
                SubscriptionPaymentAttachmentRecord.self,
                SubscriptionPaymentAttachmentItemRecord.self,
            ]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let start = LocalDate(dayNumber: 21_000)
        let expiry = LocalDate(dayNumber: start.dayNumber + 29)
        let subscription = SubscriptionCreateInput(
            id: UUID(),
            name: "可删除周期",
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: start,
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 8_100, currency: .cny),
            note: "",
            reminderEnabled: true
        )
        _ = try await store.create(subscription)
        let period = try #require(try await store.fetchPeriods(for: subscription.id).first)

        try await store.deletePeriod(
            SubscriptionPeriodDeleteInput(
                original: period,
                expectedSubscriptionRevision: 1
            )
        )

        #expect(try await store.fetchPeriods(for: subscription.id).isEmpty)
        let currentSubscription = try #require(try await store.fetchAll().first)
        #expect(currentSubscription.periodStart == start)
        #expect(currentSubscription.expiry == expiry)
        #expect(currentSubscription.revision == 2)

        do {
            try await store.deletePeriod(
                SubscriptionPeriodDeleteInput(
                    original: period,
                    expectedSubscriptionRevision: 1
                )
            )
            Issue.record("使用旧版本再次删除周期记录应失败。")
        } catch SubscriptionStore.StoreError.revisionConflict {
            // Expected: deleting the period incremented the parent subscription revision.
        }
    }
}
