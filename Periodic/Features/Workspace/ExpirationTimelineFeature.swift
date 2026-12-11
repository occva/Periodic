import Foundation

@MainActor
final class ExpirationTimelineFeature {
    private struct SortRequest: Equatable {
        let items: [SubscriptionListItem]
        let searchText: String
        let category: ServiceCategory?
        let managementState: ManagementState?
        let billingKind: BillingKind?
        let field: TimelineSortField
        let direction: TimelineSortDirection
        let referenceDate: LocalDate
        let locale: Locale
    }

    private var sortedItems: [SubscriptionListItem] = []
    private var sortedRequest: SortRequest?

    func items(
        for session: WindowSession,
        field: TimelineSortField,
        direction: TimelineSortDirection
    ) -> [SubscriptionListItem] {
        let request = SortRequest(
            items: session.items,
            searchText: session.searchText,
            category: session.timelineCategory,
            managementState: session.timelineManagementState,
            billingKind: session.timelineBillingKind,
            field: field,
            direction: direction,
            referenceDate: session.referenceDate,
            locale: .current
        )
        if request != sortedRequest {
            sortedItems = field.sorted(
                session.datedItems,
                direction: direction,
                referenceDate: session.referenceDate
            )
            sortedRequest = request
        }
        return sortedItems
    }
}
