import Foundation
import SwiftData
import Testing
@testable import Periodic

struct SubscriptionAssociationTests {
    @Test func managementURLAcceptsHTTPSAndRejectsOtherSchemesOrCredentials() throws {
        #expect(
            SubscriptionManagementURL(rawValue: "https://example.com/account")?.rawValue
                == "https://example.com/account"
        )
        #expect(SubscriptionManagementURL(rawValue: "http://example.com") == nil)
        #expect(SubscriptionManagementURL(rawValue: "javascript:alert(1)") == nil)
        #expect(SubscriptionManagementURL(rawValue: "https://user:{{PASSWORD_hauuuzxs}}@example.com") == nil)
        #expect(SubscriptionManagementURL(rawValue: "https:///missing-host") == nil)
    }

    @Test func associationErrorsProvideRecoverableDescriptions() {
        #expect(SubscriptionAssociationError.invalidPlan.errorDescription?.isEmpty == false)
        #expect(SubscriptionAssociationError.invalidAssociation.errorDescription?.isEmpty == false)
        #expect(
            SubscriptionAssociationError.invalidManagementURL.errorDescription
                == AppLocalization.string("管理网址无效。仅支持包含有效主机名且不含账号凭据的 HTTPS 地址。")
        )
    }

    @Test func malformedURLCannotDecodeThroughCodable() throws {
        let data = try JSONEncoder().encode("http://example.com")
        #expect(throws: SubscriptionAssociationError.self) {
            try JSONDecoder().decode(SubscriptionManagementURL.self, from: data)
        }
    }

    @Test func associationPlanRequiresUniqueChildSubscriptions() throws {
        let childIDs = [UUID(), UUID()]
        let plan = try SubscriptionAssociationPlan(childSubscriptionIDs: childIDs)
        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(SubscriptionAssociationPlan.self, from: data)

        #expect(decoded.childSubscriptionIDs == childIDs)
        #expect(throws: SubscriptionAssociationError.invalidPlan) {
            try SubscriptionAssociationPlan(childSubscriptionIDs: [])
        }
        #expect(throws: SubscriptionAssociationError.invalidPlan) {
            try SubscriptionAssociationPlan(childSubscriptionIDs: [childIDs[0], childIDs[0]])
        }
    }

    @MainActor
    @Test func childSubscriptionHasOneParentAndRetainsIndependentFacts() async throws {
        let store = try makeStore()
        let parent = makeSubscriptionInput(name: "Parent")
        let child = makeSubscriptionInput(name: "Child")
        let anotherParent = makeSubscriptionInput(name: "Another Parent")
        _ = try await store.create(parent)
        _ = try await store.create(child)
        _ = try await store.create(anotherParent)

        let parentDTO = try #require(try await store.fetchAll().first { $0.id == parent.id })
        let linkedPlan = try SubscriptionAssociationPlan(childSubscriptionIDs: [child.id])
        try await store.update(
            parent.replacingAssociationMetadata(
                accountLabel: "parent@example.com",
                managementURL: SubscriptionManagementURL(rawValue: "https://example.com/manage"),
                associations: linkedPlan
            ),
            expectedRevision: parentDTO.revision,
            historyPolicy: .currentOnly
        )

        let loaded = try await store.fetchAll()
        let loadedParent = try #require(loaded.first { $0.id == parent.id })
        let loadedChild = try #require(loaded.first { $0.id == child.id })
        #expect(loadedParent.associations?.childSubscriptionIDs == [child.id])
        #expect(loadedParent.accountLabel == "parent@example.com")
        #expect(loadedChild.money == child.money)
        #expect(loadedChild.expiry == child.expiry)

        let anotherParentDTO = try #require(loaded.first { $0.id == anotherParent.id })
        await #expect(throws: SubscriptionAssociationError.invalidAssociation) {
            try await store.update(
                anotherParent.replacingAssociationMetadata(
                    accountLabel: nil,
                    managementURL: nil,
                    associations: linkedPlan
                ),
                expectedRevision: anotherParentDTO.revision,
                historyPolicy: .currentOnly
            )
        }
    }

    @MainActor
    @Test func relationshipGraphRejectsCyclesAndNestedParents() async throws {
        let store = try makeStore()
        let first = makeSubscriptionInput(name: "First")
        let second = makeSubscriptionInput(name: "Second")
        let third = makeSubscriptionInput(name: "Third")
        _ = try await store.create(first)
        _ = try await store.create(second)
        _ = try await store.create(third)

        let initial = try await store.fetchAll()
        let firstDTO = try #require(initial.first { $0.id == first.id })
        try await store.update(
            first.replacingAssociationMetadata(
                accountLabel: nil,
                managementURL: nil,
                associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [second.id])
            ),
            expectedRevision: firstDTO.revision,
            historyPolicy: .currentOnly
        )

        let loaded = try await store.fetchAll()
        let secondDTO = try #require(loaded.first { $0.id == second.id })
        await #expect(throws: SubscriptionAssociationError.invalidAssociation) {
            try await store.update(
                second.replacingAssociationMetadata(
                    accountLabel: nil,
                    managementURL: nil,
                    associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [first.id])
                ),
                expectedRevision: secondDTO.revision,
                historyPolicy: .currentOnly
            )
        }
        await #expect(throws: SubscriptionAssociationError.invalidAssociation) {
            try await store.update(
                second.replacingAssociationMetadata(
                    accountLabel: nil,
                    managementURL: nil,
                    associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [third.id])
                ),
                expectedRevision: secondDTO.revision,
                historyPolicy: .currentOnly
            )
        }
    }

    @MainActor
    @Test func batchCreateRejectsNestedRelationshipGraph() async throws {
        let store = try makeStore()
        let first = makeSubscriptionInput(name: "First")
        let second = makeSubscriptionInput(name: "Second")
        let third = makeSubscriptionInput(name: "Third")
        let parent = first.replacingAssociationMetadata(
            accountLabel: nil,
            managementURL: nil,
            associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [second.id])
        )
        let nested = second.replacingAssociationMetadata(
            accountLabel: nil,
            managementURL: nil,
            associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [third.id])
        )

        await #expect(throws: SubscriptionAssociationError.invalidAssociation) {
            try await store.create([parent, nested, third])
        }
    }

    @MainActor
    @Test func deletingChildSubscriptionRemovesItsParentReference() async throws {
        let store = try makeStore()
        let parentInput = makeSubscriptionInput(name: "Parent")
        let childInput = makeSubscriptionInput(name: "Child")
        _ = try await store.create(childInput)
        let child = try #require(try await store.fetchAll().first { $0.id == childInput.id })
        let parentWithChild = parentInput.replacingAssociationMetadata(
            accountLabel: nil,
            managementURL: nil,
            associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [child.id])
        )
        _ = try await store.create(parentWithChild)

        let preview = try await store.previewDeletion([
            SubscriptionMutationTarget(id: child.id, expectedRevision: child.revision),
        ])
        _ = try await store.delete(preview)
        let parent = try #require(try await store.fetchAll().first { $0.id == parentInput.id })
        #expect(parent.associations == nil)
    }

    @MainActor
    @Test func orphanAccessMetadataIsReportedInsteadOfDroppedFromBackup() async throws {
        let container = try PersistenceController().makeContainer(
            schema: Schema(versionedSchema: AppSchemaV9.self),
            inMemory: true
        )
        container.mainContext.insert(SubscriptionAssociationRecord(
            subscriptionID: UUID(),
            planData: Data(),
            accountLabel: "orphan@example.com"
        ))
        try container.mainContext.save()
        let database = DatabaseSession(modelContainer: container)

        await #expect(throws: SubscriptionLoadError.self) {
            try await SubscriptionStore(database: database).fetchAll()
        }
        await #expect(throws: DataExchangeError.self) {
            try await DataExchangeStore(database: database).snapshot()
        }
    }

    @MainActor
    private func makeStore() throws -> SubscriptionStore {
        let container = try PersistenceController().makeContainer(
            schema: Schema(versionedSchema: AppSchemaV9.self),
            inMemory: true
        )
        return SubscriptionStore(database: DatabaseSession(modelContainer: container))
    }

    private func makeSubscriptionInput(name: String) -> SubscriptionCreateInput {
        SubscriptionCreateInput(
            id: UUID(),
            name: name,
            symbolName: "creditcard",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: .today,
            expiry: .today,
            cycleMonths: 1,
            money: Money(minorUnits: 999, currency: .usd),
            note: "",
            reminderEnabled: true
        )
    }
}
