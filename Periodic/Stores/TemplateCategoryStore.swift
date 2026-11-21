import Foundation
import SwiftData

actor TemplateCategoryStore: ModelActor {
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
        case emptyName
        case duplicateName
        case notFound
        case revisionConflict
        case deletionImpactChanged

        var errorDescription: String? {
            switch self {
            case .emptyName: "请输入分类名称。"
            case .duplicateName: "已经存在同名分类。"
            case .notFound: "这个分类已不存在。"
            case .revisionConflict: "这个分类已在别处修改，请刷新后重试。"
            case .deletionImpactChanged: "分类删除的影响已变化，请重新预览并确认。"
            }
        }
    }

    func fetchAll() throws -> [TemplateCategoryDTO] {
        let descriptor = FetchDescriptor<TemplateCategoryRecord>(
            sortBy: [SortDescriptor(\.name, order: .forward)]
        )
        return try modelContext.fetch(descriptor).map {
            TemplateCategoryDTO(id: $0.id, name: $0.name, revision: $0.revision)
        }
    }

    func save(_ input: TemplateCategoryInput) throws {
        do {
            try saveChanges(input)
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func saveChanges(_ input: TemplateCategoryInput) throws {
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.emptyName }

        let categories = try modelContext.fetch(FetchDescriptor<TemplateCategoryRecord>())
        let normalizedName = TemplateCategoryName.normalized(name)
        guard !categories.contains(where: {
            $0.id != input.id
                && TemplateCategoryName.normalized($0.name) == normalizedName
        }) else {
            throw StoreError.duplicateName
        }

        let normalizedInput = TemplateCategoryInput(
            id: input.id,
            expectedRevision: input.expectedRevision,
            name: name
        )
        if let category = categories.first(where: { $0.id == input.id }) {
            guard category.revision == input.expectedRevision else {
                throw StoreError.revisionConflict
            }
            category.apply(normalizedInput)
        } else {
            guard input.expectedRevision == nil else { throw StoreError.notFound }
            modelContext.insert(TemplateCategoryRecord(input: normalizedInput))
        }
        try DatasetRevisionPersistence.increment(in: modelContext)
        try modelContext.save()
    }

    func deletionImpact(id: UUID) throws -> TemplateCategoryDeletionImpact {
        let (templates, assignments) = try categoryReferences(id: id)
        return deletionImpact(templates: templates, assignments: assignments)
    }

    func delete(
        id: UUID,
        expectedRevision: Int64,
        expectedImpact: TemplateCategoryDeletionImpact? = nil
    ) throws {
        do {
            try deleteChanges(id: id, expectedRevision: expectedRevision, expectedImpact: expectedImpact)
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func deleteChanges(
        id: UUID,
        expectedRevision: Int64,
        expectedImpact: TemplateCategoryDeletionImpact?
    ) throws {
        let categories = try modelContext.fetch(FetchDescriptor<TemplateCategoryRecord>())
        guard let category = categories.first(where: { $0.id == id }) else {
            throw StoreError.notFound
        }
        guard category.revision == expectedRevision else {
            throw StoreError.revisionConflict
        }

        let (templates, assignments) = try categoryReferences(id: id)
        if let expectedImpact, expectedImpact != deletionImpact(templates: templates, assignments: assignments) {
            throw StoreError.deletionImpactChanged
        }
        for template in templates {
            template.customCategoryID = nil
            template.categoryRaw = ServiceCategory.other.rawValue
            template.revision += 1
            template.updatedAt = Date()
        }

        for assignment in assignments {
            assignment.apply(.builtin(.other))
        }
        modelContext.delete(category)
        try DatasetRevisionPersistence.increment(in: modelContext)
        try modelContext.save()
    }

    private func categoryReferences(id: UUID) throws -> (
        [ServiceTemplateRecord], [BuiltinTemplateCategoryAssignmentRecord]
    ) {
        let templates = try modelContext.fetch(FetchDescriptor<ServiceTemplateRecord>(
            predicate: #Predicate { $0.customCategoryID == id }
        ))
        let assignments = try modelContext.fetch(FetchDescriptor<BuiltinTemplateCategoryAssignmentRecord>(
            predicate: #Predicate { $0.customCategoryID == id }
        ))
        return (templates, assignments)
    }

    private func deletionImpact(
        templates: [ServiceTemplateRecord],
        assignments: [BuiltinTemplateCategoryAssignmentRecord]
    ) -> TemplateCategoryDeletionImpact {
        TemplateCategoryDeletionImpact(
            templateRevisions: Dictionary(uniqueKeysWithValues: templates.map { ($0.id, $0.revision) }),
            builtinAssignmentRevisions: Dictionary(uniqueKeysWithValues: assignments.map { ($0.templateKey, $0.revision) })
        )
    }
}
