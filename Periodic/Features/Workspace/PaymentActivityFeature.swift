import Foundation
import Observation

@MainActor
@Observable
final class PaymentActivityFeature {
    private(set) var snapshot = PaymentActivitySnapshot.empty
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var error: PresentedError?
    private var generation = 0
    private(set) var snapshotRevision = 0
    private var loadedRequest: PaymentActivityLoadRequest?
    private var loadingRequest: PaymentActivityLoadRequest?
    private var reportCache: [ReportCacheKey: PaymentReportSnapshot] = [:]
    private var reportCacheOrder: [ReportCacheKey] = []
    private var reportExchangeRateQuote: ExchangeRateQuote?
    @ObservationIgnored private var timelineCache: [TimelineCacheKey: PaymentEventTimelineLayout] = [:]
    @ObservationIgnored private var timelineCacheOrder: [TimelineCacheKey] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    func loadRequest(
        using services: AppServices,
        referenceDate: LocalDate
    ) -> PaymentActivityLoadRequest {
        PaymentActivityLoadRequest(
            datasetID: services.datasetID,
            dataVersion: services.subscriptionDataVersion,
            referenceDate: referenceDate
        )
    }

    func load(
        using services: AppServices,
        referenceDate: LocalDate = .today,
        force: Bool = false
    ) async {
        await load(
            using: services,
            request: loadRequest(using: services, referenceDate: referenceDate),
            force: force
        )
    }

    func load(
        using services: AppServices,
        request: PaymentActivityLoadRequest,
        force: Bool = false
    ) async {
        if !force, hasLoaded, loadedRequest == request {
            return
        }
        if !force, loadingRequest == request, let loadTask {
            await loadTask.value
            return
        }

        generation &+= 1
        let currentGeneration = generation
        loadTask?.cancel()
        loadingRequest = request
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad(
                using: services,
                request: request,
                generation: currentGeneration
            )
        }
        loadTask = task
        await task.value
        if generation == currentGeneration {
            loadTask = nil
            loadingRequest = nil
        }
    }

    func cachedReport(
        year: Int?,
        baseCurrency: CurrencyCode
    ) -> PaymentReportSnapshot? {
        reportCache[ReportCacheKey(year: year, baseCurrency: baseCurrency)]
    }

    func report(
        year: Int?,
        baseCurrency: CurrencyCode,
        exchangeRateQuote: ExchangeRateQuote
    ) async throws -> PaymentReportSnapshot {
        if reportExchangeRateQuote != exchangeRateQuote {
            reportExchangeRateQuote = exchangeRateQuote
            reportCache.removeAll(keepingCapacity: true)
            reportCacheOrder.removeAll(keepingCapacity: true)
        }
        let key = ReportCacheKey(year: year, baseCurrency: baseCurrency)
        if let cached = reportCache[key] {
            return cached
        }
        let snapshot = snapshot
        let revision = snapshotRevision
        let report = try await Task.detached(priority: .userInitiated) {
            try snapshot.report(
                year: year,
                baseCurrency: baseCurrency,
                exchangeRateQuote: exchangeRateQuote
            )
        }.value
        guard revision == snapshotRevision else {
            return try await self.report(
                year: year,
                baseCurrency: baseCurrency,
                exchangeRateQuote: exchangeRateQuote
            )
        }
        cache(report, for: key)
        return report
    }

    func reportWithoutConversion(
        year: Int?,
        baseCurrency: CurrencyCode
    ) async -> PaymentReportSnapshot {
        let snapshot = snapshot
        return await Task.detached(priority: .userInitiated) {
            snapshot.reportWithoutConversion(year: year, baseCurrency: baseCurrency)
        }.value
    }

    func cachedTimelineLayout(
        subscriptionIDs: Set<UUID>,
        referenceDate: LocalDate
    ) -> PaymentEventTimelineLayout? {
        timelineCache[TimelineCacheKey(
            snapshotRevision: snapshotRevision,
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        )]
    }

    func timelineLayout(
        subscriptionIDs: Set<UUID>,
        referenceDate: LocalDate
    ) async throws -> PaymentEventTimelineLayout {
        try Task.checkCancellation()
        let revision = snapshotRevision
        let key = TimelineCacheKey(
            snapshotRevision: revision,
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        )
        if let cached = timelineCache[key] {
            return cached
        }

        let snapshot = snapshot
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let projectedThrough = referenceDate.addingMonths(
                PaymentEventTimelineLayout.defaultFutureMonths
            ) ?? referenceDate
            let events = snapshot.timelineEvents(
                subscriptionIDs: subscriptionIDs,
                projectedThrough: projectedThrough
            )
            try Task.checkCancellation()
            let layout = PaymentEventTimelineLayout(
                events: events,
                referenceDate: referenceDate
            )
            try Task.checkCancellation()
            return layout
        }
        let layout = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard revision == snapshotRevision else {
            return try await timelineLayout(
                subscriptionIDs: subscriptionIDs,
                referenceDate: referenceDate
            )
        }
        cache(layout, for: key)
        return layout
    }

    private func performLoad(
        using services: AppServices,
        request: PaymentActivityLoadRequest,
        generation currentGeneration: Int
    ) async {
        isLoading = true
        defer {
            if currentGeneration == generation {
                isLoading = false
            }
        }

        do {
            let metadataBefore = try await services.automationQueries.datasetMetadata()
            let subscriptions = try await services.automationQueries.subscriptions()
            let payments = try await services.automationQueries.paymentActivities()
            let metadataAfter = try await services.automationQueries.datasetMetadata()
            guard !Task.isCancelled, currentGeneration == generation else { return }
            guard metadataBefore.id == metadataAfter.id,
                  metadataBefore.revision == metadataAfter.revision else {
                throw PaymentActivityLoadError.datasetChanged
            }
            let snapshot = await Task.detached(priority: .userInitiated) {
                PaymentActivitySnapshot(
                    subscriptions: subscriptions.subscriptions,
                    activities: payments,
                    referenceDate: request.referenceDate
                )
            }.value
            guard !Task.isCancelled, currentGeneration == generation else { return }
            self.snapshot = snapshot
            snapshotRevision &+= 1
            loadedRequest = request
            reportCache.removeAll(keepingCapacity: true)
            reportExchangeRateQuote = nil
            reportCacheOrder.removeAll(keepingCapacity: true)
            timelineCache.removeAll(keepingCapacity: true)
            timelineCacheOrder.removeAll(keepingCapacity: true)
            hasLoaded = true
            error = nil
        } catch {
            guard !Task.isCancelled, currentGeneration == generation else { return }
            self.error = PresentedError(error, title: "无法读取付款活动")
        }
    }

    private func cache(_ report: PaymentReportSnapshot, for key: ReportCacheKey) {
        reportCache[key] = report
        reportCacheOrder.removeAll { $0 == key }
        reportCacheOrder.append(key)
        while reportCacheOrder.count > 8 {
            let removed = reportCacheOrder.removeFirst()
            reportCache.removeValue(forKey: removed)
        }
    }

    private func cache(
        _ layout: PaymentEventTimelineLayout,
        for key: TimelineCacheKey
    ) {
        timelineCache[key] = layout
        timelineCacheOrder.removeAll { $0 == key }
        timelineCacheOrder.append(key)
        while timelineCacheOrder.count > 4 {
            let removed = timelineCacheOrder.removeFirst()
            timelineCache.removeValue(forKey: removed)
        }
    }
}

struct PaymentActivityLoadRequest: Hashable, Sendable {
    let datasetID: UUID
    let dataVersion: Int
    let referenceDate: LocalDate
}

private struct ReportCacheKey: Hashable, Sendable {
    let year: Int?
    let baseCurrency: CurrencyCode
}

private struct TimelineCacheKey: Hashable, Sendable {
    let snapshotRevision: Int
    let subscriptionIDs: Set<UUID>
    let referenceDate: LocalDate
}

private enum PaymentActivityLoadError: LocalizedError {
    case datasetChanged

    var errorDescription: String? {
        "读取期间数据已变化，请重试。"
    }
}
