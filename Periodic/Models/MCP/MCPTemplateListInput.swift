import Foundation

struct MCPTemplateListInput: Codable, Sendable {
    var query: String?
    var source: String?
    var categories: [ServiceCategory]?
    var customCategoryIDs: [UUID]?
    var billingKinds: [BillingKind]?
    var cycleMonths: [Int]?
    var currencies: [CurrencyCode]?
    var hasPrice: Bool?
    var pageSize: Int?
    var cursor: String?

    func normalized(pageSize: Int) -> Self {
        var search = self
        search.cursor = nil
        search.pageSize = pageSize
        search.query = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        search.source = source ?? TemplateSource.all.rawValue
        search.categories = categories?.sorted { $0.rawValue < $1.rawValue }
        search.customCategoryIDs = customCategoryIDs?.sorted()
        search.billingKinds = billingKinds?.sorted { $0.rawValue < $1.rawValue }
        search.cycleMonths = cycleMonths?.sorted()
        search.currencies = currencies?.sorted { $0.rawValue < $1.rawValue }
        return search
    }

    @concurrent func results(in templates: [ServiceTemplateDTO]) async -> [ServiceTemplateDTO] {
        var values = templates.filter(matches)
        values.sort {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.key.stableID < $1.key.stableID : comparison == .orderedAscending
        }
        return values
    }

    private func matches(_ value: ServiceTemplateDTO) -> Bool {
        if let source, source != TemplateSource.all.rawValue, value.source.rawValue != source { return false }
        if categories?.isEmpty == false || customCategoryIDs?.isEmpty == false {
            // Custom categories are stored with a fallback category of .other.
            if let id = value.customCategoryID {
                guard customCategoryIDs?.contains(id) == true else { return false }
            } else if categories?.contains(value.category) != true {
                return false
            }
        }
        if let billingKinds, !billingKinds.isEmpty, !billingKinds.contains(value.suggestedBillingKind) { return false }
        if let cycleMonths, !cycleMonths.isEmpty, value.suggestedCycleMonths.map(cycleMonths.contains) != true {
            return false
        }
        if let currencies, !currencies.isEmpty, !currencies.contains(value.currency) { return false }
        if let hasPrice, hasPrice != (value.suggestedMoney != nil) { return false }
        guard let query, !query.isEmpty else { return true }
        return value.name.localizedCaseInsensitiveContains(query)
            || value.aliases.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
