import Foundation
import Observation

@MainActor
@Observable
final class TemplateLibraryFeature {
    private(set) var userTemplates: [ServiceTemplateDTO] = []
    private(set) var customCategories: [TemplateCategoryDTO] = []
    private(set) var builtinTemplates: [ServiceTemplateDTO] = []
    private(set) var sortedTemplates: [ServiceTemplateDTO] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    var error: PresentedError?

    private var loadedDataVersion: Int?
    private var loadingDataVersion: Int?
    private var generation = 0
    private var builtinCategoryAssignments: [String: TemplateCategoryAssignment] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    var allTemplates: [ServiceTemplateDTO] {
        builtinTemplates + userTemplates
    }

    func releaseCachedContent() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        userTemplates = []
        customCategories = []
        builtinTemplates = []
        sortedTemplates = []
        builtinCategoryAssignments = [:]
        isLoading = false
        hasLoaded = false
        loadedDataVersion = nil
        loadingDataVersion = nil
        error = nil
    }

    func load(using services: AppServices, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        let dataVersion = services.templateDataVersion
        if !force, hasLoaded, loadedDataVersion == dataVersion {
            return
        }
        if !force, loadingDataVersion == dataVersion, let loadTask {
            await loadTask.value
            return
        }

        generation &+= 1
        let currentGeneration = generation
        loadTask?.cancel()
        loadingDataVersion = dataVersion
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad(
                using: services,
                dataVersion: dataVersion,
                generation: currentGeneration
            )
        }
        loadTask = task
        await task.value
        if generation == currentGeneration {
            loadTask = nil
            loadingDataVersion = nil
        }
    }

    private func performLoad(
        using services: AppServices,
        dataVersion: Int,
        generation currentGeneration: Int
    ) async {
        isLoading = true
        defer {
            if generation == currentGeneration {
                isLoading = false
            }
        }

        var nextError = services.builtinTemplateError
        var nextUserTemplates = userTemplates
        var nextCategories = customCategories
        var nextAssignments = builtinCategoryAssignments
        var hadLoadFailure = false

        if let store = services.templateStore {
            do {
                nextUserTemplates = try await store.fetchAll()
            } catch {
                nextError = PresentedError(error, title: "无法读取模板")
                hadLoadFailure = true
            }
        } else {
            nextError = PresentedError(
                TemplateLibraryError.storeUnavailable,
                title: "无法读取模板"
            )
            hadLoadFailure = true
        }

        if let store = services.templateCategoryStore {
            do {
                nextCategories = try await store.fetchAll()
            } catch {
                nextError = PresentedError(error, title: "无法读取分类")
                hadLoadFailure = true
            }
        } else {
            nextError = PresentedError(
                TemplateLibraryError.categoryStoreUnavailable,
                title: "无法读取分类"
            )
            hadLoadFailure = true
        }

        if let store = services.builtinTemplateCategoryStore {
            do {
                nextAssignments = try await store.fetchAssignments()
            } catch {
                nextError = PresentedError(error, title: "无法读取内置模板分类")
                hadLoadFailure = true
            }
        } else {
            nextError = PresentedError(
                TemplateLibraryError.categoryStoreUnavailable,
                title: "无法读取内置模板分类"
            )
            hadLoadFailure = true
        }

        guard !Task.isCancelled, generation == currentGeneration else { return }
        userTemplates = nextUserTemplates
        customCategories = nextCategories
        builtinCategoryAssignments = nextAssignments
        builtinTemplates = (services.builtinTemplates?.templates ?? []).map { template in
            guard case .builtin(let key) = template.key,
                  let assignment = nextAssignments[key] else {
                return template
            }
            return template.assigningCategory(assignment)
        }
        sortedTemplates = allTemplates.sorted(by: Self.templateAscending)
        error = nextError
        if !hadLoadFailure {
            loadedDataVersion = dataVersion
            hasLoaded = true
        }
    }

    private static func templateAscending(
        _ lhs: ServiceTemplateDTO,
        _ rhs: ServiceTemplateDTO
    ) -> Bool {
        let lhsSortName = templateSortName(for: lhs)
        let rhsSortName = templateSortName(for: rhs)
        if lhsSortName != rhsSortName {
            return lhsSortName.localizedStandardCompare(rhsSortName) == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    private static func templateSortName(for template: ServiceTemplateDTO) -> String {
        guard template.category == .vps,
              template.name.unicodeScalars.first.map({ $0.value > 127 }) == true,
              let englishAlias = template.aliases.first(where: { alias in
                  alias.unicodeScalars.first.map({ $0.value < 128 }) == true
              }) else {
            return template.name
        }
        return englishAlias
    }
}
