import Foundation
import Observation

@MainActor
@Observable
final class WindowSession {
    enum ReloadReason {
        case dataChange
        case dateContextChange
    }

    var searchText = ""
    var quickView = SubscriptionQuickView.all
    var grouping = OverviewGrouping.none
    var overviewManagementState: ManagementState?
    var overviewExpiryFilter = OverviewExpiryFilter.all
    var overviewCategory: ServiceCategory?
    var overviewBillingKind: BillingKind?
    var overviewCurrency: CurrencyCode?
    var timelineRange: TimelineRange
    var dueHorizon = DueHorizon.fifteenDays
    var timelineCategory: ServiceCategory?
    var timelineManagementState: ManagementState?
    var timelineBillingKind: BillingKind?
    let paymentActivity = PaymentActivityFeature()
    let dashboard = DashboardFeature()
    private(set) var referenceDate: LocalDate
    private(set) var analytics: SubscriptionAnalytics
    private(set) var exchangeRateRefreshRevision = 0
    private(set) var isPresentingSubscriptionEditor = false
    private(set) var isPresentingSubscriptionDetail = false
    private(set) var isPresentingTemplateLibrary = false
    private(set) var isPresentingReminderCenter = false
    private(set) var dashboardMetricScope: DashboardMetricScope?
    private(set) var reminderCenterScope = SubscriptionReminderScope.all
    private(set) var editingSubscriptionID: UUID?
    private(set) var editingSubscription: SubscriptionDTO?
    private(set) var duplicatingSubscriptionID: UUID?
    private(set) var duplicatingSubscription: SubscriptionDTO?
    private(set) var subscriptionEditorPreset: SubscriptionTemplatePreset?
    private(set) var detailSubscriptionID: UUID?
    private(set) var subscriptions: [SubscriptionDTO] = []
    private(set) var items: [SubscriptionListItem] = []
    private(set) var isLoading = false
    private(set) var hasLoadedSubscriptions = false
    private(set) var invalidSubscriptionCount = 0
    var loadError: PresentedError?
    private var reloadGeneration = 0
    private var reloadTask: Task<Void, Never>?
    private var reloadDataVersion: Int?
    private var appliedSnapshotKey: SubscriptionSnapshotKey?
    private var appliedDateContextRevision = 0

    init(
        referenceDate: LocalDate = .today,
        timelineRange: TimelineRange = TimelinePreferences.defaultRange
    ) {
        self.referenceDate = referenceDate
        analytics = SubscriptionAnalytics(items: [], referenceDate: referenceDate)
        self.timelineRange = timelineRange
    }

    var partialLoadWarning: String? {
        guard invalidSubscriptionCount > 0 else { return nil }
        return SubscriptionLoadError.invalidRecords(invalidSubscriptionCount).errorDescription
    }

    var filteredItems: [SubscriptionListItem] {
        items
            .filter(matchesSearch)
            .filter(matchesQuickView)
            .filter(matchesOverviewFilters)
            .sorted(by: remainingDaysDescending)
    }

    var hasOverviewPresentationChanges: Bool {
        quickView != .all
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasOverviewFilters
            || grouping != .none
    }

    var datedItems: [SubscriptionListItem] {
        timelineItems.filter { $0.billingKindValue == .recurring && $0.expiry != nil }
    }

    var undatedCount: Int {
        undatedItems.count
    }

    var lifetimeCount: Int {
        lifetimeItems.count
    }

    var undatedItems: [SubscriptionListItem] {
        timelineItems.filter { $0.billingKindValue == .recurring && $0.expiry == nil }
    }

    var lifetimeItems: [SubscriptionListItem] {
        timelineItems.filter { $0.billingKindValue == .lifetime }
    }

    var upcomingItems: [SubscriptionListItem] {
        timelineItems.filter(isUpcoming)
    }

    var timelineItemIDs: Set<UUID> {
        Set(items.lazy.filter(matchesTimelineFilters).map(\.id))
    }

    var hasTimelineFilters: Bool {
        timelineCategory != nil || timelineManagementState != nil || timelineBillingKind != nil
    }

    var hasOverviewFilters: Bool {
        overviewManagementState != nil
            || overviewExpiryFilter != .all
            || overviewCategory != nil
            || overviewBillingKind != nil
            || overviewCurrency != nil
    }

    var dashboardUpcomingItems: [SubscriptionListItem] {
        analytics.upcomingItems(within: dueHorizon.rawValue)
    }

    var dashboardActiveSubscriptionItems: [SubscriptionListItem] {
        analytics.effectiveRecurringItems
    }

    func dashboardMetricItems(for scope: DashboardMetricScope) -> [SubscriptionListItem] {
        switch scope {
        case .effective:
            analytics.effectiveItems
        case .expired:
            analytics.expiredItems
        }
    }

    var automaticRenewalDueItems: [SubscriptionListItem] {
        analytics.automaticRenewalDueItems
    }

    var reminderItems: [SubscriptionListItem] {
        analytics.reminderItems(within: dueHorizon.rawValue)
    }

    var reminderCenterItemCount: Int {
        reminderItems.count
    }

    var detailSubscription: SubscriptionDTO? {
        guard let detailSubscriptionID else { return nil }
        return subscriptions.first { $0.id == detailSubscriptionID }
    }

    func presentNewSubscription(preset: SubscriptionTemplatePreset? = nil) {
        editingSubscriptionID = nil
        editingSubscription = nil
        duplicatingSubscriptionID = nil
        duplicatingSubscription = nil
        subscriptionEditorPreset = preset
        isPresentingSubscriptionEditor = true
    }

    func presentDuplicate(for id: UUID) {
        guard let source = subscriptions.first(where: { $0.id == id }) else { return }
        editingSubscriptionID = nil
        editingSubscription = nil
        duplicatingSubscriptionID = id
        duplicatingSubscription = source
        subscriptionEditorPreset = nil
        isPresentingSubscriptionEditor = true
    }

    func presentTemplateLibrary() {
        dismissEditor()
        isPresentingTemplateLibrary = true
    }

    func dismissTemplateLibrary() {
        isPresentingTemplateLibrary = false
    }

    func presentReminderCenter(scope: SubscriptionReminderScope = .all) {
        reminderCenterScope = scope
        isPresentingReminderCenter = true
    }

    func dismissReminderCenter() {
        isPresentingReminderCenter = false
    }

    func presentDashboardMetricList(_ scope: DashboardMetricScope) {
        dashboardMetricScope = scope
    }

    func dismissDashboardMetricList() {
        dashboardMetricScope = nil
    }

    func renewalPreview(for id: UUID) -> SubscriptionRenewalPreview? {
        guard let subscription = subscriptions.first(where: { $0.id == id }) else {
            return nil
        }
        return try? SubscriptionRenewalRule.preview(
            subscription: subscription,
            referenceDate: referenceDate
        )
    }

    func presentEditor(for id: UUID) {
        guard let subscription = subscriptions.first(where: { $0.id == id }) else { return }
        subscriptionEditorPreset = nil
        duplicatingSubscriptionID = nil
        duplicatingSubscription = nil
        editingSubscriptionID = id
        editingSubscription = subscription
        isPresentingSubscriptionEditor = true
    }

    func presentDetails(for id: UUID) {
        _ = tryPresentDetails(for: id)
    }

    @discardableResult
    func tryPresentDetails(for id: UUID) -> Bool {
        guard subscriptions.contains(where: { $0.id == id }) else { return false }
        detailSubscriptionID = id
        isPresentingSubscriptionDetail = true
        return true
    }

    func dismissDetails() {
        isPresentingSubscriptionDetail = false
        detailSubscriptionID = nil
    }

    func dismissEditor() {
        isPresentingSubscriptionEditor = false
        editingSubscriptionID = nil
        editingSubscription = nil
        duplicatingSubscriptionID = nil
        duplicatingSubscription = nil
        subscriptionEditorPreset = nil
    }

    func clearTimelineFilters() {
        timelineCategory = nil
        timelineManagementState = nil
        timelineBillingKind = nil
    }

    func clearOverviewFilters() {
        overviewManagementState = nil
        overviewExpiryFilter = .all
        overviewCategory = nil
        overviewBillingKind = nil
        overviewCurrency = nil
    }

    func loadCachedDataIfAvailable(using services: AppServices) {
        guard !hasLoadedSubscriptions,
              let snapshot = services.cachedSubscriptionSnapshot(referenceDate: .today) else {
            return
        }
        apply(snapshot)
        appliedDateContextRevision = services.dateContextRevision
        isLoading = false
        hasLoadedSubscriptions = true
    }

    func cancelPendingWork() {
        reloadGeneration &+= 1
        reloadTask?.cancel()
        reloadTask = nil
        reloadDataVersion = nil
        isLoading = false
        paymentActivity.cancelPendingWork()
        dashboard.cancelPendingWork()
    }

    func loadInitialData(using services: AppServices) async {
        loadCachedDataIfAvailable(using: services)
        var preparationError: PresentedError?
        do {
            try await services.prepareApplicationDataIfNeeded()
        } catch {
            preparationError = PresentedError(error, title: "无法准备订阅数据")
        }
        guard !Task.isCancelled else { return }
        let dateChanged = appliedDateContextRevision != services.dateContextRevision
        if dateChanged || loadError != nil || appliedSnapshotKey == nil
            || appliedSnapshotKey != services.cachedSubscriptionSnapshot()?.key {
            await reload(using: services, reason: dateChanged ? .dateContextChange : .dataChange)
        }
        guard !Task.isCancelled else { return }
        if let preparationError { loadError = preparationError }
    }

    func reload(
        using services: AppServices,
        reason: ReloadReason = .dataChange
    ) async {
        guard !Task.isCancelled else { return }
        let dataVersion = services.subscriptionDataVersion
        if reason == .dataChange,
           let reloadTask,
           reloadDataVersion == dataVersion {
            await reloadTask.value
            return
        }
        reloadGeneration &+= 1
        let generation = reloadGeneration
        reloadTask?.cancel()
        reloadDataVersion = dataVersion
        let task = Task { @MainActor in
            await performReload(using: services, generation: generation)
        }
        reloadTask = task
        await task.value
        if reloadGeneration == generation {
            reloadTask = nil
            reloadDataVersion = nil
        }
    }

    private func performReload(using services: AppServices, generation: Int) async {
        guard !Task.isCancelled, reloadGeneration == generation else { return }
        let nextReferenceDate = LocalDate.today
        exchangeRateRefreshRevision &+= 1
        guard services.subscriptionStore != nil else {
            if analytics.referenceDate != nextReferenceDate {
                let items = items
                let nextAnalytics = await Task.detached(priority: .userInitiated) {
                    SubscriptionAnalytics(
                        items: items,
                        referenceDate: nextReferenceDate
                    )
                }.value
                guard !Task.isCancelled, reloadGeneration == generation else { return }
                referenceDate = nextReferenceDate
                analytics = nextAnalytics
            }
            loadError = services.initializationError
            hasLoadedSubscriptions = true
            return
        }

        isLoading = true
        defer {
            if reloadGeneration == generation { isLoading = false }
        }
        do {
            let dateRevision = services.dateContextRevision
            let snapshot = try await services.loadSubscriptionSnapshot(
                referenceDate: nextReferenceDate
            )
            guard !Task.isCancelled, reloadGeneration == generation,
                  snapshot.key.dataVersion == services.subscriptionDataVersion,
                  snapshot.key.datasetID == services.datasetID else { return }
            apply(snapshot)
            appliedDateContextRevision = dateRevision
        } catch {
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            if analytics.referenceDate != nextReferenceDate {
                let items = items
                let nextAnalytics = await Task.detached(priority: .userInitiated) {
                    SubscriptionAnalytics(
                        items: items,
                        referenceDate: nextReferenceDate
                    )
                }.value
                guard !Task.isCancelled, reloadGeneration == generation else { return }
                referenceDate = nextReferenceDate
                analytics = nextAnalytics
            }
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            loadError = PresentedError(error, title: "无法读取订阅")
        }
        guard !Task.isCancelled, reloadGeneration == generation else { return }
        hasLoadedSubscriptions = true
    }

    private func apply(_ snapshot: SubscriptionDataSnapshot) {
        appliedSnapshotKey = snapshot.key
        referenceDate = snapshot.key.referenceDate
        subscriptions = snapshot.subscriptions
        items = snapshot.items
        analytics = snapshot.analytics
        invalidSubscriptionCount = snapshot.invalidRecordCount
        if let detailSubscriptionID,
           !subscriptions.contains(where: { $0.id == detailSubscriptionID }) {
            dismissDetails()
        }
        loadError = nil
    }

    private func matchesSearch(_ item: SubscriptionListItem) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty
            || item.name.localizedCaseInsensitiveContains(query)
            || item.accountLabel?.localizedCaseInsensitiveContains(query) == true
    }

    private func matchesTimelineFilters(_ item: SubscriptionListItem) -> Bool {
        matchesSearch(item)
            && (timelineCategory == nil || item.categoryValue == timelineCategory)
            && (timelineManagementState == nil || item.managementState == timelineManagementState)
            && (timelineBillingKind == nil || item.billingKindValue == timelineBillingKind)
    }

    private var timelineItems: [SubscriptionListItem] {
        items
            .filter(matchesTimelineFilters)
            .sorted(by: expiryAscending)
    }

    private func isUpcoming(_ item: SubscriptionListItem) -> Bool {
        guard item.managementState == .active,
              item.billingKindValue == .recurring,
              let days = item.remainingDayCount(relativeTo: referenceDate) else { return false }
        return (0...dueHorizon.rawValue).contains(days)
    }

    private func matchesQuickView(_ item: SubscriptionListItem) -> Bool {
        switch quickView {
        case .all:
            return true
        case .active:
            let status = analytics.status(of: item)
            return status != .inactive && status != .expired
        case .expired:
            return analytics.status(of: item) == .expired
        case .inactive:
            return item.managementState == .inactive
        case .lifetime:
            return item.billingKindValue == .lifetime
        }
    }

    private func matchesOverviewFilters(_ item: SubscriptionListItem) -> Bool {
        guard overviewManagementState == nil || item.managementState == overviewManagementState,
              overviewCategory == nil || item.categoryValue == overviewCategory,
              overviewBillingKind == nil || item.billingKindValue == overviewBillingKind,
              overviewCurrency == nil || item.money.currency == overviewCurrency else {
            return false
        }

        return switch overviewExpiryFilter {
        case .all:
            true
        case .effective:
            item.billingKindValue == .recurring
                && item.expiry.map { $0 >= referenceDate } == true
        case .expired:
            item.billingKindValue == .recurring
                && item.expiry.map { $0 < referenceDate } == true
        case .unknownDate:
            item.billingKindValue == .recurring && item.expiry == nil
        case .lifetime:
            item.billingKindValue == .lifetime
        }
    }

    private func expiryAscending(_ lhs: SubscriptionListItem, _ rhs: SubscriptionListItem) -> Bool {
        switch (lhs.expiry, rhs.expiry) {
        case let (left?, right?):
            if left != right { return left < right }
            if lhs.name != rhs.name { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil):
            if lhs.name != rhs.name { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func remainingDaysDescending(
        _ lhs: SubscriptionListItem,
        _ rhs: SubscriptionListItem
    ) -> Bool {
        let left = lhs.remainingDayCount(relativeTo: referenceDate)
        let right = rhs.remainingDayCount(relativeTo: referenceDate)

        switch (left, right) {
        case let (left?, right?):
            if left != right { return left > right }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            break
        }

        if lhs.name != rhs.name {
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
