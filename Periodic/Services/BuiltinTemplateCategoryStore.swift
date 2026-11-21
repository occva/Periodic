import Foundation
import SwiftData

actor BuiltinTemplateCategoryStore: ModelActor {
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

    enum StoreError: LocalizedError {
        case categoryNotFound
        case revisionConflict

        var errorDescription: String? {
            switch self {
            case .categoryNotFound: "所选模板分类已不存在，请重新选择。"
            case .revisionConflict: "模板分类已在别处修改，请刷新后重试。"
            }
        }
    }

    func fetchAssignments() throws -> [String: TemplateCategoryAssignment] {
        let records = try modelContext.fetch(
            FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>()
        )
        var assignments: [String: TemplateCategoryAssignment] = [:]
        let referencedCategoryIDs = Set(records.compactMap(\.customCategoryID))
        let validCategoryIDs: Set<UUID>
        if referencedCategoryIDs.isEmpty {
            validCategoryIDs = []
        } else {
            validCategoryIDs = Set(
                try modelContext.fetch(FetchDescriptor<TemplateCategoryRecord>()).map(\.id)
            )
        }
        for record in records {
            if let customCategoryID = record.customCategoryID {
                if validCategoryIDs.contains(customCategoryID) {
                    assignments[record.templateKey] = .custom(customCategoryID)
                } else {
                    assignments[record.templateKey] = .builtin(.other)
                    AppLog.persistence.warning(
                        "Recovered a built-in template assignment with a missing custom category"
                    )
                }
            } else if let category = ServiceCategory(rawValue: record.categoryRaw) {
                assignments[record.templateKey] = .builtin(category)
            } else {
                AppLog.persistence.warning(
                    "Skipped an invalid built-in template category assignment"
                )
            }
        }
        return assignments
    }

    func fetchAssignmentRecords() throws -> [BuiltinTemplateCategoryAssignmentDTO] {
        try modelContext.fetch(FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>())
            .map { record in
                let assignment: TemplateCategoryAssignment
                if let customCategoryID = record.customCategoryID {
                    assignment = .custom(customCategoryID)
                } else if let category = ServiceCategory(rawValue: record.categoryRaw) {
                    assignment = .builtin(category)
                } else {
                    throw StoreError.categoryNotFound
                }
                return BuiltinTemplateCategoryAssignmentDTO(
                    templateKey: record.templateKey,
                    assignment: assignment,
                    revision: record.revision,
                    updatedAt: record.updatedAt
                )
            }
            .sorted { $0.templateKey < $1.templateKey }
    }

    func assign(_ assignment: TemplateCategoryAssignment, toBuiltinTemplate key: String) throws {
        let records = try modelContext.fetch(
            FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>()
        )
        try assign(
            assignment,
            toBuiltinTemplate: key,
            expectedRevision: records.first(where: { $0.templateKey == key })?.revision
        )
    }

    func assign(
        _ assignment: TemplateCategoryAssignment,
        toBuiltinTemplate key: String,
        expectedRevision: Int64?
    ) throws {
        do {
            if let categoryID = assignment.customCategoryID {
                var categoryDescriptor = FetchDescriptor<TemplateCategoryRecord>(
                    predicate: #Predicate { $0.id == categoryID }
                )
                categoryDescriptor.fetchLimit = 1
                guard try !modelContext.fetch(categoryDescriptor).isEmpty else {
                    throw StoreError.categoryNotFound
                }
            }
            let records = try modelContext.fetch(
                FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>()
            )
            if let record = records.first(where: { $0.templateKey == key }) {
                guard record.revision == expectedRevision else {
                    throw StoreError.revisionConflict
                }
                record.apply(assignment)
            } else {
                guard expectedRevision == nil else { throw StoreError.revisionConflict }
                let record = BuiltinTemplateCategoryAssignmentRecord(templateKey: key, assignment: assignment)
                // Recreating a key must not reuse a revision from before its reset.
                record.revision = try DatasetRevisionPersistence.current(in: modelContext) + 1
                modelContext.insert(record)
            }
            try DatasetRevisionPersistence.increment(in: modelContext)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    func resetBuiltinTemplate(key: String, expectedRevision: Int64) throws {
        do {
            let records = try modelContext.fetch(
                FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>()
            )
            guard let record = records.first(where: { $0.templateKey == key }),
                  record.revision == expectedRevision else {
                throw StoreError.revisionConflict
            }
            modelContext.delete(record)
            try DatasetRevisionPersistence.increment(in: modelContext)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }
}
