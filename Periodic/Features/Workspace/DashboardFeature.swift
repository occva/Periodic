import Foundation
import Observation

@MainActor
final class DashboardFeature {
    let spendingRates = DashboardExchangeRates()
    let categoryRates = DashboardExchangeRates()

    func cancelPendingWork() {
        spendingRates.cancelPendingWork()
        categoryRates.cancelPendingWork()
    }
}

@MainActor
@Observable
final class DashboardExchangeRates {
    private(set) var exchangeRateQuote: ExchangeRateQuote?
    private(set) var exchangeRateError: PresentedError?
    private var loadedRequest: DashboardExchangeRateRequest?
    private let quoteTask = WorkspaceForegroundTask<ExchangeRateQuote>()

    func cancelPendingWork() {
        quoteTask.cancel()
    }

    func loadExchangeRates(
        using client: FrankfurterExchangeRateClient,
        request: DashboardExchangeRateRequest
    ) async {
        guard !Task.isCancelled else { return }
        quoteTask.cancel()
        guard loadedRequest != request else { return }
        exchangeRateError = nil

        let currencies = request.currencies
        guard !currencies.isEmpty else {
            exchangeRateQuote = nil
            exchangeRateError = nil
            loadedRequest = request
            return
        }
        if currencies == Set([request.baseCurrency]) {
            exchangeRateQuote = ExchangeRateQuote(
                baseCurrency: request.baseCurrency,
                date: request.referenceDate.displayText,
                ratesPerBaseUnit: [request.baseCurrency: 1],
                isStale: false,
                source: .identity
            )
            exchangeRateError = nil
            loadedRequest = request
            return
        }

        do {
            let quote = try await quoteTask.run {
                try await client.latestQuote(
                    baseCurrency: request.baseCurrency,
                    currencies: currencies
                )
            }
            exchangeRateQuote = quote
            exchangeRateError = nil
            loadedRequest = request
        } catch is CancellationError {
            return
        } catch {
            loadedRequest = nil
            exchangeRateQuote = nil
            exchangeRateError = PresentedError(error, title: "无法更新汇率")
        }
    }
}

struct DashboardExchangeRateRequest: Hashable, Sendable {
    let baseCurrency: CurrencyCode
    let currencies: Set<CurrencyCode>
    let referenceDate: LocalDate
    let refreshRevision: Int
}
